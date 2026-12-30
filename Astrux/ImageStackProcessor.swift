//
//  ImageStackProcessor.swift
//  Astrux
//

import Accelerate
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import simd

#if !os(macOS)
import UIKit
#endif

nonisolated struct ImageStackProcessor {
    private static let sharedCIContext = CIContext()

    enum Progress: Sendable {
        case aligning(fraction: Double)
        case combining(fraction: Double, skyFrameCount: Int)
        case saving
    }

    static func detectStarsDoG(from image: StackImage, maxDimension: Int) throws -> [StarPoint] {
        guard let ciImage = normalizedCIImage(from: image) else {
            throw StarDetectProcessor.ResolutionFailure.invalidImage
        }

        let context = sharedCIContext
        let extent = ciImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { throw StarDetectProcessor.ResolutionFailure.invalidImage }

        guard let cgImage = context.createCGImage(ciImage, from: extent) else {
            throw StarDetectProcessor.ResolutionFailure.processingFailed
        }

        return try StarDetectProcessor.detectStarsDoG(from: cgImage, maxDimension: maxDimension)
    }

    private static func dogPercentileThreshold(_ values: [Float], maxValue: Float, percentile: Float) -> Float {
        guard !values.isEmpty, maxValue > 0 else { return 0 }

        let bins = 512
        var histogram = [Int](repeating: 0, count: bins)
        var positiveCount = 0

        for value in values where value > 0 {
            let normalized = min(max(value / maxValue, 0), 1)
            let bin = min(bins - 1, Int(normalized * Float(bins - 1)))
            histogram[bin] += 1
            positiveCount += 1
        }

        guard positiveCount > 0 else { return 0 }

        let clampedPercentile = min(max(percentile, 0), 1)
        let target = Int(Float(positiveCount) * clampedPercentile)
        var cumulative = 0

        for (index, count) in histogram.enumerated() {
            cumulative += count
            if cumulative >= target {
                return Float(index) / Float(bins - 1) * maxValue
            }
        }

        return maxValue
    }

    static func buildStackedImage(
        from images: [StackImage],
        skyMode: StackMode,
        groundMode: StackMode,
        blendPolicy: BlendPolicy,
        percentile: Double,
        sigmaClipSigma: Double,
        rejection: StackRejectionParameters = StackRejectionParameters(),
        weightedStarBoost: Double,
        featherRadius: Double,
        exposureCompensation: Double,
        preserveForeground: Bool,
        detectedStars: [DetectedStarState],
        groundBrushMask: [UInt8],
        brushMaskResolution: Int,
        starProtection savedProtection: StarProtection = StarProtection(),
        alignmentStarCount: Int = AlignmentStarCountPreset.maximumStarCount,
        alignmentSolver: AlignmentLeastSquaresSolver = .qr,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) throws -> (image: StackImage, linearImage: LinearStackImage, includedFrameCount: Int)? {
        progress(.aligning(fraction: 0))
        try Task.checkCancellation()
        var starProtection = savedProtection
        if let horizon = skyMode.horizonOverride { starProtection.horizon = horizon }
        guard !groundMode.isSkyOnly, let first = images.first,
            let prepared = prepareAlignment(
                images, groundBrushMask: preserveForeground && starProtection.freezeGround ? groundBrushMask : [],
                brushMaskResolution: brushMaskResolution
            )
        else { return nil }
        let (preparedImages, sourceExtent, sourceGroundMask) = prepared
        let encodedStep = images.map(\.encodedToneStep).max() ?? 0
        let sampling = skyMode.skySampling(using: starProtection.sampling)
        let scale = sampling.scale
        let upscale = CGAffineTransform(scaleX: scale, y: scale)
        let targetExtent = sourceExtent.applying(upscale)
        if scale > 1 { try StackResampler.validateDrizzleOutput(targetExtent) }
        let context = CIContext(options: [.cacheIntermediates: false])
        let sourceSkyMask = sourceGroundMask.map { invertMask($0, extent: sourceExtent) }
        let groundMask = sourceGroundMask.map { $0.transformed(by: upscale).cropped(to: targetExtent) }
        let skyMask = groundMask.map { invertMask($0, extent: targetExtent) }
        let maskedSkyCoverage = scale == 1 && sourceSkyMask != nil && starProtection.horizon == .standard
        let fractionalCoverage = scale > 1 || maskedSkyCoverage
        guard
            let aligned = protectedSky(
                preparedImages, skyMask: sourceSkyMask, context: context, extent: sourceExtent,
                sampling: sampling, options: starProtection, detectedStars: detectedStars,
                alignmentStarCount: alignmentStarCount, alignmentSolver: alignmentSolver,
                progress: { progress(.aligning(fraction: $0 * 0.8)) })
        else { return nil }
        try Task.checkCancellation()
        progress(.aligning(fraction: 0.9))

        guard
            let sky = StackBackgroundNormalizer.normalize(
                aligned.images, mask: skyMask, extent: targetExtent, context: context,
                fractionalCoverage: fractionalCoverage, scales: aligned.scales
            )
        else { return nil }
        try Task.checkCancellation()
        progress(.aligning(fraction: 0.95))

        let ground: [CIImage]?
        if let groundMask {
            // For a fixed camera, the foreground is already in the reference coordinate system.
            guard
                let prepared = StackBackgroundNormalizer.normalize(
                    scale == 1
                        ? preparedImages : preparedImages.map { $0.transformed(by: upscale).cropped(to: targetExtent) },
                    mask: groundMask, extent: targetExtent, context: context
                )
            else { return nil }
            ground = prepared
        } else {
            ground = nil
        }
        try Task.checkCancellation()
        progress(.aligning(fraction: 0.98))
        let (softenedSkyMask, finalBlend) = horizonBlend(
            skyMask: skyMask, horizon: starProtection.horizon, policy: blendPolicy,
            featherRadius: featherRadius, scale: scale, extent: targetExtent)
        let effectiveSkyMode = starProtection.weighting != .none && skyMode == .mean ? .weightedMean : skyMode
        let skyWeights: [Float]
        // PSF Signal already contains 1 / variance.
        if skyMode == .weightedMean, starProtection.weighting != .psfSignal {
            let noiseWeights = StackNoiseWeights.inverseVariance(
                of: aligned.sources, scales: aligned.scales, mask: sourceSkyMask, extent: sourceExtent,
                context: context)
            skyWeights = zip(noiseWeights, aligned.weights).map { $0 * $1 }
        } else {
            skyWeights = aligned.weights
        }
        let groundWeights =
            groundMode == .weightedMean && groundMask != nil
            ? StackNoiseWeights.inverseVariance(
                of: preparedImages, mask: sourceGroundMask, extent: sourceExtent, context: context)
            : preparedImages.map { _ in 1 }
        if scale > 1 { try StackResampler.validateDrizzleOutput(targetExtent) }
        #if os(macOS)
        let width = Int(targetExtent.width)
        let height = Int(targetExtent.height)
        let skyStripHeight = StackMemoryPlanner.workingStripHeight(
            width: width, height: height, frameCount: sky.count, mode: effectiveSkyMode,
            preserveCoverage: maskedSkyCoverage)
        let groundStripHeight = ground.flatMap {
            StackMemoryPlanner.workingStripHeight(
                width: width, height: height, frameCount: $0.count, mode: groundMode)
        }
        // A fully masked layer can be skipped even if it cannot fit one row.
        let stripHeightLimit = [skyStripHeight, groundStripHeight].compactMap { $0 }.min()
        #else
        let stripHeightLimit: Int? = nil
        #endif
        try Task.checkCancellation()
        progress(.aligning(fraction: 1))
        progress(.combining(fraction: 0, skyFrameCount: aligned.images.count))
        let rendered = StackPixelCombiner.renderImage(
            extent: targetExtent,
            context: context,
            stripHeightLimit: stripHeightLimit,
            progress: {
                progress(.combining(fraction: $0, skyFrameCount: aligned.images.count))
            },
            stripImage: { bounds in
                func combineSky() -> CIImage? {
                    guard
                        let combined = StackPixelCombiner.combine(
                            sky, weights: skyWeights, mode: effectiveSkyMode, percentile: percentile,
                            sigma: sigmaClipSigma, rejection: rejection, encodedStep: encodedStep, extent: bounds,
                            context: context,
                            fractionalCoverage: fractionalCoverage, preserveCoverage: maskedSkyCoverage)
                    else { return nil }
                    return aligned.fallback.map { combined.composited(over: $0.cropped(to: bounds)) } ?? combined
                }
                guard let ground, let skyMask, let softenedSkyMask else { return combineSky() }
                let soft = StackPixelCombiner.maskExtrema(softenedSkyMask, bounds: bounds, context: context)
                let hard =
                    finalBlend == .luminanceGuidedBlend
                    ? StackPixelCombiner.maskExtrema(skyMask, bounds: bounds, context: context) : soft
                var stackedSky: CIImage?
                if soft?.min == 1, hard?.min == 1 {
                    guard let combined = combineSky() else { return nil }
                    guard maskedSkyCoverage else { return combined }
                    let alpha = CIFilter.colorMatrix()
                    alpha.inputImage = combined
                    alpha.rVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                    if let image = alpha.outputImage,
                        StackPixelCombiner.maskExtrema(image, bounds: bounds, context: context)?.min == 1
                    {
                        return combined
                    }
                    stackedSky = combined
                }
                guard
                    let groundImage = StackPixelCombiner.combine(
                        ground, weights: groundWeights, mode: groundMode, percentile: percentile,
                        sigma: sigmaClipSigma, rejection: rejection, encodedStep: encodedStep, extent: bounds,
                        context: context
                    )
                else { return nil }
                if soft?.max == 0, hard?.max == 0 {
                    return finalBlend == .exposureMerge
                        ? adjustGroundExposure(groundImage, compensation: exposureCompensation) : groundImage
                }
                guard let skyImage = stackedSky ?? combineSky() else { return nil }
                return blendSkyAndGround(
                    sky: skyImage, ground: groundImage, skyMask: skyMask, softenedSkyMask: softenedSkyMask,
                    policy: finalBlend, exposureCompensation: exposureCompensation, extent: bounds
                )
            }
        )
        try Task.checkCancellation()
        guard let rendered,
            let linearImage = LinearStackImage(
                width: Int(targetExtent.width), height: Int(targetExtent.height), pixels: rendered.linearPixels)
        else { return nil }

        #if os(macOS)
        return (StackImage(cgImage: rendered.image), linearImage, aligned.images.count)
        #else
        return (
            StackImage(cgImage: rendered.image, scale: first.scale, orientation: .up), linearImage, aligned.images.count
        )
        #endif
    }

    private static func horizonBlend(
        skyMask: CIImage?, horizon: StarProtection.Horizon, policy: BlendPolicy,
        featherRadius: Double, scale: CGFloat, extent: CGRect
    ) -> (mask: CIImage?, policy: BlendPolicy) {
        let featherPixels = max(1, extent.width * max(0.0001, min(featherRadius, 0.08)))
        switch (horizon, policy) {
        case (.accuracy, _):
            return (skyMask, .hardMask)
        case (.noise, _):
            let mask = skyMask.map { softenedMask($0, radius: max(2.5 * scale, featherPixels), extent: extent) }
            return (mask, policy == .hardMask ? .featherBlend : policy)
        case (_, .hardMask):
            return (skyMask, policy)
        case (_, .alphaBlend):
            return (skyMask.map { softenedMask($0, radius: 2.5 * scale, extent: extent) }, policy)
        case (_, .featherBlend), (_, .exposureMerge), (_, .luminanceGuidedBlend):
            return (skyMask.map { softenedMask($0, radius: featherPixels, extent: extent) }, policy)
        }
    }

    private struct ProtectedSky {
        let images: [CIImage]
        /// The same photos before warping.
        let sources: [CIImage]
        let weights: [Float]
        /// Multipliers that match each photo's star light to the first image.
        let scales: [Float]
        let fallback: CIImage?
    }

    static func restorationFrames(
        from images: [StackImage], groundBrushMask: [UInt8], brushMaskResolution: Int,
        options: StarProtection, alignmentSolver: AlignmentLeastSquaresSolver = .qr
    ) -> [CIImage]? {
        guard
            let prepared = prepareAlignment(
                Array(images.prefix(16)), groundBrushMask: groundBrushMask, brushMaskResolution: brushMaskResolution)
        else { return nil }
        let context = CIContext(options: [.cacheIntermediates: false])
        let skyMask = prepared.groundMask.map { invertMask($0, extent: prepared.extent) }
        guard
            let aligned = protectedSky(
                prepared.images, skyMask: skyMask, context: context, extent: prepared.extent,
                sampling: .bicubic, options: options, alignmentSolver: alignmentSolver),
            let normalized = StackBackgroundNormalizer.normalize(
                aligned.images, mask: skyMask, extent: prepared.extent, context: context, scales: aligned.scales)
        else { return nil }
        return normalized
    }

    private static func protectedSky(
        _ images: [CIImage], skyMask: CIImage?, context: CIContext, extent: CGRect,
        sampling: StarProtection.Sampling, options: StarProtection,
        detectedStars: [DetectedStarState] = [],
        alignmentStarCount: Int = AlignmentStarCountPreset.maximumStarCount,
        alignmentSolver: AlignmentLeastSquaresSolver = .qr,
        progress: (Double) -> Void = { _ in }
    ) -> ProtectedSky? {
        guard let reference = images.first,
            let registration = registerImages(
                reference: reference, moving: images.dropFirst(), skyMask: skyMask, context: context, extent: extent,
                detectedStars: detectedStars, alignmentStarCount: alignmentStarCount,
                alignmentSolver: alignmentSolver,
                progress: progress)
        else { return nil }
        var estimates = [nil] + registration.estimates
        if options.reduceDistortion,
            let distortion = StarAlignment.estimateDistortion(estimates.compactMap { $0 }, extent: extent)
        {
            estimates = estimates.map { $0?.corrected(for: distortion, extent: extent, solver: alignmentSolver) }
        }
        let indices = images.indices.filter { index in
            !options.excludedFrames.contains(index)
                && (index == 0 || estimates[index] != nil)
        }
        guard
            let selection = selectSkyFrames(
                images, estimates: estimates, eligible: indices,
                options: options, context: context), selection.count >= 2
        else { return nil }
        let scale = sampling.scale
        let warped = selection.compactMap { index, _ -> CIImage? in
            let source =
                options.horizon == .accuracy && skyMask != nil
                ? maskSky(images[index], using: skyMask, extent: extent) : images[index]
            guard let source else { return nil }
            guard
                let aligned = StackResampler.warp(
                    source, alignment: estimates[index], extent: extent,
                    sampling: sampling)
            else { return nil }
            guard let skyMask, options.horizon == .standard else { return aligned }
            guard
                let alignedSkyMask = StackResampler.warp(
                    skyMask, alignment: estimates[index], extent: extent,
                    sampling: .bilinear)
            else { return nil }
            let targetExtent = extent.applying(CGAffineTransform(scaleX: scale, y: scale))
            // Fade only near the unmasked sky so the moving foreground does not bleed into it.
            let mask = CIFilter.colorMatrix()
            mask.inputImage = alignedSkyMask
            mask.rVector = CIVector(x: 20, y: 0, z: 0, w: 0)
            mask.gVector = CIVector(x: 0, y: 20, z: 0, w: 0)
            mask.bVector = CIVector(x: 0, y: 0, z: 20, w: 0)
            mask.biasVector = CIVector(x: -19, y: -19, z: -19, w: 0)
            guard let adjustedMask = mask.outputImage else { return nil }
            let clamp = CIFilter.colorClamp()
            clamp.inputImage = adjustedMask
            guard let clampedMask = clamp.outputImage else { return nil }
            let targetMask = clampedMask.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            return maskSky(aligned, using: targetMask, extent: targetExtent)
        }
        guard warped.count == selection.count else { return nil }
        let firstIndex = selection[0].0
        let fallback =
            scale > 1
            ? StackResampler.warp(
                images[firstIndex], alignment: estimates[firstIndex], extent: extent,
                sampling: .bicubic
            )?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : nil
        let transparency = selection.map { index, _ in
            estimates[index].map {
                StarPhotometry.scale(reference: reference, moving: images[index], matches: $0.matches, context: context)
            } ?? 1
        }
        return ProtectedSky(
            images: warped, sources: selection.map { images[$0.0] }, weights: selection.map(\.1),
            scales: transparency.map { $0 / transparency[0] },
            fallback: fallback
        )
    }

    private static func maskSky(_ image: CIImage, using mask: CIImage?, extent: CGRect) -> CIImage? {
        guard let mask else { return image }
        let filter = CIFilter.blendWithMask()
        filter.inputImage = image
        filter.backgroundImage = CIImage.empty()
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: extent)
    }

    private static func selectSkyFrames(
        _ images: [CIImage], estimates: [StarAlignment?], eligible: [Int], options: StarProtection, context: CIContext
    ) -> [(Int, Float)]? {
        guard options.needsQuality else { return eligible.map { ($0, 1) } }
        let referenceStars =
            estimates.compactMap { $0 }.max { $0.matches.count < $1.matches.count }?
            .matches.map(\.reference) ?? []
        let alignmentErrors = estimates.compactMap { $0?.validationP90 }.sorted()
        let referenceAlignmentError = alignmentErrors.isEmpty ? nil : alignmentErrors[alignmentErrors.count / 2]
        let measured = eligible.compactMap { index -> (Int, StackFrameQuality)? in
            let stars = estimates[index]?.matches.map(\.moving) ?? referenceStars
            let alignmentP90 =
                estimates[index]?.validationP90 ?? (index == 0 ? referenceAlignmentError : nil)
            return StackFrameQuality.measure(
                images[index], at: stars, context: context, alignmentP90: alignmentP90.map { Float($0) }
            ).map { (index, $0) }
        }
        guard options.performsAutomaticSelection else {
            let measuredByIndex = Dictionary(uniqueKeysWithValues: measured)
            let weights = measured.map { $0.1.weight(options.weighting) }
            let maximum = weights.max() ?? 1
            return eligible.map { index in
                let weight = measuredByIndex[index]?.weight(options.weighting) ?? maximum
                return (index, max(0.001, weight / maximum))
            }
        }
        guard measured.count >= 2 else { return nil }
        let selected = StackFrameQuality.select(measured.map(\.1), using: options).map { measured[$0] }
        let weights = selected.map { $0.1.weight(options.weighting) }
        let maximum = weights.max() ?? 1
        return zip(selected, weights).map { ($0.0.0, max(0.001, $0.1 / maximum)) }
    }

    static func alignImages(
        _ images: [CIImage], skyMask: CIImage? = nil, context: CIContext, extent: CGRect,
        alignmentSolver: AlignmentLeastSquaresSolver = .qr
    )
        -> [CIImage]
    {
        guard let reference = images.first,
            let registration = registerImages(
                reference: reference, moving: images.dropFirst(), skyMask: skyMask, context: context, extent: extent,
                alignmentSolver: alignmentSolver
            )
        else { return [] }
        return [reference]
            + zip(images.dropFirst(), registration.estimates).compactMap { image, estimate in
                estimate?.warp(image, to: extent)
            }
    }

    enum AlignmentPreviewError: LocalizedError {
        case preparationFailed
        case renderingFailed

        var errorDescription: String? {
            switch self {
            case .preparationFailed: String(localized: "写真または地上マスクを読み込めませんでした。")
            case .renderingFailed: String(localized: "基準写真のプレビューを表示できませんでした。")
            }
        }
    }

    @concurrent static func makeAlignmentPreview(
        from images: [StackImage], groundBrushMask: [UInt8], brushMaskResolution: Int,
        detectedStars: [DetectedStarState] = [],
        alignmentStarCount: Int = AlignmentStarCountPreset.maximumStarCount,
        alignmentSolver: AlignmentLeastSquaresSolver = .qr
    ) async throws -> AlignmentPreview {
        try Task.checkCancellation()
        guard
            let (prepared, extent, groundMask) = prepareAlignment(
                images, groundBrushMask: groundBrushMask, brushMaskResolution: brushMaskResolution
            ), let reference = prepared.first
        else {
            throw AlignmentPreviewError.preparationFailed
        }

        let context = CIContext(options: [.cacheIntermediates: false])
        let skyMask = groundMask.map { invertMask($0, extent: extent) }
        guard
            let registration = registerImages(
                reference: reference, moving: prepared.dropFirst(), skyMask: skyMask, context: context, extent: extent,
                detectedStars: detectedStars, alignmentStarCount: alignmentStarCount,
                alignmentSolver: alignmentSolver
            )
        else { throw CancellationError() }
        try Task.checkCancellation()

        let shrink = registrationScale(for: extent)
        let thumbnail = reference.transformed(by: shrink)
        guard let image = context.createCGImage(thumbnail, from: thumbnail.extent) else {
            throw AlignmentPreviewError.renderingFailed
        }
        return AlignmentPreview(
            referenceImage: image, extent: extent, referenceStarCount: registration.referenceStarCount,
            estimates: registration.estimates
        )
    }

    private static func prepareAlignment(
        _ images: [StackImage], groundBrushMask: [UInt8], brushMaskResolution: Int
    ) -> (images: [CIImage], extent: CGRect, groundMask: CIImage?)? {
        guard images.count >= 2, let first = images.first, let reference = stackingCIImage(from: first) else {
            return nil
        }
        let extent = reference.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        var prepared = [fitToExtent(reference, target: extent)]
        for image in images.dropFirst() {
            guard !Task.isCancelled else { return nil }
            guard let ci = stackingCIImage(from: image), !ci.extent.isEmpty, !ci.extent.isInfinite else {
                return nil
            }
            prepared.append(fitToExtent(ci, target: extent))
        }
        guard groundBrushMask.contains(where: { $0 > 0 }) else { return (prepared, extent, nil) }
        guard
            let groundMask = makeGroundMask(
                extent: extent, groundBrushMask: groundBrushMask, brushMaskResolution: brushMaskResolution
            )
        else { return nil }
        return (prepared, extent, groundMask)
    }

    private static func registrationScale(for extent: CGRect) -> CGAffineTransform {
        let maxSide = max(extent.width, extent.height)
        let scale = min(1, 1024 / maxSide)
        return CGAffineTransform(scaleX: scale, y: scale)
    }

    private static func alignmentSeeds(
        sequential: CGAffineTransform?, direct: CGAffineTransform?, directPairs: [StarAlignment.Match]?
    ) -> [(transform: CGAffineTransform, correspondences: [StarAlignment.Match]?)] {
        var seeds: [(transform: CGAffineTransform, correspondences: [StarAlignment.Match]?)] = []
        if let sequential {
            seeds.append((sequential, nil))
        }
        if let direct {
            seeds.append((direct, directPairs))
        }
        seeds.append((.identity, nil))
        return seeds
    }

    private static func refineAlignment(
        in image: CIImage, referenceCentroids: [CGPoint], seed: CGAffineTransform,
        extent: CGRect, searchRadius: CGFloat, context: CIContext, alignmentSolver: AlignmentLeastSquaresSolver
    ) -> StarAlignment? {
        let inverse = seed.inverted()
        var sourceSearchRadius = searchRadius
        while true {
            let sources = StarCentroid.measure(
                in: image, near: referenceCentroids.map { $0.applying(inverse) },
                searchRadius: sourceSearchRadius, context: context
            )
            var pairs: [StarAlignment.Match] = []
            for (target, source) in zip(referenceCentroids, sources) {
                guard !Task.isCancelled else { return nil }
                guard
                    let source,
                    !pairs.contains(where: {
                        hypot($0.reference.x - target.x, $0.reference.y - target.y) < 1
                            || hypot($0.moving.x - source.x, $0.moving.y - source.y) < 1
                    })
                else { continue }
                pairs.append(.init(reference: target, moving: source))
            }
            if let refined = StarAlignment.refine(
                pairs, coarse: seed, extent: extent, searchRadius: sourceSearchRadius,
                solver: alignmentSolver)
            {
                return refined
            }
            guard sourceSearchRadius < 32 else { return nil }
            sourceSearchRadius = min(32, max(sourceSearchRadius * 2, sourceSearchRadius + 1))
        }
    }

    private static func uniqueCentroidMatches(
        _ references: [CGPoint?], _ sources: [CGPoint?]
    ) -> [StarAlignment.Match] {
        var matches: [StarAlignment.Match] = []
        for (reference, source) in zip(references, sources) {
            guard let reference, let source,
                !matches.contains(where: {
                    hypot($0.reference.x - reference.x, $0.reference.y - reference.y) < 1
                        || hypot($0.moving.x - source.x, $0.moving.y - source.y) < 1
                })
            else { continue }
            matches.append(.init(reference: reference, moving: source))
        }
        return matches
    }

    private static func needsGlobalRefinement(_ estimate: StarAlignment?, usesCoarse: Bool) -> Bool {
        guard let estimate else { return true }
        // A transform that fits only part of the sky can stay below one pixel. Searching again is safe because the
        // result replaces this estimate only when it is better.
        return usesCoarse || estimate.validationP90 > 0.5
    }

    private static func makeRegionalRegistrations(
        referenceStars: [StarPoint], extent: CGRect, tolerance: Float
    ) -> [StarRegistration] {
        (0..<4).compactMap { region in
            let regionalStars = referenceStars.filter {
                let x = CGFloat($0.x) < extent.midX ? 0 : 1
                let y = CGFloat($0.y) < extent.midY ? 0 : 1
                return x + 2 * y == region
            }
            guard regionalStars.count >= 6 else { return nil }
            return StarRegistration(reference: regionalStars, tolerance: tolerance)
        }
    }

    private static func refinePredictedAlignment(
        moving: CIImage, referenceCentroids: [CGPoint], homography: simd_double3x3, coarse: CGAffineTransform,
        extent: CGRect, searchRadius: CGFloat, context: CIContext, solver: AlignmentLeastSquaresSolver
    ) -> StarAlignment? {
        let determinant = simd_determinant(homography)
        guard determinant.isFinite, abs(determinant) > 1e-12 else { return nil }
        let inverse = simd_inverse(homography)
        let projected = referenceCentroids.compactMap { point -> (CGPoint, CGPoint)? in
            let source = inverse * SIMD3(point.x, point.y, 1)
            guard source.x.isFinite, source.y.isFinite, source.z.isFinite, abs(source.z) > 1e-12 else { return nil }
            let position = CGPoint(x: source.x / source.z, y: source.y / source.z)
            guard position.x.isFinite, position.y.isFinite, extent.contains(position) else { return nil }
            return (point, position)
        }
        let measured = StarCentroid.measure(
            in: moving, near: projected.map(\.1), searchRadius: searchRadius, context: context)
        return StarAlignment.refineGlobally(
            uniqueCentroidMatches(projected.map { Optional($0.0) }, measured),
            coarse: coarse, extent: extent, solver: solver)
    }

    private static func refineRegionalAlignment(
        reference: CIImage, moving: CIImage, referenceCentroids: [CGPoint], movingStars: [StarPoint],
        registrations: [StarRegistration], extent: CGRect, centroidRadius: CGFloat, context: CIContext,
        solver: AlignmentLeastSquaresSolver
    ) -> StarAlignment? {
        let regions = registrations.compactMap { $0.estimate(moving: movingStars) }
        guard regions.count >= 2 else { return nil }
        let candidates = regions.flatMap(\.matches)
        let references = StarCentroid.measure(
            in: reference, near: candidates.map(\.reference), searchRadius: centroidRadius, context: context)
        let sources = StarCentroid.measure(
            in: moving, near: candidates.map(\.moving), searchRadius: centroidRadius, context: context)

        let pairs = uniqueCentroidMatches(references, sources)
        guard
            let initial = regions.lazy.compactMap({
                StarAlignment.refineGlobally(pairs, coarse: $0.matrix, extent: extent, solver: solver)
            }).first
        else { return nil }

        guard
            let refined = refinePredictedAlignment(
                moving: moving, referenceCentroids: referenceCentroids, homography: initial.homography,
                coarse: regions[0].matrix, extent: extent, searchRadius: min(8, centroidRadius),
                context: context, solver: solver),
            refined.matches.count > initial.matches.count
        else { return initial }
        return refined
    }

    private static func isVisibleInSkyMask(
        _ star: StarPoint, maskPixels: [UInt8]?, scale: CGFloat, bounds: CGRect
    ) -> Bool {
        guard let maskPixels else { return true }
        let x = Int(CGFloat(star.x) * scale - bounds.minX)
        let y = Int(bounds.maxY - CGFloat(star.y) * scale)
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return maskPixels[(y * width + x) * 4] >= 128
    }

    private static func selectedReferenceCandidates(
        from detectedStars: [DetectedStarState], extent: CGRect, maskPixels: [UInt8]?,
        scale: CGFloat, bounds: CGRect, maximumPerCell: Int, maximumCount: Int
    ) -> [StarPoint] {
        let selected = detectedStars.filter(\.isSelected)
        let candidates = selected.map { star in
            let x = extent.minX + CGFloat(min(max(star.x, 0), 1)) * extent.width
            let y = extent.maxY - CGFloat(min(max(star.y, 0), 1)) * extent.height
            return StarPoint(x: Float(x), y: Float(y), brightness: Float(star.brightness))
        }
        .filter { isVisibleInSkyMask($0, maskPixels: maskPixels, scale: scale, bounds: bounds) }
        .sorted { $0.brightness > $1.brightness }
        return spatiallyDistributedStars(
            candidates, across: extent, maximumPerCell: maximumPerCell, maximumCount: maximumCount)
    }

    private static func referenceCentroidSeeds(
        _ reference: CIImage, stars: [StarPoint], usesSelectedStars: Bool, skyMask: CIImage?, extent: CGRect,
        fineScale: CGFloat, maximumPerCell: Int, maximumCount: Int, context: CIContext
    ) -> [CGPoint] {
        if usesSelectedStars {
            return stars.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        }
        let fineShrink = CGAffineTransform(scaleX: fineScale, y: fineScale)
        let fineBounds = extent.applying(fineShrink).integral
        let fineMask = skyMask.map {
            detectionPixels($0.transformed(by: fineShrink), bounds: fineBounds, context: context)
        }
        return detectStars(
            in: reference.transformed(by: fineShrink), maskPixels: fineMask, scale: fineScale,
            bounds: fineBounds, context: context,
            spreadAcross: extent, maximumPerCell: maximumPerCell, maximumCount: maximumCount
        ).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
    }

    private static func refinedReferenceStars(
        _ candidates: [StarPoint], centroids: [CGPoint], usesSelectedStars: Bool
    ) -> [StarPoint] {
        guard usesSelectedStars else { return candidates }
        return centroids.map { StarPoint(x: Float($0.x), y: Float($0.y), brightness: 1) }
    }

    /// A photo that was matched to the base's own stars and can lead to photos taken around the same time.
    private struct AlignmentAnchor {
        let index: Int
        let registration: StarRegistration
        let alignment: StarAlignment?
    }

    /// The aligned photos most likely to be close in time, limited so that cloudy photos do not take too long.
    private static func retryAnchors(for index: Int, from anchors: [AlignmentAnchor]) -> [AlignmentAnchor] {
        let nearest = anchors.sorted { abs($0.index - index) < abs($1.index - index) }.prefix(8)
        // Choosing a base swaps it with the first photo, whose neighbors in time stay at the front.
        let first = anchors.sorted { $0.index < $1.index }.prefix(4)
        return nearest + first.filter { candidate in !nearest.contains { $0.index == candidate.index } }
    }

    private static func registerImages(
        reference: CIImage, moving: ArraySlice<CIImage>, skyMask: CIImage?, context: CIContext, extent: CGRect,
        detectedStars: [DetectedStarState] = [],
        alignmentStarCount: Int = AlignmentStarCountPreset.maximumStarCount,
        alignmentSolver: AlignmentLeastSquaresSolver = .qr,
        progress: (Double) -> Void = { _ in }
    ) -> (referenceStarCount: Int, estimates: [StarAlignment?])? {
        let starLimit = min(
            max(alignmentStarCount, AlignmentStarCountPreset.minimumStarCount),
            AlignmentStarCountPreset.maximumStarCount)
        let maximumPerCell = max(6, (starLimit + 23) / 24)
        let shrink = registrationScale(for: extent)
        let scale = shrink.a
        let bounds = extent.applying(shrink).integral
        let maskPixels = skyMask.map { mask in
            detectionPixels(mask.transformed(by: shrink), bounds: bounds, context: context)
        }
        func stars(in image: CIImage) -> [StarPoint] {
            detectStars(
                in: image.transformed(by: shrink), maskPixels: maskPixels, scale: scale, bounds: bounds,
                context: context, spreadAcross: extent, maximumPerCell: maximumPerCell,
                maximumCount: starLimit)
        }
        let usesSelectedStars = !detectedStars.isEmpty
        let referenceCandidates =
            usesSelectedStars
            ? selectedReferenceCandidates(
                from: detectedStars, extent: extent, maskPixels: maskPixels, scale: scale, bounds: bounds,
                maximumPerCell: maximumPerCell, maximumCount: starLimit)
            : stars(in: reference)
        guard !Task.isCancelled else { return nil }
        progress(0.1)
        guard referenceCandidates.count >= 6 else {
            return (referenceCandidates.count, Array(repeating: nil, count: moving.count))
        }
        let fineScale = min(1, 2048 / max(extent.width, extent.height))
        let centroidSeeds = referenceCentroidSeeds(
            reference, stars: referenceCandidates, usesSelectedStars: usesSelectedStars,
            skyMask: skyMask, extent: extent, fineScale: fineScale, maximumPerCell: maximumPerCell,
            maximumCount: starLimit, context: context)
        let referenceCentroids = StarCentroid.measure(
            in: reference, near: centroidSeeds,
            searchRadius: usesSelectedStars ? max(4, 4 / fineScale) : max(3, 1.5 / fineScale), context: context
        ).compactMap { $0 }
        guard !Task.isCancelled else { return nil }
        progress(0.2)
        guard referenceCentroids.count >= 6 else {
            return (referenceCentroids.count, Array(repeating: nil, count: moving.count))
        }
        let referenceStars = refinedReferenceStars(
            referenceCandidates, centroids: referenceCentroids, usesSelectedStars: usesSelectedStars)
        let registration = StarRegistration(reference: referenceStars, tolerance: Float(2 / scale))
        let radius = min(32, max(4, 4 / scale))
        var regionalRegistrations: [StarRegistration]?

        func affineApproximation(project: (CGPoint) -> CGPoint) -> CGAffineTransform {
            let center = CGPoint(x: extent.midX, y: extent.midY)
            let origin = project(center)
            let x = project(CGPoint(x: center.x + 1, y: center.y))
            let y = project(CGPoint(x: center.x, y: center.y + 1))
            let a = x.x - origin.x
            let b = x.y - origin.y
            let c = y.x - origin.x
            let d = y.y - origin.y
            return CGAffineTransform(
                a: a, b: b, c: c, d: d,
                tx: origin.x - a * center.x - c * center.y,
                ty: origin.y - b * center.x - d * center.y
            )
        }

        func isBetter(_ candidate: StarAlignment, than current: StarAlignment?) -> Bool {
            guard let current else { return true }
            if candidate.matches.count >= current.matches.count + 3 { return true }
            if current.matches.count >= candidate.matches.count + 3 { return false }
            return candidate.validationP90 < current.validationP90
                || (candidate.validationP90 == current.validationP90
                    && candidate.matches.count > current.matches.count)
        }

        /// Aligns one photo, using an already aligned photo to predict where its stars should be.
        func align(
            _ image: CIImage, stars movingStars: [StarPoint], adjacentEstimate: StarRegistration.Estimate?,
            anchorAlignment: StarAlignment?
        ) -> (estimate: StarAlignment?, isReferenceAnchored: Bool) {
            let sequentialSeed = adjacentEstimate.map { adjacent in
                if let anchorAlignment {
                    return affineApproximation {
                        anchorAlignment.project($0.applying(adjacent.matrix))
                    }
                }
                return adjacent.matrix
            }
            let directEstimate = registration.estimate(moving: movingStars)
            let directSeed = directEstimate?.matrix
            let directPairs = directEstimate?.matches.map {
                StarAlignment.Match(reference: $0.reference, moving: $0.moving)
            }
            let adjacentPairs = adjacentEstimate?.matches.map {
                StarAlignment.Match(
                    reference: anchorAlignment?.project($0.reference) ?? $0.reference,
                    moving: $0.moving
                )
            }
            let seeds = alignmentSeeds(
                sequential: sequentialSeed, direct: directSeed, directPairs: directPairs)
            var estimate: StarAlignment?
            var usesCoarseCorrespondences = false
            for candidate in seeds {
                if let refined = refineAlignment(
                    in: image, referenceCentroids: referenceCentroids, seed: candidate.transform,
                    extent: extent, searchRadius: radius, context: context,
                    alignmentSolver: alignmentSolver),
                    isBetter(refined, than: estimate)
                {
                    estimate = refined
                    usesCoarseCorrespondences = false
                }
                if let correspondences = candidate.correspondences,
                    let refined = StarAlignment.refine(
                        correspondences, coarse: candidate.transform, extent: extent, searchRadius: radius,
                        solver: alignmentSolver)
                {
                    if isBetter(refined, than: estimate) {
                        estimate = refined
                        usesCoarseCorrespondences = true
                    }
                }
            }
            if needsGlobalRefinement(estimate, usesCoarse: usesCoarseCorrespondences),
                let adjacentEstimate, let anchorAlignment, let sequentialSeed
            {
                let transform = adjacentEstimate.matrix
                let relative = simd_double3x3(
                    columns: (
                        SIMD3(transform.a, transform.b, 0), SIMD3(transform.c, transform.d, 0),
                        SIMD3(transform.tx, transform.ty, 1)
                    ))
                if let refined = refinePredictedAlignment(
                    moving: image, referenceCentroids: referenceCentroids,
                    homography: anchorAlignment.homography * relative, coarse: sequentialSeed,
                    extent: extent, searchRadius: min(8, max(4, 3 / fineScale)),
                    context: context, solver: alignmentSolver)
                {
                    if isBetter(refined, than: estimate) {
                        estimate = refined
                        usesCoarseCorrespondences = false
                    }
                }
            }
            if needsGlobalRefinement(estimate, usesCoarse: usesCoarseCorrespondences) {
                if regionalRegistrations == nil {
                    regionalRegistrations = makeRegionalRegistrations(
                        referenceStars: referenceStars, extent: extent, tolerance: Float(2 / scale))
                }
                let refined = refineRegionalAlignment(
                    reference: reference, moving: image, referenceCentroids: referenceCentroids,
                    movingStars: movingStars, registrations: regionalRegistrations ?? [], extent: extent,
                    centroidRadius: min(16, max(4, 3 / fineScale)), context: context, solver: alignmentSolver)
                if let refined, isBetter(refined, than: estimate) { estimate = refined }
            }
            let isReferenceAnchored = estimate != nil
            if estimate == nil, let adjacentPairs, let sequentialSeed {
                estimate = StarAlignment.refine(
                    adjacentPairs, coarse: sequentialSeed, extent: extent, searchRadius: radius,
                    solver: alignmentSolver)
            }
            return (estimate, isReferenceAnchored)
        }

        let images = Array(moving)
        var estimates: [StarAlignment?] = []
        var movingStars: [[StarPoint]] = []
        var anchors: [AlignmentAnchor] = []
        var latest = AlignmentAnchor(index: -1, registration: registration, alignment: nil)
        for (index, image) in images.enumerated() {
            guard !Task.isCancelled else { return nil }
            movingStars.append(stars(in: image))
            let result = align(
                image, stars: movingStars[index],
                adjacentEstimate: latest.registration.estimate(moving: movingStars[index]),
                anchorAlignment: latest.alignment)
            estimates.append(result.estimate)
            if result.isReferenceAnchored {
                latest = AlignmentAnchor(
                    index: index,
                    registration: StarRegistration(reference: movingStars[index], tolerance: Float(2 / scale)),
                    alignment: result.estimate)
                anchors.append(latest)
            }
            progress(0.2 + 0.8 * Double(index + 1) / Double(images.count))
        }

        // With a base from the middle of the night, the first photos are the farthest from it and had no aligned
        // photo to follow yet. Work back to them from the photos that succeeded later.
        var pending = images.indices.filter { index in !anchors.contains { $0.index == index } }
        var compared = Array(repeating: Set<Int>(), count: images.count)
        var bestMatchCount = Array(repeating: 0, count: images.count)
        var foundMore = !anchors.isEmpty
        while foundMore {
            foundMore = false
            for index in pending.reversed() {
                var best: (anchor: AlignmentAnchor, estimate: StarRegistration.Estimate)?
                for anchor in retryAnchors(for: index, from: anchors) where !compared[index].contains(anchor.index) {
                    guard !Task.isCancelled else { return nil }
                    compared[index].insert(anchor.index)
                    if let estimate = anchor.registration.estimate(moving: movingStars[index]),
                        estimate.matches.count > bestMatchCount[index]
                    {
                        bestMatchCount[index] = estimate.matches.count
                        best = (anchor, estimate)
                    }
                }
                guard let best else { continue }
                let result = align(
                    images[index], stars: movingStars[index], adjacentEstimate: best.estimate,
                    anchorAlignment: best.anchor.alignment)
                guard result.isReferenceAnchored else { continue }
                estimates[index] = result.estimate
                pending.removeAll { $0 == index }
                anchors.append(
                    AlignmentAnchor(
                        index: index,
                        registration: StarRegistration(reference: movingStars[index], tolerance: Float(2 / scale)),
                        alignment: result.estimate))
                foundMore = true
            }
        }
        guard !Task.isCancelled else { return nil }
        return (referenceCentroids.count, estimates)
    }

    private static func detectStars(
        in image: CIImage, maskPixels: [UInt8]?, scale: CGFloat, bounds: CGRect, context: CIContext,
        spreadAcross extent: CGRect? = nil, maximumPerCell: Int = 6, maximumCount: Int? = nil
    ) -> [StarPoint] {
        let gray = CIFilter.colorControls()
        gray.inputImage = image
        gray.saturation = 0

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = gray.outputImage
        blur.radius = 1.2

        let filtered = (blur.outputImage ?? gray.outputImage ?? image).cropped(to: bounds)

        let width = Int(bounds.width)
        let height = Int(bounds.height)
        guard width > 10, height > 10 else { return [] }

        let rgba = detectionPixels(filtered, bounds: bounds, context: context)
        var luminance = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                luminance[y * width + x] =
                    0.2126 * Float(rgba[i]) + 0.7152 * Float(rgba[i + 1]) + 0.0722 * Float(rgba[i + 2])
            }
        }

        // LoG approximation with a 4-neighborhood Laplacian.
        var laplacian = [Float](repeating: 0, count: width * height)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let c = luminance[y * width + x]
                let n = luminance[(y - 1) * width + x]
                let s = luminance[(y + 1) * width + x]
                let e = luminance[y * width + (x + 1)]
                let w = luminance[y * width + (x - 1)]
                laplacian[y * width + x] = max(0, 4 * c - n - s - e - w)
            }
        }

        var stats = (sum: Float(0), sum2: Float(0), count: Float(0))
        for (index, value) in laplacian.enumerated() {
            if let maskPixels, maskPixels[index * 4] < 128 { continue }
            stats.sum += value
            stats.sum2 += value * value
            stats.count += 1
        }
        let mean = stats.sum / max(stats.count, 1)
        let variance = max(0, stats.sum2 / max(stats.count, 1) - mean * mean)
        let std = sqrt(variance)
        let threshold = mean + std * 2.2

        var stars: [StarPoint] = []
        stars.reserveCapacity(300)

        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                if let maskPixels, maskPixels[(y * width + x) * 4] < 128 { continue }
                let value = laplacian[y * width + x]
                if value < threshold { continue }

                var localMax = true
                for oy in -1...1 {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        let neighbor = laplacian[(y + oy) * width + (x + ox)]
                        if neighbor > value || (neighbor == value && (oy < 0 || (oy == 0 && ox < 0))) {
                            localMax = false
                            break
                        }
                    }
                    if !localMax { break }
                }
                if !localMax { continue }

                let xOffset = peakOffset(
                    before: laplacian[y * width + x - 1], peak: value, after: laplacian[y * width + x + 1])
                let yOffset = peakOffset(
                    before: laplacian[(y - 1) * width + x], peak: value, after: laplacian[(y + 1) * width + x])
                // Bitmap rows are top-down; the affine warp operates in Core Image's Y-up coordinates.
                let sx = Float((bounds.minX + CGFloat(x) + 0.5 + CGFloat(xOffset)) / scale)
                let sy = Float((bounds.maxY - CGFloat(y) - 0.5 - CGFloat(yOffset)) / scale)
                stars.append(StarPoint(x: sx, y: sy, brightness: value))
            }
        }

        let sorted = stars.sorted { $0.brightness > $1.brightness }
        guard let extent else { return Array(sorted.prefix(maximumCount ?? 80)) }
        return spatiallyDistributedStars(
            sorted, across: extent, maximumPerCell: maximumPerCell, maximumCount: maximumCount)
    }

    private static func spatiallyDistributedStars(
        _ sortedStars: [StarPoint], across extent: CGRect, maximumPerCell: Int = 6, maximumCount: Int? = nil
    ) -> [StarPoint] {
        var perCell = [Int](repeating: 0, count: 24)
        let distributed = sortedStars.filter { star in
            let x = min(5, max(0, Int(6 * (CGFloat(star.x) - extent.minX) / extent.width)))
            let y = min(3, max(0, Int(4 * (CGFloat(star.y) - extent.minY) / extent.height)))
            let i = y * 6 + x
            guard perCell[i] < maximumPerCell else { return false }
            perCell[i] += 1
            return true
        }
        guard let maximumCount else { return distributed }
        return Array(distributed.prefix(maximumCount))
    }

    private static func detectionPixels(_ image: CIImage, bounds: CGRect, context: CIContext) -> [UInt8] {
        let rowBytes = Int(bounds.width) * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * Int(bounds.height))
        context.render(
            image, toBitmap: &pixels, rowBytes: rowBytes, bounds: bounds, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return pixels
    }

    private static func peakOffset(before: Float, peak: Float, after: Float) -> Float {
        0.5 * (after - before) / (2 * peak - before - after)
    }

    @concurrent static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) async -> StackImage? {
        guard resolution > 0, mask.count == resolution * resolution,
            mask.contains(where: { $0 > 0 }), !Task.isCancelled
        else { return nil }

        let pixelCount = resolution * resolution
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
        for i in 0..<pixelCount {
            if i.isMultiple(of: 4096), Task.isCancelled { return nil }
            let strength = mask[i]
            let alpha = UInt8(Double(strength) * 0.42)
            rgba[i * 4 + 3] = alpha

            // premultiplied alpha to avoid edge color bleed.
            rgba[i * 4] = UInt8((Int(alpha) * 255) / 255)
            rgba[i * 4 + 1] = UInt8((Int(alpha) * 90) / 255)
            rgba[i * 4 + 2] = UInt8((Int(alpha) * 40) / 255)
        }

        guard !Task.isCancelled else { return nil }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
            let cgImage = CGImage(
                width: resolution,
                height: resolution,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: resolution * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            return nil
        }

        return StackImage(cgImage: cgImage)
    }

    static func normalizedCIImage(from image: StackImage) -> CIImage? {
        #if os(macOS)
        return image.normalizedCIImage
        #else
        if let cgImage = image.cgImage {
            return CIImage(cgImage: cgImage)
                .oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        if let ciImage = image.ciImage {
            return ciImage.oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        return nil
        #endif
    }

    /// Uses linear sensor data for RAW photos instead of the developed image shown in the app.
    static func stackingCIImage(from image: StackImage) -> CIImage? {
        #if os(macOS)
        return image.stackingCIImage
        #else
        guard let linearRaw = image.linearRaw else { return normalizedCIImage(from: image) }
        return linearRaw.oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        #endif
    }

    private static func fitToExtent(_ image: CIImage, target: CGRect) -> CIImage {
        let sx = target.width / image.extent.width
        let sy = target.height / image.extent.height
        let scale = max(sx, sy)

        let scaled: CIImage
        if abs(scale - 1) < 0.001 {
            scaled = image
        } else {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = image
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1
            scaled = (lanczos.outputImage ?? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        }

        let tx = target.midX - scaled.extent.midX
        let ty = target.midY - scaled.extent.midY

        return
            scaled
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .cropped(to: target)
    }

    private static func blendSkyAndGround(
        sky: CIImage,
        ground: CIImage,
        skyMask: CIImage,
        softenedSkyMask: CIImage,
        policy: BlendPolicy,
        exposureCompensation: Double,
        extent: CGRect
    ) -> CIImage {
        let opaqueSky = sky.composited(over: ground).cropped(to: extent)
        switch policy {
        case .hardMask, .alphaBlend, .featherBlend:
            let blend = CIFilter.blendWithMask()
            blend.inputImage = opaqueSky
            blend.backgroundImage = ground
            blend.maskImage = softenedSkyMask
            return (blend.outputImage ?? opaqueSky).cropped(to: extent)

        case .exposureMerge:
            let blend = CIFilter.blendWithMask()
            blend.inputImage = opaqueSky
            blend.backgroundImage = adjustGroundExposure(ground, compensation: exposureCompensation)
            blend.maskImage = softenedSkyMask
            return (blend.outputImage ?? opaqueSky).cropped(to: extent)

        case .luminanceGuidedBlend:
            let grayscale = CIFilter.colorControls()
            grayscale.inputImage = opaqueSky
            grayscale.saturation = 0

            let boosted = CIFilter.gammaAdjust()
            boosted.inputImage = grayscale.outputImage
            boosted.power = 0.72
            let luminanceMask = (boosted.outputImage ?? grayscale.outputImage ?? sky).cropped(to: extent)

            // Both masks agree away from the boundary, so luminance cannot leak ground into dark sky.
            let guide = CIFilter.blendWithMask()
            guide.inputImage = softenedSkyMask
            guide.backgroundImage = skyMask
            guide.maskImage = luminanceMask
            let finalMask = (guide.outputImage ?? skyMask).cropped(to: extent)

            let blend = CIFilter.blendWithMask()
            blend.inputImage = opaqueSky
            blend.backgroundImage = ground
            blend.maskImage = finalMask
            return (blend.outputImage ?? opaqueSky).cropped(to: extent)
        }

    }

    private static func adjustGroundExposure(_ ground: CIImage, compensation: Double) -> CIImage {
        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = ground
        exposure.ev = Float(-0.4 + min(max(compensation, 0), 1) * 1.2)
        return exposure.outputImage ?? ground
    }

    private static func softenedMask(_ mask: CIImage, radius: CGFloat, extent: CGRect) -> CIImage {
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mask.clampedToExtent()
        blur.radius = Float(max(radius, 0.001))
        return (blur.outputImage ?? mask).cropped(to: extent)
    }

    private static func invertMask(_ mask: CIImage, extent: CGRect) -> CIImage {
        let invert = CIFilter.colorInvert()
        invert.inputImage = mask
        return (invert.outputImage ?? mask).cropped(to: extent)
    }

    private static func makeStarRegionMask(
        reference: CIImage,
        selectedDetectedStars: [DetectedStarState],
        extent: CGRect,
        context: CIContext
    ) -> CIImage? {

        let maskWidth = 1024
        let ratio = Double(extent.height / max(extent.width, 1))
        let maskHeight = max(Int(Double(maskWidth) * ratio), 64)
        var bytes = [UInt8](repeating: 0, count: maskWidth * maskHeight)

        let radius = 2

        if !selectedDetectedStars.isEmpty {
            for star in selectedDetectedStars {
                let normalizedX = min(max(star.x, 0), 1)
                let normalizedY = min(max(star.y, 0), 1)
                let cx = Int(normalizedX * Double(maskWidth - 1))
                let cy = Int(normalizedY * Double(maskHeight - 1))
                let minX = max(0, cx - radius)
                let maxX = min(maskWidth - 1, cx + radius)
                let minY = max(0, cy - radius)
                let maxY = min(maskHeight - 1, cy + radius)

                for y in minY...maxY {
                    for x in minX...maxX {
                        let dx = x - cx
                        let dy = y - cy
                        if dx * dx + dy * dy <= radius * radius {
                            bytes[y * maskWidth + x] = 255
                        }
                    }
                }
            }
        } else {
            guard let cg = context.createCGImage(reference, from: extent) else { return nil }
            let referenceImage = StackImage(cgImage: cg)
            guard let stars = try? detectStarsDoG(from: referenceImage, maxDimension: 1536) else { return nil }
            guard !stars.isEmpty else { return nil }

            let scaleX = Double(maskWidth) / Double(max(referenceImage.size.width, 1))
            let scaleY = Double(maskHeight) / Double(max(referenceImage.size.height, 1))
            for star in stars {
                let cx = Int(Double(star.x) * scaleX)
                let cy = Int(Double(star.y) * scaleY)
                let minX = max(0, cx - radius)
                let maxX = min(maskWidth - 1, cx + radius)
                let minY = max(0, cy - radius)
                let maxY = min(maskHeight - 1, cy + radius)

                for y in minY...maxY {
                    for x in minX...maxX {
                        let dx = x - cx
                        let dy = y - cy
                        if dx * dx + dy * dy <= radius * radius {
                            bytes[y * maskWidth + x] = 255
                        }
                    }
                }
            }
        }

        guard bytes.contains(where: { $0 > 0 }) else { return nil }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let cgMask = CGImage(
                width: maskWidth,
                height: maskHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: maskWidth,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            return nil
        }

        let mask = CIImage(cgImage: cgMask)
            .transformed(
                by: CGAffineTransform(scaleX: extent.width / CGFloat(maskWidth), y: extent.height / CGFloat(maskHeight))
            )
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        return softenedMask(mask, radius: 1.8, extent: extent)
    }

    static func makeGroundMask(
        extent: CGRect,
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> CIImage? {
        guard brushMaskResolution > 0,
            groundBrushMask.count == brushMaskResolution * brushMaskResolution
        else {
            return nil
        }

        guard let provider = CGDataProvider(data: Data(groundBrushMask) as CFData),
            let cgMask = CGImage(
                width: brushMaskResolution,
                height: brushMaskResolution,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: brushMaskResolution,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            return nil
        }

        let mask = CIImage(cgImage: cgMask)
            .transformed(
                by: CGAffineTransform(
                    scaleX: extent.width / CGFloat(brushMaskResolution),
                    y: extent.height / CGFloat(brushMaskResolution))
            )
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        return mask
    }
}
