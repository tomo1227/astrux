//
//  ImageStackProcessor.swift
//  StarStacker
//

import Accelerate
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

#if !os(macOS)
import UIKit
#endif

struct ImageStackProcessor {
    nonisolated private static let sharedCIContext = CIContext()

    nonisolated static func detectStarsDoG(from image: StackImage, maxDimension: Int) -> [StarPoint] {
        guard let ciImage = normalizedCIImage(from: image) else { return [] }

        let context = sharedCIContext
        let extent = ciImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return [] }

        guard let cgImage = context.createCGImage(ciImage, from: extent) else { return [] }

        return StarDetectProcessor.detectStarsDoG(from: cgImage, maxDimension: maxDimension)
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

    nonisolated static func buildStackedImage(
        from images: [StackImage],
        skyMode: StackMode,
        groundMode: StackMode,
        blendPolicy: BlendPolicy,
        percentile: Double,
        sigmaClipSigma: Double,
        weightedStarBoost: Double,
        featherRadius: Double,
        exposureCompensation: Double,
        preserveForeground: Bool,
        selectedDetectedStars: [DetectedStarState],
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> StackImage? {
        guard let first = images.first,
            let firstCI = normalizedCIImage(from: first)
        else {
            return nil
        }

        let context = CIContext()
        let targetExtent = firstCI.extent.integral

        let preparedImages = images.compactMap { image -> CIImage? in
            guard let ci = normalizedCIImage(from: image) else { return nil }
            return fitToExtent(ci, target: targetExtent)
        }

        guard preparedImages.count >= 2 else { return nil }

        let alignedImages = alignImages(preparedImages, context: context, extent: targetExtent)
        guard !alignedImages.isEmpty else { return nil }

        let groundMask = makeGroundMask(
            extent: targetExtent,
            groundBrushMask: groundBrushMask,
            brushMaskResolution: brushMaskResolution
        )
        let skyMask = groundMask.map { invertMask($0, extent: targetExtent) }
        // 検出点ベースの星保護マスクは点状アーティファクトを誘発しやすいため無効化。
        let starMask: CIImage? = nil
        let normalizedAligned = normalizeExposure(
            alignedImages,
            mask: skyMask,
            extent: targetExtent,
            context: context
        )

        let stackedSky =
            stackAlignedFrames(
                normalizedAligned,
                mode: skyMode,
                percentile: percentile,
                sigmaClipSigma: sigmaClipSigma,
                weightedStarBoost: weightedStarBoost,
                extent: targetExtent,
                context: context,
                skyMask: skyMask,
                starMask: starMask
            ) ?? alignedImages[0]

        let denoiseAnchorSky = makeDenoiseAnchorImage(
            images: normalizedAligned,
            mask: skyMask,
            extent: targetExtent,
            context: context
        )
        let stabilizedSky = blendWithDenoiseAnchor(
            image: stackedSky,
            anchor: denoiseAnchorSky,
            mode: skyMode,
            frameCount: normalizedAligned.count,
            extent: targetExtent
        )

        let groundImage =
            stackAlignedFrames(
                normalizedAligned,
                mode: groundMode,
                percentile: percentile,
                sigmaClipSigma: sigmaClipSigma,
                weightedStarBoost: weightedStarBoost,
                extent: targetExtent,
                context: context,
                skyMask: groundMask,
                starMask: nil
            ) ?? alignedImages[0]

        let stacked: CIImage
        if preserveForeground,
            let groundMask,
            let skyMask
        {
            stacked = blendSkyAndGround(
                sky: stabilizedSky,
                ground: groundImage,
                skyMask: skyMask,
                groundMask: groundMask,
                starMask: starMask,
                policy: blendPolicy,
                featherRadius: featherRadius,
                exposureCompensation: exposureCompensation,
                extent: targetExtent
            )
        } else {
            stacked = stabilizedSky
        }

        let luminanceAnchored = matchLuminanceToReference(
            image: stacked,
            reference: normalizedAligned[0],
            extent: targetExtent,
            context: context
        )
        let highlightProtected = limitPeakHighlightIfNeeded(
            image: luminanceAnchored,
            extent: targetExtent,
            context: context
        )
        let output = reduceSkyNoise(
            image: highlightProtected,
            skyMask: skyMask,
            starMask: starMask,
            frameCount: normalizedAligned.count,
            extent: targetExtent
        )

        guard let cgImage = context.createCGImage(output, from: targetExtent) else {
            return nil
        }

        #if os(macOS)
        return StackImage(cgImage: cgImage)
        #else
        return StackImage(cgImage: cgImage, scale: first.scale, orientation: .up)
        #endif
    }

    private static func stackAlignedFrames(
        _ images: [CIImage],
        mode: StackMode,
        percentile: Double,
        sigmaClipSigma: Double,
        weightedStarBoost: Double,
        extent: CGRect,
        context: CIContext,
        skyMask: CIImage?,
        starMask: CIImage?
    ) -> CIImage? {
        guard !images.isEmpty else { return nil }
        let luminanceScores = maskedLuminanceScores(images: images, mask: skyMask, extent: extent, context: context)

        switch mode {
        case .mean:
            let candidates = trimmedImages(images: images, scores: luminanceScores, lower: 0.12, upper: 0.12)
            return meanComposite(candidates, extent: extent)
        case .max:
            return maximumComposite(images, extent: extent)
        case .percentile:
            let candidates = trimmedImages(images: images, scores: luminanceScores, lower: 0.10, upper: 0.20)
            guard let meanImage = meanComposite(candidates, extent: extent),
                let maxImage = maximumComposite(images, extent: extent)
            else {
                return nil
            }
            let p = min(max(percentile, 0.5), 0.98)
            let t = (p - 0.5) / 0.48
            // max成分は白飛びを作りやすいので、上限を抑える。
            return mixImages(base: meanImage, accent: maxImage, factor: min(t, 0.35), extent: extent)
        case .median:
            let sorted = luminanceScores.sorted(by: { $0.score < $1.score })
            let radius = max(1, sorted.count / 4)
            let center = sorted.count / 2
            let low = max(0, center - radius)
            let high = min(sorted.count - 1, center + radius)
            let selected = Array(sorted[low...high]).map(\.index)
            let candidates = selected.isEmpty ? images : selected.map { images[$0] }
            return meanComposite(candidates, extent: extent)
        case .sigmaClipMean:
            let keep = sigmaClipIndices(scores: luminanceScores, sigma: Float(max(sigmaClipSigma, 0.1)))
            let candidates = keep.isEmpty ? images : keep.map { images[$0] }
            return meanComposite(candidates, extent: extent)
        case .weightedMean:
            let weights = normalizedWeights(
                scores: luminanceScores,
                starMask: starMask,
                images: images,
                extent: extent,
                context: context,
                starBoost: Float(max(weightedStarBoost, 1.0))
            )
            return weightedMeanComposite(images: images, weights: weights, extent: extent)
        }
    }

    private static func meanComposite(_ images: [CIImage], extent: CGRect) -> CIImage? {
        guard let first = images.first else { return nil }
        var sumImage = first

        for image in images.dropFirst() {
            let addFilter = CIFilter.additionCompositing()
            addFilter.inputImage = image
            addFilter.backgroundImage = sumImage
            guard let output = addFilter.outputImage else { return nil }
            sumImage = output.cropped(to: extent)
        }

        let divisor = CGFloat(max(images.count, 1))
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = sumImage
        matrix.rVector = CIVector(x: 1.0 / divisor, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: 1.0 / divisor, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: 1.0 / divisor, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return matrix.outputImage?.cropped(to: extent)
    }

    private static func maximumComposite(_ images: [CIImage], extent: CGRect) -> CIImage? {
        guard let first = images.first else { return nil }
        var stacked = first
        for image in images.dropFirst() {
            let filter = CIFilter.maximumCompositing()
            filter.inputImage = image
            filter.backgroundImage = stacked
            guard let output = filter.outputImage else { return nil }
            stacked = output.cropped(to: extent)
        }
        return stacked
    }

    private static func weightedMeanComposite(images: [CIImage], weights: [Float], extent: CGRect) -> CIImage? {
        guard images.count == weights.count, let first = images.first else { return nil }
        var weightedSum: CIImage?

        for (index, image) in images.enumerated() {
            let w = max(weights[index], 0.0001)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            matrix.rVector = CIVector(x: CGFloat(w), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(w), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(w), w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            guard let weighted = matrix.outputImage?.cropped(to: extent) else { continue }

            if let current = weightedSum {
                let addFilter = CIFilter.additionCompositing()
                addFilter.inputImage = weighted
                addFilter.backgroundImage = current
                weightedSum = addFilter.outputImage?.cropped(to: extent)
            } else {
                weightedSum = weighted
            }
        }

        guard let sum = weightedSum else { return first }
        let totalWeight = max(weights.reduce(0, +), 0.0001)
        let inv = 1.0 / CGFloat(totalWeight)
        let normalize = CIFilter.colorMatrix()
        normalize.inputImage = sum
        normalize.rVector = CIVector(x: inv, y: 0, z: 0, w: 0)
        normalize.gVector = CIVector(x: 0, y: inv, z: 0, w: 0)
        normalize.bVector = CIVector(x: 0, y: 0, z: inv, w: 0)
        normalize.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return normalize.outputImage?.cropped(to: extent)
    }

    private static func mixImages(base: CIImage, accent: CIImage, factor: Double, extent: CGRect) -> CIImage {
        let t = CGFloat(min(max(factor, 0), 1))

        let baseScale = CIFilter.colorMatrix()
        baseScale.inputImage = base
        baseScale.rVector = CIVector(x: 1 - t, y: 0, z: 0, w: 0)
        baseScale.gVector = CIVector(x: 0, y: 1 - t, z: 0, w: 0)
        baseScale.bVector = CIVector(x: 0, y: 0, z: 1 - t, w: 0)
        baseScale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let accentScale = CIFilter.colorMatrix()
        accentScale.inputImage = accent
        accentScale.rVector = CIVector(x: t, y: 0, z: 0, w: 0)
        accentScale.gVector = CIVector(x: 0, y: t, z: 0, w: 0)
        accentScale.bVector = CIVector(x: 0, y: 0, z: t, w: 0)
        accentScale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let addFilter = CIFilter.additionCompositing()
        addFilter.inputImage = accentScale.outputImage
        addFilter.backgroundImage = baseScale.outputImage
        return (addFilter.outputImage ?? base).cropped(to: extent)
    }

    private static func maskedLuminanceScores(
        images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> [(index: Int, score: Float)] {
        images.enumerated().map { index, image in
            let prepared: CIImage
            if let mask {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = image
                blend.backgroundImage = CIImage(color: .black).cropped(to: extent)
                blend.maskImage = mask
                prepared = (blend.outputImage ?? image).cropped(to: extent)
            } else {
                prepared = image
            }

            let gray = CIFilter.colorControls()
            gray.inputImage = prepared
            gray.saturation = 0
            let average = CIFilter.areaAverage()
            average.inputImage = gray.outputImage ?? prepared
            average.extent = extent

            guard let output = average.outputImage else { return (index, 0) }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(
                output,
                toBitmap: &pixel,
                rowBytes: 4,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
            return (index, Float(pixel[0]) / 255.0)
        }
    }

    private static func sigmaClipIndices(scores: [(index: Int, score: Float)], sigma: Float) -> [Int] {
        guard !scores.isEmpty else { return [] }
        let values = scores.map(\.score)
        let mean = values.reduce(0, +) / Float(values.count)
        let variance =
            values.reduce(Float(0)) { partial, value in
                let d = value - mean
                return partial + d * d
            } / Float(values.count)
        let std = max(sqrt(max(variance, 0)), 0.0001)
        let k = max(sigma, 0.1)

        return
            scores
            .filter { abs($0.score - mean) <= k * std }
            .map(\.index)
    }

    private static func normalizedWeights(
        scores: [(index: Int, score: Float)],
        starMask: CIImage?,
        images: [CIImage],
        extent: CGRect,
        context: CIContext,
        starBoost: Float
    ) -> [Float] {
        var weights = Array(repeating: Float(1), count: images.count)

        let sortedValues = scores.map(\.score).sorted()
        let median: Float
        if sortedValues.isEmpty {
            median = 0.5
        } else {
            median = sortedValues[sortedValues.count / 2]
        }

        // 「明るいほど有利」をやめ、中央値に近い露出を高評価にする。
        for score in scores {
            let denom = max(median, 0.04)
            let deviation = abs(score.score - median) / denom
            weights[score.index] = 1.0 / (1.0 + deviation * 2.2)
        }

        if let starMask {
            let starScores = maskedLuminanceScores(images: images, mask: starMask, extent: extent, context: context)
            for starScore in starScores {
                let boostBase = 1 + max(0, starScore.score) * max(0, starBoost - 1)
                let boost = min(boostBase, 1.8)
                weights[starScore.index] *= boost
            }
        }

        let sum = max(weights.reduce(0, +), 0.0001)
        return weights.map { max($0 / sum, 0.0001) }
    }

    private static func trimmedImages(
        images: [CIImage],
        scores: [(index: Int, score: Float)],
        lower: Double,
        upper: Double
    ) -> [CIImage] {
        guard images.count >= 4, scores.count == images.count else { return images }
        let sorted = scores.sorted(by: { $0.score < $1.score })
        let dropLow = Int(Double(sorted.count) * min(max(lower, 0), 0.45))
        let dropHigh = Int(Double(sorted.count) * min(max(upper, 0), 0.45))
        let start = min(max(0, dropLow), sorted.count - 1)
        let end = max(start, sorted.count - 1 - dropHigh)
        let indices = sorted[start...end].map(\.index)
        let selected = indices.map { images[$0] }
        return selected.isEmpty ? images : selected
    }

    private static func normalizeExposure(
        _ images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> [CIImage] {
        guard !images.isEmpty else { return images }
        let scores = maskedLuminanceScores(images: images, mask: mask, extent: extent, context: context)
        guard let ref = scores.first?.score else { return images }

        return images.enumerated().map { index, image in
            let score = max(scores.first(where: { $0.index == index })?.score ?? ref, 0.001)
            let ratio = ref / score
            let gain = min(max(ratio, 0.68), 1.28)
            return applyGain(image, gain: gain, extent: extent)
        }
    }

    private static func matchLuminanceToReference(
        image: CIImage,
        reference: CIImage,
        extent: CGRect,
        context: CIContext
    ) -> CIImage {
        let current = max(averageLuminance(image: image, extent: extent, context: context), 0.001)
        let target = max(averageLuminance(image: reference, extent: extent, context: context), 0.001)
        let ratio = target / current
        let clamped = min(max(ratio, 0.58), 1.02)
        return applyGain(image, gain: clamped, extent: extent)
    }

    private static func limitPeakHighlightIfNeeded(image: CIImage, extent: CGRect, context: CIContext) -> CIImage {
        let areaMax = CIFilter.areaMaximum()
        areaMax.inputImage = image
        areaMax.extent = extent
        guard let maxPixel = areaMax.outputImage else { return image }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            maxPixel,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )

        let peak = Float(max(pixel[0], max(pixel[1], pixel[2]))) / 255.0
        if peak <= 0.90 { return image }

        let targetPeak: Float = 0.86
        let gain = max(min(targetPeak / max(peak, 0.001), 1.0), 0.18)
        return applyGain(image, gain: gain, extent: extent)
    }

    private static func reduceSkyNoise(
        image: CIImage,
        skyMask: CIImage?,
        starMask: CIImage?,
        frameCount: Int,
        extent: CGRect
    ) -> CIImage {
        let count = max(frameCount, 1)
        let t = min(max(Float(count - 2) / 8.0, 0), 1)

        let denoise = CIFilter.noiseReduction()
        denoise.inputImage = image
        // 枚数が少ないケースで体感できるよう、ノイズ低減を一段強める。
        denoise.noiseLevel = 0.060 - t * 0.020
        denoise.sharpness = 0.28 + t * 0.12
        let denoisedPass1 = (denoise.outputImage ?? image).cropped(to: extent)

        let denoise2 = CIFilter.noiseReduction()
        denoise2.inputImage = denoisedPass1
        denoise2.noiseLevel = 0.020 - t * 0.006
        denoise2.sharpness = 0.20
        let denoised = (denoise2.outputImage ?? denoisedPass1).cropped(to: extent)

        var applyMask: CIImage
        if let skyMask {
            applyMask = softenedMask(skyMask, radius: 1.8, extent: extent)
        } else {
            applyMask = CIImage(color: .white).cropped(to: extent)
        }

        if let starMask {
            // 星近傍を保護しつつ、周辺空のノイズ低減は効かせる。
            let starProtect = invertMask(softenedMask(starMask, radius: 2.6, extent: extent), extent: extent)
            let multiply = CIFilter.multiplyCompositing()
            multiply.inputImage = applyMask
            multiply.backgroundImage = starProtect
            applyMask = (multiply.outputImage ?? applyMask).cropped(to: extent)
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = denoised
        blend.backgroundImage = image
        blend.maskImage = applyMask
        let denoisedSky = (blend.outputImage ?? image).cropped(to: extent)
        return recoverStarDetail(image: denoisedSky, starMask: starMask, frameCount: count, extent: extent)
    }

    private static func recoverStarDetail(image: CIImage, starMask: CIImage?, frameCount: Int, extent: CGRect)
        -> CIImage
    {
        guard let starMask else { return image }
        // ノイズ再増幅を防ぐため、シャープ復元は控えめにする。
        let sharpenAmount: Float = frameCount >= 8 ? 0.20 : (frameCount >= 4 ? 0.12 : 0.05)

        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = image
        sharpen.sharpness = sharpenAmount
        let sharpened = (sharpen.outputImage ?? image).cropped(to: extent)

        let starRegion = softenedMask(starMask, radius: 1.6, extent: extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = sharpened
        blend.backgroundImage = image
        blend.maskImage = starRegion
        return (blend.outputImage ?? image).cropped(to: extent)
    }

    private static func makeDenoiseAnchorImage(
        images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> CIImage? {
        guard !images.isEmpty else { return nil }
        let scores = maskedLuminanceScores(images: images, mask: mask, extent: extent, context: context)
        let candidates = trimmedImages(images: images, scores: scores, lower: 0.15, upper: 0.20)
        return meanComposite(candidates, extent: extent)
    }

    private static func blendWithDenoiseAnchor(
        image: CIImage,
        anchor: CIImage?,
        mode: StackMode,
        frameCount: Int,
        extent: CGRect
    ) -> CIImage {
        guard let anchor else { return image }

        let modeFactor: Double
        switch mode {
        case .max:
            modeFactor = 0.46
        case .percentile:
            modeFactor = 0.38
        case .weightedMean:
            modeFactor = 0.30
        case .median:
            modeFactor = 0.20
        case .mean:
            modeFactor = 0.14
        case .sigmaClipMean:
            modeFactor = 0.10
        }

        let count = max(frameCount, 1)
        let frameT = min(max(Double(count - 2) / 10.0, 0), 1)
        let factor = modeFactor * (1.0 - 0.45 * frameT)
        return mixImages(base: image, accent: anchor, factor: factor, extent: extent)
    }

    private static func applyGain(_ image: CIImage, gain: Float, extent: CGRect) -> CIImage {
        let g = CGFloat(max(gain, 0.0001))
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: g, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: g, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return (matrix.outputImage ?? image).cropped(to: extent)
    }

    private static func averageLuminance(image: CIImage, extent: CGRect, context: CIContext) -> Float {
        let gray = CIFilter.colorControls()
        gray.inputImage = image
        gray.saturation = 0

        let average = CIFilter.areaAverage()
        average.inputImage = gray.outputImage ?? image
        average.extent = extent
        guard let output = average.outputImage else { return 0 }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return Float(pixel[0]) / 255.0
    }

    private static func alignImages(_ images: [CIImage], context: CIContext, extent: CGRect) -> [CIImage] {
        guard let reference = images.first else { return [] }

        let referenceStars = detectStars(in: reference, context: context, extent: extent)
        if referenceStars.count < 6 {
            return images
        }

        let referenceTop = Array(referenceStars.prefix(80))
        var aligned: [CIImage] = [reference]
        aligned.reserveCapacity(images.count)
        var backupCandidates: [(image: CIImage, score: Float)] = []
        backupCandidates.reserveCapacity(max(images.count - 1, 0))

        for image in images.dropFirst() {
            let stars = detectStars(in: image, context: context, extent: extent)
            let movingTop = Array(stars.prefix(80))
            guard movingTop.count >= 8 else { continue }

            let transform =
                estimateTransform(moving: movingTop, reference: referenceTop)
                ?? estimateTranslationTransform(moving: movingTop, reference: referenceTop)
            guard let transform else { continue }

            // 誤った変換を通すと星が線状に流れるため、品質閾値を満たすフレームのみ採用する。
            let metrics = evaluateTransform(transform: transform, moving: movingTop, reference: referenceTop)
            let inlierRatio = Float(metrics.inliers) / Float(max(movingTop.count, 1))
            let rmse = sqrt(max(metrics.meanSquaredError, 0))
            let transformed = apply(transform: transform, to: image, extent: extent)

            if inlierRatio >= 0.22, rmse <= 2.4 {
                aligned.append(transformed)
                continue
            }

            // 厳格条件に落ちても、品質スコアが十分なものは予備候補として保持する。
            if inlierRatio >= 0.15, rmse <= 3.1 {
                let score = inlierRatio / max(rmse, 0.001)
                backupCandidates.append((image: transformed, score: score))
            }
        }

        // 採用枚数が少なすぎるとノイズ低減効果が失われるため、予備候補を高品質順で補う。
        let minimumAccepted = min(max(3, images.count / 3), images.count)
        if aligned.count < minimumAccepted, !backupCandidates.isEmpty {
            let needed = minimumAccepted - aligned.count
            let sortedBackups = backupCandidates.sorted(by: { $0.score > $1.score })
            for candidate in sortedBackups.prefix(max(needed, 0)) {
                aligned.append(candidate.image)
            }
        }

        // 品質を満たすフレームがない場合は、未アライン画像を混ぜず基準フレームのみ返す。
        if aligned.count < 2 {
            return [reference]
        }

        return aligned
    }

    private static func detectStars(in image: CIImage, context: CIContext, extent: CGRect) -> [StarPoint] {
        let maxSide = max(extent.width, extent.height)
        let scale = maxSide > 1024 ? (1024 / maxSide) : 1
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent.integral

        let gray = CIFilter.colorControls()
        gray.inputImage = scaled
        gray.saturation = 0

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = gray.outputImage
        blur.radius = 1.2

        let filtered = (blur.outputImage ?? gray.outputImage ?? scaled)
            .cropped(to: scaledExtent)

        guard let cg = context.createCGImage(filtered, from: scaledExtent) else {
            return []
        }

        let width = cg.width
        let height = cg.height
        guard width > 10, height > 10 else { return [] }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let bitmap = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return []
        }

        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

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

        let stats = laplacian.reduce((sum: Float(0), sum2: Float(0), count: Float(0))) { acc, v in
            (acc.sum + v, acc.sum2 + v * v, acc.count + 1)
        }
        let mean = stats.sum / max(stats.count, 1)
        let variance = max(0, stats.sum2 / max(stats.count, 1) - mean * mean)
        let std = sqrt(variance)
        let threshold = mean + std * 2.2

        var stars: [StarPoint] = []
        stars.reserveCapacity(300)

        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                let value = laplacian[y * width + x]
                if value < threshold { continue }

                var localMax = true
                for oy in -1...1 {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        if laplacian[(y + oy) * width + (x + ox)] >= value {
                            localMax = false
                            break
                        }
                    }
                    if !localMax { break }
                }
                if !localMax { continue }

                let sx = Float(CGFloat(x) / scale)
                let sy = Float(CGFloat(y) / scale)
                stars.append(StarPoint(x: sx, y: sy, brightness: value))
            }
        }

        return Array(stars.sorted(by: { $0.brightness > $1.brightness }).prefix(260))
    }

    private static func estimateTransform(moving: [StarPoint], reference: [StarPoint]) -> Transform? {
        let movingTop = Array(moving.prefix(80))
        let referenceTop = Array(reference.prefix(80))
        guard movingTop.count >= 8, referenceTop.count >= 8 else { return nil }

        var bestTransform: Transform?
        var bestInlierCount = 0
        var bestMeanError = Float.greatestFiniteMagnitude

        // RANSAC-like random pair matching to estimate translation + rotation.
        for _ in 0..<420 {
            guard let ma = movingTop.randomElement(),
                let mb = movingTop.randomElement(),
                let ra = referenceTop.randomElement(),
                let rb = referenceTop.randomElement()
            else {
                continue
            }

            let mdx = mb.x - ma.x
            let mdy = mb.y - ma.y
            let rdx = rb.x - ra.x
            let rdy = rb.y - ra.y

            let movingDist = hypotf(mdx, mdy)
            let referenceDist = hypotf(rdx, rdy)
            if movingDist < 12 || referenceDist < 12 { continue }

            let distanceRatio = referenceDist / movingDist
            if distanceRatio < 0.985 || distanceRatio > 1.015 { continue }

            let movingAngle = atan2f(mdy, mdx)
            let referenceAngle = atan2f(rdy, rdx)
            let rotation = referenceAngle - movingAngle
            // 連写スタックでは回転差は通常かなり小さいため、許容角度を狭める。
            if abs(rotation) > Float.pi / 18 { continue }

            let cosR = cosf(rotation)
            let sinR = sinf(rotation)
            let dx = ra.x - (ma.x * cosR - ma.y * sinR)
            let dy = ra.y - (ma.x * sinR + ma.y * cosR)
            let candidate = Transform(dx: dx, dy: dy, rotation: rotation)

            let evaluation = evaluateTransform(transform: candidate, moving: movingTop, reference: referenceTop)
            let inliers = evaluation.inliers
            let meanError = evaluation.meanSquaredError
            if inliers > bestInlierCount || (inliers == bestInlierCount && meanError < bestMeanError) {
                bestInlierCount = inliers
                bestMeanError = meanError
                bestTransform = candidate
            }
        }

        let minRequiredInliers = max(10, Int(Float(movingTop.count) * 0.22))
        guard let transform = bestTransform, bestInlierCount >= minRequiredInliers else { return nil }
        return refineTransform(transform, moving: movingTop, reference: referenceTop)
    }

    private static func estimateTranslationTransform(moving: [StarPoint], reference: [StarPoint]) -> Transform? {
        let movingTop = Array(moving.prefix(60))
        let referenceTop = Array(reference.prefix(60))
        guard movingTop.count >= 8, referenceTop.count >= 8 else { return nil }

        var bestTransform: Transform?
        var bestInlierCount = 0
        var bestMeanError = Float.greatestFiniteMagnitude

        // 回転差が小さいケース向けに、平行移動のみで合わせるフォールバック。
        for m in movingTop {
            for r in referenceTop {
                let candidate = Transform(dx: r.x - m.x, dy: r.y - m.y, rotation: 0)
                let evaluation = evaluateTransform(transform: candidate, moving: movingTop, reference: referenceTop)
                let inliers = evaluation.inliers
                let meanError = evaluation.meanSquaredError
                if inliers > bestInlierCount || (inliers == bestInlierCount && meanError < bestMeanError) {
                    bestInlierCount = inliers
                    bestMeanError = meanError
                    bestTransform = candidate
                }
            }
        }

        let minRequiredInliers = max(8, Int(Float(movingTop.count) * 0.18))
        guard let transform = bestTransform, bestInlierCount >= minRequiredInliers else { return nil }
        return refineTransform(transform, moving: movingTop, reference: referenceTop)
    }

    private static func evaluateTransform(
        transform: Transform,
        moving: [StarPoint],
        reference: [StarPoint]
    ) -> (inliers: Int, meanSquaredError: Float) {
        let cosR = cosf(transform.rotation)
        let sinR = sinf(transform.rotation)
        let thresholdSquared: Float = 16

        var inliers = 0
        var errorSum: Float = 0
        for m in moving {
            let tx = m.x * cosR - m.y * sinR + transform.dx
            let ty = m.x * sinR + m.y * cosR + transform.dy

            var bestDistanceSquared = Float.greatestFiniteMagnitude
            for r in reference {
                let dx = tx - r.x
                let dy = ty - r.y
                let d2 = dx * dx + dy * dy
                if d2 < bestDistanceSquared {
                    bestDistanceSquared = d2
                }
            }

            if bestDistanceSquared <= thresholdSquared {
                inliers += 1
                errorSum += bestDistanceSquared
            }
        }

        let meanError = inliers > 0 ? (errorSum / Float(inliers)) : Float.greatestFiniteMagnitude
        return (inliers, meanError)
    }

    private static func refineTransform(_ transform: Transform, moving: [StarPoint], reference: [StarPoint])
        -> Transform
    {
        let cosR = cosf(transform.rotation)
        let sinR = sinf(transform.rotation)
        let thresholdSquared: Float = 16

        var residualX: Float = 0
        var residualY: Float = 0
        var count: Float = 0

        for m in moving {
            let tx = m.x * cosR - m.y * sinR + transform.dx
            let ty = m.x * sinR + m.y * cosR + transform.dy

            var nearest: StarPoint?
            var bestDistanceSquared = Float.greatestFiniteMagnitude
            for r in reference {
                let dx = tx - r.x
                let dy = ty - r.y
                let d2 = dx * dx + dy * dy
                if d2 < bestDistanceSquared {
                    bestDistanceSquared = d2
                    nearest = r
                }
            }

            guard let nearest, bestDistanceSquared <= thresholdSquared else { continue }
            residualX += nearest.x - tx
            residualY += nearest.y - ty
            count += 1
        }

        guard count >= 6 else { return transform }
        return Transform(
            dx: transform.dx + residualX / count,
            dy: transform.dy + residualY / count,
            rotation: transform.rotation
        )
    }

    private static func apply(transform: Transform, to image: CIImage, extent: CGRect) -> CIImage {
        let matrix = CGAffineTransform(rotationAngle: CGFloat(transform.rotation))
            .concatenating(CGAffineTransform(translationX: CGFloat(transform.dx), y: CGFloat(transform.dy)))
        return image.transformed(by: matrix).cropped(to: extent)
    }

    nonisolated static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) -> StackImage? {
        guard resolution > 0, mask.count == resolution * resolution else { return nil }

        let maxValue = mask.max() ?? 0
        if maxValue == 0 { return nil }

        var rgba = [UInt8](repeating: 0, count: resolution * resolution * 4)
        for i in 0..<(resolution * resolution) {
            let strength = mask[i]
            let alpha = UInt8(Double(strength) * 0.42)
            rgba[i * 4 + 3] = alpha

            // premultiplied alpha to avoid edge color bleed.
            rgba[i * 4] = UInt8((Int(alpha) * 255) / 255)
            rgba[i * 4 + 1] = UInt8((Int(alpha) * 90) / 255)
            rgba[i * 4 + 2] = UInt8((Int(alpha) * 40) / 255)
        }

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

    private static func normalizedCIImage(from image: StackImage) -> CIImage? {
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
        groundMask: CIImage,
        starMask: CIImage?,
        policy: BlendPolicy,
        featherRadius: Double,
        exposureCompensation: Double,
        extent: CGRect
    ) -> CIImage {
        let clampedFeather = max(0.0001, min(featherRadius, 0.08))
        let featherPixels = max(1.0, extent.width * clampedFeather)

        switch policy {
        case .hardMask:
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = skyMask
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .alphaBlend:
            let softened = softenedMask(skyMask, radius: 2.5, extent: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = softened
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .featherBlend:
            let soft = softenedMask(skyMask, radius: featherPixels, extent: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = soft
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .exposureMerge:
            let ev = CGFloat(-0.4 + min(max(exposureCompensation, 0), 1) * 1.2)
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = ground
            exposure.ev = Float(ev)
            let adjustedGround = (exposure.outputImage ?? ground).cropped(to: extent)
            let soft = softenedMask(skyMask, radius: featherPixels, extent: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = adjustedGround
            blend.maskImage = soft
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .luminanceGuidedBlend:
            let grayscale = CIFilter.colorControls()
            grayscale.inputImage = sky
            grayscale.saturation = 0

            let boosted = CIFilter.gammaAdjust()
            boosted.inputImage = grayscale.outputImage
            boosted.power = 0.72
            let luminanceMask = (boosted.outputImage ?? grayscale.outputImage ?? sky).cropped(to: extent)

            let starPriorityMask: CIImage
            if let starMask {
                let merge = CIFilter.maximumCompositing()
                merge.inputImage = luminanceMask
                merge.backgroundImage = softenedMask(starMask, radius: 2.0, extent: extent)
                starPriorityMask = (merge.outputImage ?? luminanceMask).cropped(to: extent)
            } else {
                starPriorityMask = luminanceMask
            }

            let gate = CIFilter.minimumCompositing()
            gate.inputImage = softenedMask(skyMask, radius: featherPixels, extent: extent)
            gate.backgroundImage = starPriorityMask
            let finalMask = (gate.outputImage ?? skyMask).cropped(to: extent)

            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = finalMask
            return (blend.outputImage ?? sky).cropped(to: extent)
        }
    }

    private static func softenedMask(_ mask: CIImage, radius: CGFloat, extent: CGRect) -> CIImage {
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mask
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
            let stars = detectStarsDoG(from: referenceImage, maxDimension: 1536)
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

    private static func makeGroundMask(
        extent: CGRect,
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> CIImage? {
        guard brushMaskResolution > 0,
            groundBrushMask.count == brushMaskResolution * brushMaskResolution
        else {
            return nil
        }

        let maskWidth = 1024
        let ratio = Double(extent.height / max(extent.width, 1))
        let maskHeight = max(Int(Double(maskWidth) * ratio), 64)
        var bytes = [UInt8](repeating: 0, count: maskWidth * maskHeight)

        for x in 0..<maskWidth {
            for y in 0..<maskHeight {
                let bx = min(brushMaskResolution - 1, (x * brushMaskResolution) / maskWidth)
                let by = min(brushMaskResolution - 1, (y * brushMaskResolution) / maskHeight)
                let groundValue = Int(groundBrushMask[by * brushMaskResolution + bx])

                // ground mask: white=ground, black=sky
                bytes[y * maskWidth + x] = UInt8(groundValue)
            }
        }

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
        return mask
    }
}
