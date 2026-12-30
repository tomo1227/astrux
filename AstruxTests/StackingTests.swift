import CoreImage
import Foundation
import ImageIO
import Testing
import simd

@testable import Astrux

@MainActor
private func grayImage(_ values: [Float], width: Int, height: Int) -> CIImage {
    let pixels: [Float] = values.flatMap { [$0, $0, $0, 1] }
    return CIImage(
        bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
        size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
    )
}

@MainActor
private func rgba(_ image: CIImage, at point: CGPoint, context: CIContext) -> [Float] {
    var pixel = [Float](repeating: 0, count: 4)
    context.render(
        image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
        format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
    )
    return pixel
}

@MainActor
struct StarProtectionTests {
    @Test func drizzleChecksDeviceMemoryEvenBelowThePixelLimit() throws {
        let input = CGRect(x: 0, y: 0, width: 7008, height: 4672)
        let output = input.applying(CGAffineTransform(scaleX: 2, y: 2))
        #expect(throws: StackResampler.DrizzleFailure.insufficientMemory) {
            try StackResampler.validateDrizzleOutput(output, availableMemory: 1024 * 1024 * 1024)
        }
        try StackResampler.validateDrizzleOutput(output, availableMemory: 2 * 1024 * 1024 * 1024)
        #expect(throws: StackResampler.DrizzleFailure.outputTooLarge) {
            try StackResampler.validateDrizzleOutput(
                input.applying(CGAffineTransform(scaleX: 3, y: 3)), availableMemory: nil)
        }
    }

    @Test func preStackStepsPreviewTheBaseEvenAfterStacking() throws {
        let context = StackPixelCombiner.makeContext()
        func image(width: Int) throws -> StackImage {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 2)
            let cgImage = try #require(context.createCGImage(CIImage(color: .white).cropped(to: bounds), from: bounds))
            return StackImage(cgImage: cgImage)
        }
        let base = try image(width: 4)
        let stacked = try image(width: 6)
        let corrected = try image(width: 8)
        let denoised = try image(width: 9)
        let sharpened = try image(width: 10)

        for (step, expectedWidth) in [
            (0, 4), (1, 4), (2, 4), (3, 4), (4, 6), (5, 6), (6, 8), (7, 9), (8, 10), (9, 10),
        ] {
            let preview = ContentView.previewImage(
                forStep: step, base: base, stacked: stacked, corrected: corrected, denoised: denoised,
                sharpened: sharpened)
            #expect(preview?.size.width == CGFloat(expectedWidth))
        }
        let denoisingFallback = ContentView.previewImage(
            forStep: 7, base: base, stacked: stacked, corrected: corrected, denoised: nil, sharpened: sharpened)
        #expect(denoisingFallback?.size.width == corrected.size.width)
        let sharpeningFallback = ContentView.previewImage(
            forStep: 8, base: base, stacked: stacked, corrected: corrected, denoised: denoised, sharpened: nil)
        #expect(sharpeningFallback?.size.width == denoised.size.width)
        let beforeStack = ContentView.previewImage(
            forStep: 1, base: base, stacked: nil, corrected: nil, denoised: nil, sharpened: nil)
        #expect(beforeStack?.size.width == base.size.width)
        for step in 0...3 {
            #expect(
                ContentView.previewImage(
                    forStep: step, base: nil, stacked: stacked, corrected: corrected, denoised: denoised,
                    sharpened: sharpened) == nil)
        }
    }

    @Test(arguments: [(2, 2), (3, 4), (4, 9), (5, 8), (6, 3), (8, 6), (9, 7), (10, 5)])
    func preservesSavedStepIdentifiers(_ steps: (stored: Int, editor: Int)) {
        #expect(ContentView.editorStep(forStoredStep: steps.stored) == steps.editor)
        #expect(ContentView.storedStep(forEditorStep: steps.editor) == steps.stored)
    }

    @Test func redirectsSavedPSFStepToForegroundMask() {
        #expect(ContentView.editorStep(forStoredStep: 7) == 2)
    }

    @Test func alignsProcessingStepsWithManualTopics() {
        #expect(ManualTopic.editorSteps.map(\.rawValue) == Array(0...9))
        #expect(ManualTopic(rawValue: 2) == .mask)
        #expect(ManualTopic(rawValue: 5) == .stretch)
        #expect(ManualTopic(rawValue: 6) == .correction)
        #expect(ManualTopic(rawValue: 7) == .denoising)
        #expect(ManualTopic(rawValue: 8) == .sharpening)
        #expect(ManualTopic(rawValue: 9) == .export)
    }

    @Test func combinesQualityCriteriaAndAlwaysKeepsTwoFrames() {
        let frames = [
            StackFrameQuality(fwhm: 4, hfd: 4, roundness: 0.5, snr: 7, concentration: 3, count: 3),
            StackFrameQuality(fwhm: 2, hfd: 2, roundness: 0.9, snr: 9, concentration: 5, count: 8),
            StackFrameQuality(fwhm: 3, hfd: 3, roundness: 0.8, snr: 8, concentration: 4, count: 6),
        ]
        var options = StarProtection()
        options.metrics = [.fwhm, .roundness, .rank]
        options.keepPercent = 25
        #expect(StackFrameQuality.select(frames, using: options) == [1, 2])
        // The signal-to-noise ratios 5 and 3 need weights of 25 and 9.
        #expect(abs(frames[1].weight(.psfSignal) / frames[0].weight(.psfSignal) - 25.0 / 9) < 0.001)
    }

    @Test(arguments: [(2.0, 2.0), (3, 3), (4, 3)])
    func starShapeDoesNotDependOnBrightness(width: Double, height: Double) throws {
        let side = 256
        let centers = (0..<36).map { CGPoint(x: 24.3 + Double($0 % 6) * 40.1, y: 24.6 + Double($0 / 6) * 40.2) }
        let context = StackPixelCombiner.makeContext()
        func quality(signalToNoise: Double) throws -> StackFrameQuality {
            var values = [Double](repeating: 0.02, count: side * side)
            for center in centers {
                for y in Int(center.y) - 12...Int(center.y) + 12 {
                    for x in Int(center.x) - 12...Int(center.x) + 12 {
                        let dx = (Double(x) + 0.5 - center.x) * 2.35482 / width
                        // Bitmap rows run down while Core Image coordinates run up.
                        let dy = (Double(y) + 0.5 - center.y) * 2.35482 / height
                        values[(side - 1 - y) * side + x] += 0.3 * exp(-(dx * dx + dy * dy) / 2)
                    }
                }
            }
            var random = SeededNoise(seed: 21)
            let image = grayImage(
                values.map { Float($0 + 0.3 / signalToNoise * random.next()) }, width: side, height: side)
            return try #require(StackFrameQuality.measure(image, at: centers, context: context))
        }
        let bright = try quality(signalToNoise: 200)
        let faint = try quality(signalToNoise: 12)
        let expected = Float(((width * width + height * height) / 2).squareRoot())
        #expect(abs(bright.fwhm / expected - 1) < 0.02, "\(bright)")
        #expect(abs(faint.fwhm / expected - 1) < 0.05, "\(faint)")
        #expect(abs(bright.roundness - Float(height / width)) < 0.03, "\(bright)")
        #expect(abs(faint.roundness - bright.roundness) < 0.15, "\(faint)")
        // PSF Signal must follow the signal-to-noise ratio, because its square is used as the frame weight.
        #expect(abs(bright.concentration / faint.concentration / (200.0 / 12) - 1) < 0.1)
    }

    @Test func measuresTrailedStarsWithASharpCore() throws {
        // Real trailed stars often have one bright row of pixels on top of soft wings.
        let side = 256
        let centers = (0..<36).map { CGPoint(x: 24.3 + Double($0 % 6) * 40.1, y: 24.5 + Double($0 / 6) * 40) }
        var random = SeededNoise(seed: 22)
        var values = (0..<(side * side)).map { _ in 0.02 + 0.003 * random.next() }
        for center in centers {
            for y in Int(center.y) - 12...Int(center.y) + 12 {
                for x in Int(center.x) - 12...Int(center.x) + 12 {
                    let dx = Double(x) + 0.5 - center.x
                    let dy = Double(y) + 0.5 - center.y
                    let along = exp(-dx * dx / (2 * 1.9 * 1.9))
                    values[(side - 1 - y) * side + x] +=
                        0.3 * along * (0.75 * exp(-dy * dy / (2 * 0.3 * 0.3)) + 0.25 * exp(-dy * dy / (2 * 1.5 * 1.5)))
                }
            }
        }
        let image = grayImage(values.map { Float($0) }, width: side, height: side)
        let quality = try #require(
            StackFrameQuality.measure(image, at: centers, context: StackPixelCombiner.makeContext()))
        #expect(quality.count == centers.count)
        #expect((0.2...0.8).contains(quality.roundness), "\(quality)")
        #expect((2.5...4.5).contains(quality.fwhm), "\(quality)")
    }

    @Test func selectsFramesByAlignmentP90OnlyWhenRequested() {
        let frames = [
            StackFrameQuality(
                fwhm: 2, hfd: 2, roundness: 0.8, snr: 8, concentration: 4, count: 6, alignmentP90: 2.4),
            StackFrameQuality(
                fwhm: 2, hfd: 2, roundness: 0.8, snr: 8, concentration: 4, count: 6, alignmentP90: 0.4),
            StackFrameQuality(
                fwhm: 2, hfd: 2, roundness: 0.8, snr: 8, concentration: 4, count: 6, alignmentP90: 1.1),
        ]
        let defaultOptions = StarProtection()
        #expect(StackFrameQuality.select(frames, using: defaultOptions) == [0, 1, 2])

        var options = defaultOptions
        options.metrics = [.alignment]
        options.keepPercent = 50
        #expect(StackFrameQuality.select(frames, using: options) == [1, 2])
    }

    @Test(arguments: [
        StarProtection.Sampling.bilinear, .bicubic, .lanczos3, .lanczos4, .drizzle2, .drizzle3,
    ])
    func resamplingPreservesConstantSurfaceBrightness(_ sampling: StarProtection.Sampling) throws {
        let context = StackPixelCombiner.makeContext()
        let extent = CGRect(x: 0, y: 0, width: 11, height: 13)
        let image = grayImage(Array(repeating: 0.31, count: 143), width: 11, height: 13)
        let warped = try #require(
            StackResampler.warp(
                image, alignment: nil, extent: extent, sampling: sampling))
        #expect(warped.extent.size == CGSize(width: 11 * sampling.scale, height: 13 * sampling.scale))
        let pixel = rgba(warped, at: CGPoint(x: 5 * sampling.scale, y: 6 * sampling.scale), context: context)
        #expect(pixel[3] > 0)
        #expect(abs(pixel[0] / pixel[3] - 0.31) < 0.002)
    }

    @Test(
        arguments: [
            StarProtection.Sampling.bilinear, .bicubic, .lanczos3, .lanczos4, .drizzle2, .drizzle3,
        ], [StarAlignment.Model.similarity, .projective])
    func resamplesGammaEncodedInputInLinearLight(
        _ sampling: StarProtection.Sampling, model: StarAlignment.Model
    ) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let context = StackPixelCombiner.makeContext()
        let linear = linearStar(extent: extent)
        // Imported photos are gamma-encoded CGImages, unlike the linear bitmaps used by other tests.
        let encoded = CIImage(cgImage: try encodedImage(linear, extent: extent, context: context))
        let tilt = model == .projective ? 0.0002 : 0
        let matches = (0..<25).map { index -> StarAlignment.Match in
            let moving = CGPoint(x: 30 + index % 5 * 46, y: 30 + index / 5 * 46)
            let w = 1 + tilt * (moving.x - extent.midX)
            return .init(
                reference: CGPoint(
                    x: extent.midX + (moving.x - extent.midX + 0.5) / w,
                    y: extent.midY + (moving.y - extent.midY + 0.5) / w),
                moving: moving)
        }
        let alignment = try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
        #expect(alignment.model == model)

        func warped(_ image: CIImage) throws -> [Float] {
            let output = try #require(
                StackResampler.warp(
                    image, alignment: alignment, extent: extent, sampling: sampling))
            return pixels(
                output,
                bounds: CGRect(x: 100, y: 100, width: 56, height: 56).applying(
                    CGAffineTransform(scaleX: sampling.scale, y: sampling.scale)), context: context)
        }
        let expected = try warped(linear)
        let actual = try warped(encoded)
        #expect(zip(expected, actual).allSatisfy { abs($0 - $1) < 0.0005 })
    }

    @Test(arguments: StarProtection.Sampling.allCases)
    func movingAnEncodedStarKeepsItsLight(_ sampling: StarProtection.Sampling) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let context = StackPixelCombiner.makeContext()
        let photo = CIImage(cgImage: try encodedImage(linearStar(extent: extent), extent: extent, context: context))
        let matches = (0..<25).map { index -> StarAlignment.Match in
            let moving = CGPoint(x: 30 + index % 5 * 46, y: 30 + index / 5 * 46)
            return .init(reference: CGPoint(x: moving.x + 0.5, y: moving.y + 0.5), moving: moving)
        }
        let alignment = try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
        func flux(_ image: CIImage, scale: CGFloat) -> Float {
            let window = CGRect(x: 108, y: 108, width: 40, height: 40)
            let values = pixels(
                image, bounds: window.applying(CGAffineTransform(scaleX: scale, y: scale)), context: context)
            // One drizzled photo leaves gaps, so weigh the light by the covered share.
            var light: Float = 0
            var coverage: Float = 0
            // The intermediate image rounds the background itself by up to 0.1%, so measure the level beside the star.
            let edge = Int(4 * window.width * scale) * 4
            let level =
                stride(from: 0, to: edge, by: 4).reduce(0) { $0 + values[$1] }
                / stride(from: 0, to: edge, by: 4).reduce(0) { $0 + values[$1 + 3] }
            for index in stride(from: 0, to: values.count, by: 4) {
                light += values[index] - level * values[index + 3]
                coverage += values[index + 3]
            }
            return light / coverage * Float(window.width * window.height)
        }
        let warped = try #require(
            StackResampler.warp(photo, alignment: alignment, extent: extent, sampling: sampling))
        let ratio = flux(warped, scale: sampling.scale) / flux(photo, scale: 1)
        #expect(abs(ratio - 1) < 0.004, "\(ratio)")
    }

    @Test func defaultSamplingKeepsStarsNarrow() throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let context = StackPixelCombiner.makeContext()
        let star = linearStar(extent: extent)
        let matches = (0..<25).map { index -> StarAlignment.Match in
            let moving = CGPoint(x: 30 + index % 5 * 46, y: 30 + index / 5 * 46)
            return .init(reference: CGPoint(x: moving.x + 0.5, y: moving.y + 0.5), moving: moving)
        }
        // Half a pixel in both directions is the worst case for interpolation.
        let alignment = try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
        func width(_ image: CIImage, center: Float) -> Float {
            let values = pixels(image, bounds: CGRect(x: 118, y: 118, width: 21, height: 21), context: context)
            var flux: Float = 0
            var spread: Float = 0
            for index in 0..<(21 * 21) {
                let light = values[index * 4] - 0.02
                let x = Float(index % 21) + 0.5 - center
                let y = Float(index / 21) + 0.5 - (21 - center)
                flux += light
                spread += light * (x * x + y * y)
            }
            return (spread / flux).squareRoot()
        }
        func growth(_ sampling: StarProtection.Sampling) throws -> Float {
            let warped = try #require(
                StackResampler.warp(star, alignment: alignment, extent: extent, sampling: sampling))
            return width(warped, center: 10.5) / width(star, center: 10)
        }
        #expect(try growth(StarProtection().sampling) < 1.05)
        #expect(try growth(.bilinear) > 1.05)
    }

    @Test(arguments: [StarProtection.Sampling.bicubic, .lanczos3, .lanczos4], [0.25, 0.5])
    func resamplingLeavesNoDarkRingAroundStars(_ sampling: StarProtection.Sampling, shift: Double) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let context = StackPixelCombiner.makeContext()
        let side = 256
        func field(noise: Float) -> CIImage {
            var random = SeededNoise(seed: 25)
            return grayImage(
                (0..<(side * side)).map { index in
                    let x = Float(index % side) - 127.5
                    let y = Float(index / side) - 127.5
                    // A narrow star, which rings the most.
                    let star = noise == 0 ? 0.4 * exp(-(x * x + y * y) / (2 * 0.82 * 0.82)) : 0
                    return 0.02 + star + noise * Float(random.next())
                }, width: side, height: side)
        }
        let matches = (0..<25).map { index -> StarAlignment.Match in
            let moving = CGPoint(x: 30 + index % 5 * 46, y: 30 + index / 5 * 46)
            return .init(reference: CGPoint(x: moving.x + shift, y: moving.y + shift), moving: moving)
        }
        let alignment = try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
        func warped(_ image: CIImage, bounds: CGRect) throws -> [Float] {
            let output = try #require(
                StackResampler.warp(image, alignment: alignment, extent: extent, sampling: sampling))
            let values = pixels(output, bounds: bounds, context: context)
            return stride(from: 0, to: values.count, by: 4).map { values[$0] }
        }
        let star = try warped(field(noise: 0), bounds: CGRect(x: 116, y: 116, width: 24, height: 24))
        #expect(try #require(star.min()) > 0.02 - 0.0005 * 0.4)
        let flux = star.reduce(0) { $0 + $1 - 0.02 } / (0.4 * 2 * .pi * 0.82 * 0.82)
        #expect(abs(flux - 1) < 0.02, "\(flux)")

        // Dips in plain noise must stay, or the background would brighten.
        let bounds = CGRect(x: 8, y: 8, width: 240, height: 240)
        let noise = try warped(field(noise: 0.002), bounds: bounds)
        let original = pixels(field(noise: 0.002), bounds: bounds, context: context)
        let before = stride(from: 0, to: original.count, by: 4).reduce(0.0) { $0 + Double(original[$1]) }
        let bias = (noise.reduce(0.0) { $0 + Double($1) } - before) / Double(noise.count)
        #expect(abs(bias) < 0.01 * 0.002, "\(bias)")
    }

    @Test func olderProjectsFollowTheCurrentDefaultSampling() throws {
        func decode(_ name: String) throws -> StarProtection.Sampling {
            try JSONDecoder().decode([StarProtection.Sampling].self, from: Data("[\"\(name)\"]".utf8))[0]
        }
        #expect(try decode("標準") == StarProtection().sampling)
        #expect(throws: DecodingError.self) { try decode("Unknown") }
        for sampling in StarProtection.Sampling.allCases {
            let data = try JSONEncoder().encode([sampling])
            #expect(try JSONDecoder().decode([StarProtection.Sampling].self, from: data) == [sampling])
        }
    }

    private func linearStar(extent: CGRect) -> CIImage {
        let width = Int(extent.width)
        return grayImage(
            (0..<(width * Int(extent.height))).map { index in
                let x = Float(index % width) + 0.5 - Float(extent.midX)
                let y = Float(index / width) + 0.5 - Float(extent.midY)
                return 0.02 + 0.4 * exp(-(x * x + y * y) / (2 * 1.06 * 1.06))
            }, width: width, height: Int(extent.height))
    }

    private func encodedImage(_ image: CIImage, extent: CGRect, context: CIContext) throws -> CGImage {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(context.createCGImage(image, from: extent, format: .RGBA16, colorSpace: sRGB))
    }

    private func pixels(_ image: CIImage, bounds: CGRect, context: CIContext) -> [Float] {
        var values = [Float](repeating: 0, count: Int(bounds.width * bounds.height) * 4)
        context.render(
            image, toBitmap: &values, rowBytes: Int(bounds.width) * 16, bounds: bounds, format: .RGBAf,
            colorSpace: StackPixelCombiner.colorSpace)
        return values
    }

    @Test(arguments: zip([StackMode.mean, .drizzleIntegration], [Float(0.36), 0.42857]))
    func drizzleUsesFractionalCoverage(mode: StackMode, expected: Float) throws {
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let solid = grayImage([0.3], width: 1, height: 1)
        let partial = CIImage(
            bitmapData: [Float(0.15), 0.15, 0.15, 0.25].withUnsafeBytes { Data($0) },
            bytesPerRow: 16, size: bounds.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let combined = try #require(
            StackPixelCombiner.combine(
                [solid, partial], weights: [1, 3], mode: mode, percentile: 0.5, sigma: 2.5,
                extent: bounds, context: context, fractionalCoverage: true))
        #expect(abs(rgba(combined, at: .zero, context: context)[0] - expected) < 0.002)
    }
}

@MainActor
struct StackPixelCombinerTests {
    @Test(arguments: [
        (StackMode.mean, Float(0.5), Float(0.2)),
        (.weightedMean, 0.5, 0.24),
        (.sum, 0.5, 0.45),
        (.min, 0.5, 0.15),
        (.max, 0.5, 0.3),
        (.median, 0.5, 0.225),
    ])
    func preservesFractionalSkyCoverage(mode: StackMode, alpha: Float, red: Float) throws {
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let half = CIImage(
            bitmapData: [Float(0.15), 0.15, 0.15, 0.5].withUnsafeBytes { Data($0) },
            bytesPerRow: 16, size: bounds.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let partial = CIImage(
            bitmapData: [Float(0.15), 0.15, 0.15, 0.25].withUnsafeBytes { Data($0) },
            bytesPerRow: 16, size: bounds.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let result = try #require(
            StackPixelCombiner.combine(
                [half, partial], weights: [1, 3], mode: mode, percentile: 0.5, sigma: 2,
                extent: bounds, context: context, fractionalCoverage: true, preserveCoverage: true))
        let pixel = rgba(result, at: .zero, context: context)
        #expect(abs(pixel[0] - red) < 0.002)
        #expect(abs(pixel[3] - alpha) < 0.002)
    }

    @Test func fullSkySamplePreventsForegroundFallback() throws {
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let solid = grayImage([0.3], width: 1, height: 1)
        let partial = CIImage(
            bitmapData: [Float(0.15), 0.15, 0.15, 0.25].withUnsafeBytes { Data($0) },
            bytesPerRow: 16, size: bounds.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let result = try #require(
            StackPixelCombiner.combine(
                [solid, partial], weights: [1, 1], mode: .mean, percentile: 0.5, sigma: 2,
                extent: bounds, context: context, fractionalCoverage: true, preserveCoverage: true))
        let pixel = rgba(result, at: .zero, context: context)
        #expect(abs(pixel[0] - 0.36) < 0.002)
        #expect(pixel[3] == 1)
    }

    @Test(arguments: [
        StackMode.mean, .weightedMean, .sum, .min, .max, .median, .percentile, .sigmaClipMean,
        .kappaSigmaClipping, .minHorizonNoise, .maxHorizonAccuracy, .percentileClipMean,
        .madClipMean, .medianSigmaClipMean, .winsorizedSigmaClipMean, .linearFitClipMean, .generalizedESDMean,
    ])
    func stripBudgetDoesNotChangePixels(mode: StackMode) throws {
        let width = 7
        let height = 5
        let frames = (0..<21).map { frame in
            grayImage(
                (0..<(width * height)).map { pixel in
                    Float((frame * 13 + pixel * 7) % 97) / 100
                }, width: width, height: height)
        }
        let weights = frames.indices.map { Float($0 + 1) / Float(frames.count) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let context = StackPixelCombiner.makeContext()
        let oneRow: Int
        if StackMemoryPlanner.usesStreaming(mode) {
            oneRow = width * 2 * 4 * MemoryLayout<Float>.stride
        } else {
            let rowBytes = width * (frames.count + 1) * 4 * MemoryLayout<Float>.stride
            let scratchBytes = frames.count * (MemoryLayout<SIMD3<Float>>.stride + 2 * MemoryLayout<Float>.stride)
            oneRow = rowBytes + scratchBytes
        }
        let smallPlan = try #require(
            StackMemoryPlanner.plan(
                width: width, height: height, frameCount: frames.count, mode: mode,
                budget: oneRow, workerLimit: 3))
        let largePlan = try #require(
            StackMemoryPlanner.plan(
                width: width, height: height, frameCount: frames.count, mode: mode,
                budget: oneRow * 4, workerLimit: 2))
        #expect(smallPlan.bytesPerRowPerWorker == oneRow)
        #expect(largePlan.bytesPerRowPerWorker == oneRow)
        #expect(smallPlan.tileHeight * smallPlan.workerCount * oneRow <= oneRow)
        #expect(largePlan.tileHeight * largePlan.workerCount * oneRow <= oneRow * 4)
        #expect(smallPlan.workerCount == 1)
        #expect(smallPlan.tileHeight == 1)
        #expect(largePlan.workerCount == 2)
        #expect(largePlan.tileHeight == 2)
        func combine(_ budget: Int) throws -> CIImage {
            try #require(
                StackPixelCombiner.combine(
                    frames, weights: weights, mode: mode, percentile: 0.75, sigma: 2,
                    extent: bounds, context: context, memoryBudget: budget,
                    workerLimit: budget == oneRow ? 1 : 2))
        }
        let small = try combine(oneRow)
        let large = try combine(oneRow * 4)
        for y in 0..<height {
            for x in 0..<width {
                let point = CGPoint(x: x, y: y)
                let first = rgba(small, at: point, context: context)
                let second = rgba(large, at: point, context: context)
                #expect(zip(first, second).allSatisfy { abs($0 - $1) < 0.00001 })
            }
        }
        #expect(
            StackPixelCombiner.combine(
                frames, weights: weights, mode: mode, percentile: 0.75, sigma: 2,
                extent: bounds, context: context, memoryBudget: oneRow - 1) == nil)
    }

    @Test func streamingWorkingSetDoesNotGrowWithFrameCount() {
        let budget = 32 * 1024
        let smallStack = StackMemoryPlanner.plan(
            width: 128, height: 100, frameCount: 2, mode: .mean, budget: budget, workerLimit: 1)
        let largeStack = StackMemoryPlanner.plan(
            width: 128, height: 100, frameCount: 1000, mode: .mean, budget: budget, workerLimit: 1)
        #expect(smallStack?.tileHeight == largeStack?.tileHeight)
        let coveredStack = StackMemoryPlanner.plan(
            width: 128, height: 100, frameCount: 2, mode: .mean,
            preserveCoverage: true, budget: budget, workerLimit: 1)
        #expect(coveredStack?.bytesPerRowPerWorker == 128 * 9 * MemoryLayout<Float>.stride)
        #expect(
            StackMemoryPlanner.plan(
                width: 128, height: 100, frameCount: 1000, mode: .median, budget: budget) == nil)
        #expect(
            StackMemoryPlanner.plan(
                width: .max, height: 1, frameCount: 2, mode: .mean, budget: .max) == nil)
    }

    @Test func samplePlanAccountsForScratchPerWorkerInsteadOfPerPixel() throws {
        let width = 7008
        let frameCount = 5
        let budget = 64 * 1024 * 1024
        let plan = try #require(
            StackMemoryPlanner.plan(
                width: width, height: 4672, frameCount: frameCount, mode: .median,
                budget: budget, workerLimit: 2))
        let rowBytes = width * (frameCount + 1) * 4 * MemoryLayout<Float>.stride
        let scratchBytes = frameCount * (MemoryLayout<SIMD3<Float>>.stride + 2 * MemoryLayout<Float>.stride)
        #expect(plan.bytesPerRowPerWorker == rowBytes + scratchBytes)
        #expect(plan.tileHeight > 22)
        #expect(plan.workerCount * (plan.tileHeight * rowBytes + scratchBytes) <= budget)
    }

    #if os(macOS)
    @Test func macStreamingBudgetIsBoundedButRespectsSmallerSettings() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let settings = MacStackMemorySettings.Settings(mode: .percent, percent: 50, gigabytes: 1)
        let boundedModes: [StackMode] = [.mean, .weightedMean, .sum, .min, .max]
        for mode in boundedModes {
            #expect(
                StackMemoryPlanner.macBudget(for: mode, frameCount: 29, settings: settings, availableBytes: 8 * gib)
                    == 128 * 1024 * 1024)
        }
        let small = MacStackMemorySettings.Settings(mode: .fixed, percent: 50, gigabytes: 0.1)
        let requested = MacStackMemorySettings.budget(settings: small, availableBytes: 8 * gib)
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 29, settings: small, availableBytes: 8 * gib)
                == requested)
        #expect(
            StackMemoryPlanner.macBudget(for: .median, frameCount: 29, settings: settings, availableBytes: 8 * gib)
                == Int(4 * gib))
        #expect(
            StackMemoryPlanner.macBudget(
                for: .drizzleIntegration, frameCount: 29, settings: settings, availableBytes: 8 * gib)
                == Int(4 * gib))
    }

    @Test func macMeanBudgetUsesSettingsFromThirtyFrames() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let automatic = MacStackMemorySettings.Settings(mode: .percent, percent: 50, gigabytes: 1)
        let fixed = MacStackMemorySettings.Settings(mode: .fixed, percent: 50, gigabytes: 1)
        let small = MacStackMemorySettings.Settings(mode: .fixed, percent: 50, gigabytes: 0.1)
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 29, settings: automatic, availableBytes: 8 * gib)
                == 128 * 1024 * 1024)
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 30, settings: automatic, availableBytes: 8 * gib)
                == Int(4 * gib))
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 31, settings: automatic, availableBytes: 4 * gib)
                == Int(2 * gib))
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 30, settings: fixed, availableBytes: 8 * gib)
                == Int(gib))
        #expect(
            StackMemoryPlanner.macBudget(for: .mean, frameCount: 30, settings: small, availableBytes: 8 * gib)
                == MacStackMemorySettings.budget(settings: small, availableBytes: 8 * gib))
        for mode: StackMode in [.weightedMean, .sum, .min, .max] {
            #expect(
                StackMemoryPlanner.macBudget(for: mode, frameCount: 30, settings: automatic, availableBytes: 8 * gib)
                    == 128 * 1024 * 1024)
        }
    }

    @Test func macStripHeightTracksFrameCountAndMemoryBudget() throws {
        let width = 7008
        let height = 4672
        let rowBytes = width * 6 * 16 + 5 * 24
        let small = try #require(
            StackMemoryPlanner.workingStripHeight(
                width: width, height: height, frameCount: 5, mode: .median, budget: rowBytes * 50))
        let large = try #require(
            StackMemoryPlanner.workingStripHeight(
                width: width, height: height, frameCount: 5, mode: .median, budget: rowBytes * 300))
        let moreFrames = try #require(
            StackMemoryPlanner.workingStripHeight(
                width: width, height: height, frameCount: 10, mode: .median, budget: rowBytes * 300))
        #expect(small == 50)
        #expect(large == 300)
        #expect(moreFrames < large)
        #expect(
            StackMemoryPlanner.workingStripHeight(
                width: width, height: height, frameCount: 5, mode: .median, budget: rowBytes - 1) == nil)
    }

    @Test func macLargeBudgetKeepsIndependentTilesForWorkers() throws {
        let plan = try #require(
            StackMemoryPlanner.plan(
                width: 100, height: 100, frameCount: 5, mode: .median, budget: 1024 * 1024 * 1024,
                workerLimit: 2))
        #expect(plan.workerCount == 2)
        #expect(plan.tileCount >= plan.workerCount)
        #expect(plan.tileHeight * plan.workerCount * plan.bytesPerRowPerWorker <= 1024 * 1024 * 1024)
    }

    @Test func macDynamicStripHeightPreservesRenderedPixels() throws {
        let width = 9
        let height = 60
        let frames = (0..<5).map { frame in
            grayImage(
                (0..<(width * height)).map { Float(($0 * 7 + frame * 11) % 97) / 100 },
                width: width, height: height)
        }
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let progress: (Double) -> Void = { _ in }
        func render(stripHeight: Int) throws -> (image: CGImage, linearPixels: Data) {
            try #require(
                StackPixelCombiner.renderImage(
                    extent: bounds, context: context, stripHeightLimit: stripHeight, progress: progress
                ) { strip in
                    StackPixelCombiner.combine(
                        frames, weights: Array(repeating: 1, count: frames.count), mode: .median,
                        percentile: 0.5, sigma: 2.5, extent: strip, context: context)
                })
        }
        let small = try render(stripHeight: 7)
        let large = try render(stripHeight: 32)
        #expect(small.linearPixels == large.linearPixels)
        let smallImage = CIImage(cgImage: small.image)
        let largeImage = CIImage(cgImage: large.image)
        for y in [0, 6, 7, 31, 32, 59] {
            let point = CGPoint(x: 4, y: y)
            #expect(rgba(smallImage, at: point, context: context) == rgba(largeImage, at: point, context: context))
        }
    }

    @Test func macMemoryBudgetUsesPreferencesAndReservesSpace() throws {
        let suiteName = "AstruxTests.stackMemory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let gib: UInt64 = 1024 * 1024 * 1024
        let initial = MacStackMemorySettings.load(defaults: defaults)
        #expect(initial.mode == .percent)
        #expect(MacStackMemorySettings.budget(settings: initial, availableBytes: 8 * gib) == Int(4 * gib))

        defaults.set(100, forKey: MacStackMemorySettings.percentKey)
        let full = MacStackMemorySettings.load(defaults: defaults)
        #expect(MacStackMemorySettings.budget(settings: full, availableBytes: 8 * gib) == Int(7 * gib))
        #expect(MacStackMemorySettings.budget(settings: full, availableBytes: 20 * gib) == Int(18 * gib))
        #expect(MacStackMemorySettings.budget(settings: full, availableBytes: gib / 2) == 0)

        defaults.set(MacStackMemorySettings.Mode.fixed.rawValue, forKey: MacStackMemorySettings.modeKey)
        defaults.set(2.5, forKey: MacStackMemorySettings.gigabytesKey)
        let fixed = MacStackMemorySettings.load(defaults: defaults)
        #expect(fixed.mode == .fixed)
        #expect(MacStackMemorySettings.budget(settings: fixed, availableBytes: 8 * gib) == Int(5 * gib / 2))
        #expect(MacStackMemorySettings.budget(settings: fixed, availableBytes: 2 * gib) == Int(gib))

        defaults.set(0, forKey: MacStackMemorySettings.percentKey)
        #expect(MacStackMemorySettings.load(defaults: defaults).mode == .percent)
    }

    @Test func macMemoryInputRejectsInvalidTextAndOutOfRangeValues() {
        #expect(MacStackMemorySettings.parseValue("50", mode: .percent) == 50)
        #expect(MacStackMemorySettings.parseValue("50x", mode: .percent) == nil)
        #expect(MacStackMemorySettings.parseValue("101", mode: .percent) == nil)
        #expect(MacStackMemorySettings.parseValue("2", mode: .fixed) == 2)
        #expect(MacStackMemorySettings.parseValue("2x", mode: .fixed) == nil)
        #expect(MacStackMemorySettings.parseValue("0", mode: .fixed) == nil)
        #expect(MacStackMemorySettings.parseValue("1025", mode: .fixed) == nil)
    }

    @Test func macMemoryAvailabilityDoesNotExceedPhysicalMemory() throws {
        let available = try #require(ImageProcessingMemory.macAvailableBytes)
        #expect(available > 0)
        #expect(available <= ProcessInfo.processInfo.physicalMemory)
    }
    #endif

    @Test func cancelledCombineReturnsWithoutAnImage() async {
        let frame = grayImage([0.3], width: 1, height: 1)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return StackPixelCombiner.combine(
                [frame], weights: [1], mode: .mean, percentile: 0.5, sigma: 2,
                extent: frame.extent, context: StackPixelCombiner.makeContext()) == nil
        }
        #expect(await task.value)
    }

    @Test func cancellationAtStartStopsStacking() async {
        let task = Task {
            try ImageStackProcessor.buildStackedImage(
                from: [], skyMode: .mean, groundMode: .median, blendPolicy: .alphaBlend,
                percentile: 0.5, sigmaClipSigma: 2, weightedStarBoost: 1,
                featherRadius: 0.01, exposureCompensation: 0, preserveForeground: false,
                detectedStars: [], groundBrushMask: [], brushMaskResolution: 0
            ) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test func cancellationStopsScheduledWorkersAndWaitsForThem() async throws {
        let plan = try #require(
            StackMemoryPlanner.plan(
                width: 1, height: 100, frameCount: 2, mode: .mean, budget: 1024, workerLimit: 2))
        let task = Task.detached {
            let cancellation = withUnsafeCurrentTask {
                StackProcessingScheduler.CancellationState(task: $0)
            }
            return StackProcessingScheduler.run(plan: plan, cancellation: cancellation) { _, _ in
                while !cancellation.isCancelled {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                return false
            }
        }
        try? await Task.sleep(for: .milliseconds(10))
        task.cancel()
        #expect(await task.value == false)
    }

    nonisolated private static let sirilCases: [(StackMode, [Float], Float)] = [
        (.sum, [0.12, 0.18, 0.24], 0.54),
        (.min, [0.2, 0, 0.1], 0),
        (.percentileClipMean, [0.02, 0.27, 0.28, 0.30, 0.31, 0.32, 0.36, 0.90], 0.30667),
        (.percentileClipMean, [-0.38, -0.32, -0.29, -0.27], -0.29333),
        (.madClipMean, [0.2, 0.21, 0.22, 0.23, 0.24, 0.7, 0.8], 0.22),
        (.medianSigmaClipMean, [0.18, 0.19, 0.20, 0.21, 0.22, 0.23, 0.24, 0.25, 0.9], 0.21556),
        (.winsorizedSigmaClipMean, [0.20, 0.22, 0.24, 0.26, 0.28, 0.30, 0.54, 0.58], 0.25),
        (.linearFitClipMean, (0...8).map { Float(8 + $0) / 64 } + [0.9], 0.1875),
        (.generalizedESDMean, Array(repeating: 0.2, count: 10) + [0.8, 0.8], 0.2),
        (.generalizedESDMean, [0.16, 0.17, 0.18, 0.19, 0.20, 0.21, 0.22, 0.23, 0.24, 0.28], 0.208),
    ]

    @Test(arguments: sirilCases)
    func integratesUsingTheSelectedSirilInspiredPolicy(mode: StackMode, values: [Float], expected: Float) throws {
        let frames = values.reversed().map { grayImage([$0], width: 1, height: 1) }
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 2, height: 1)
        let combined = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: mode,
                percentile: 0.75, sigma: 2.5, rejection: StackRejectionParameters(linearFitFactor: 2.5),
                extent: bounds, context: context))
        let pixel = rgba(combined, at: .zero, context: context)
        #expect(abs(pixel[0] - expected) < 0.001)
        #expect(pixel[3] == 1)
        #expect(rgba(combined, at: CGPoint(x: 1, y: 0), context: context)[3] == 0)
    }

    #if os(macOS)
    @Test(arguments: [(40, 8, 2), (127, 8, 2), (256, 8, 4), (1200, 8, 8), (1200, 4, 4), (1200, 1, 1), (40, 1, 1)])
    func usesMoreWorkersOnlyWhenEachGetsATallTile(rows: Int, cores: Int, expected: Int) {
        #expect(StackMemoryPlanner.sampleWorkerLimit(rows: rows, performanceCores: cores) == expected)
    }

    @Test func plansUseThePerformanceCoresWithinTheBudget() throws {
        let cores = StackMemoryPlanner.performanceCoreCount
        #expect((1...ProcessInfo.processInfo.activeProcessorCount).contains(cores))
        func plan(_ mode: StackMode, budget: Int) throws -> StackMemoryPlanner.Plan {
            try #require(
                StackMemoryPlanner.plan(width: 7008, height: 4672, frameCount: 20, mode: mode, budget: budget))
        }
        let large = try plan(.sigmaClipMean, budget: 8 * 1024 * 1024 * 1024)
        #expect(large.workerCount == cores)
        let small = try plan(.sigmaClipMean, budget: 64 * 1024 * 1024)
        #expect(small.workerCount == min(2, cores))
        #expect(small.workerCount * small.tileHeight * small.bytesPerRowPerWorker <= 64 * 1024 * 1024)
        #expect(try plan(.mean, budget: 1024 * 1024 * 1024).workerCount == 1)
    }
    #endif

    @Test(arguments: [
        StackMode.median, .sigmaClipMean, .winsorizedSigmaClipMean, .linearFitClipMean, .generalizedESDMean,
        .minHorizonNoise,
    ])
    func workerCountDoesNotChangeASingleBit(mode: StackMode) throws {
        let side = 96
        var random = SeededNoise(seed: 17)
        let frames = (0..<9).map { _ in
            grayImage((0..<(side * side)).map { _ in 0.1 + 0.01 * Float(random.next()) }, width: side, height: side)
        }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let context = StackPixelCombiner.makeContext()
        func pixels(workers: Int) throws -> [Float] {
            let image = try #require(
                StackPixelCombiner.combine(
                    frames, weights: Array(repeating: 1, count: frames.count), mode: mode, percentile: 0.5, sigma: 2.5,
                    extent: bounds, context: context, workerLimit: workers))
            var values = [Float](repeating: 0, count: side * side * 4)
            context.render(
                image, toBitmap: &values, rowBytes: side * 16, bounds: bounds, format: .RGBAf,
                colorSpace: StackPixelCombiner.colorSpace)
            return values
        }
        let single = try pixels(workers: 1)
        for workers in [2, 3, 8] { #expect(try pixels(workers: workers) == single) }
    }

    @Test(arguments: [(Float(0.1), Float(0.003)), (0.8, 0.01)])
    func deepStacksAreNotLimitedByRounding(level: Float, deviation: Float) throws {
        let side = 64
        let count = 100
        var random = SeededNoise(seed: 22)
        var sums = [Double](repeating: 0, count: side * side)
        let frames = (0..<count).map { _ -> CIImage in
            let values = (0..<(side * side)).map { index -> Float in
                let value = level + deviation * Float(random.next())
                sums[index] += Double(value)
                return value
            }
            return grayImage(values, width: side, height: side)
        }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let context = StackPixelCombiner.makeContext()
        let ignoreProgress: (Double) -> Void = { _ in }
        let rendered = try #require(
            StackPixelCombiner.renderImage(extent: bounds, context: context, progress: ignoreProgress) { strip in
                StackPixelCombiner.combine(
                    frames, weights: Array(repeating: 1, count: count), mode: .mean, percentile: 0.5, sigma: 2.5,
                    extent: strip, context: context)
            })
        let image = try #require(LinearStackImage(width: side, height: side, pixels: rendered.linearPixels))
        #expect(image.precision == .full)
        let squares = image.pixels.withUnsafeBytes { bytes in
            sums.indices.map { index -> Double in
                let value = Double(bytes.loadUnaligned(fromByteOffset: index * 16 + 4, as: Float.self))
                return pow(value - sums[index] / Double(count), 2)
            }
        }
        let error = (squares.reduce(0, +) / Double(squares.count)).squareRoot()
        #expect(error < 0.01 * Double(deviation) / Double(count).squareRoot(), "\(error)")
    }

    @Test func generalizedESDMatchesPublishedCriticalValues() {
        let critical = StackRejection.esdCriticalValues(upTo: 54)
        // Rosner's worked example in the NIST Engineering Statistics Handbook.
        #expect(abs(critical[54] - 3.1588) < 0.0001)
        #expect(abs(critical[53] - 3.1514) < 0.0001)
    }

    @Test func winsorizedSigmaClippingHandlesConstantSamples() {
        let values = Array(repeating: Float(0.25), count: 8)
        #expect(StackRejection.winsorizedMean(values[...], k: 2.5) == 0.25)
    }

    @Test func rendersStripsInOrderWithoutGapsAtFullWidth() throws {
        let context = StackPixelCombiner.makeContext()
        let extent = CGRect(x: 8, y: 10, width: 2048, height: 520)
        let memoryBudget = 2048 * 4 * 200
        let stripRows = try #require(
            StackMemoryPlanner.outputStripHeight(width: 2048, height: 520, budget: memoryBudget))
        let split = extent.maxY - CGFloat(stripRows)
        let lower = CGRect(x: extent.minX, y: extent.minY, width: extent.width, height: split - extent.minY)
        let upper = CGRect(x: extent.minX, y: split, width: extent.width, height: extent.maxY - split)
        let image = CIImage(color: .white).cropped(to: upper)
            .composited(over: CIImage(color: .black).cropped(to: lower))
        var updates: [Double] = []
        let update: (Double) -> Void = { updates.append($0) }
        let output = try #require(
            StackPixelCombiner.renderImage(
                extent: extent, context: context, memoryBudget: memoryBudget, progress: update
            ) { bounds in
                StackPixelCombiner.combine(
                    [image, image], weights: [1, 1], mode: .mean, percentile: 0.5,
                    sigma: 2.5, extent: bounds, context: context
                )
            }
        )
        let rendered = CIImage(cgImage: output.image)
        #expect(output.image.width == 2048)
        #expect(output.image.height == 520)
        #expect(rgba(rendered, at: CGPoint(x: 0, y: split - extent.minY), context: context) == [1, 1, 1, 1])
        #expect(rgba(rendered, at: CGPoint(x: 0, y: split - extent.minY - 1), context: context) == [0, 0, 0, 1])
        #if os(macOS)
        #expect(updates.count == 3)
        #else
        #expect(updates.count >= 100)
        #endif
        #expect(updates == updates.sorted())
        #if !os(macOS)
        #expect(zip(updates, updates.dropFirst()).allSatisfy { $1 - $0 <= 0.01 })
        #endif
        #expect(updates.last == 1)
    }

    @Test(
        arguments: zip(
            [StackMode.mean, .median, .max, .percentile, .sigmaClipMean, .kappaSigmaClipping, .weightedMean],
            [0.310, 0.200, 0.900, 0.250, 0.21167, 0.310, 0.24444] as [Float]
        ))
    func combinesEachPixelByTheSelectedMode(mode: StackMode, expected: Float) throws {
        let values: [Float] = [0.18, 0.19, 0.20, 0.20, 0.20, 0.30, 0.90]
        let frames = values.map { grayImage([$0, 0.55], width: 2, height: 1) }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: [1, 1, 1, 1, 1, 1, 0.3], mode: mode, percentile: 0.75, sigma: 2.5,
                extent: CGRect(x: 0, y: 0, width: 2, height: 1), context: context
            ))

        #expect(abs(rgba(result, at: .zero, context: context)[0] - expected) < 0.001)
        #expect(abs(rgba(result, at: CGPoint(x: 1, y: 0), context: context)[0] - 0.55) < 0.001)
    }

    @Test func selectsOrderStatisticsAndClipsForLargeStacks() throws {
        let values = (0..<21).map { Float(($0 * 13) % 21) / 100 }
        let frames = values.map { grayImage([$0], width: 1, height: 1) }
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)

        for (mode, percentile, expected) in [
            (StackMode.median, Float(0.75), Float(0.10)),
            (.percentile, 0.75, 0.15),
            (.percentileClipMean, 0.75, 0.10),
        ] {
            let result = try #require(
                StackPixelCombiner.combine(
                    frames, weights: Array(repeating: 1, count: frames.count), mode: mode,
                    percentile: Double(percentile), sigma: 2.5,
                    // Keeps the clip limits between two samples.
                    rejection: StackRejectionParameters(percentileClipWidth: 0.25), extent: bounds,
                    context: context))
            #expect(abs(rgba(result, at: .zero, context: context)[0] - expected) < 0.001)
        }

        let evenValues = (0..<24).map { Float(($0 * 5) % 24) / 100 }
        let evenFrames = evenValues.map { grayImage([$0], width: 1, height: 1) }
        for (mode, percentile, expected) in [
            (StackMode.median, Float(0.75), Float(0.115)),
            (.percentile, 0.75, 0.1725),
            (.percentileClipMean, 0.75, 0.115),
        ] {
            let result = try #require(
                StackPixelCombiner.combine(
                    evenFrames, weights: Array(repeating: 1, count: evenFrames.count), mode: mode,
                    percentile: Double(percentile), sigma: 2.5, extent: bounds, context: context))
            #expect(abs(rgba(result, at: .zero, context: context)[0] - expected) < 0.001)
        }

        let duplicateValues =
            Array(repeating: Float(0.08), count: 10)
            + Array(repeating: Float(0.02), count: 10) + [0.9]
        let duplicateFrames = duplicateValues.map { grayImage([$0], width: 1, height: 1) }
        let duplicateMedian = try #require(
            StackPixelCombiner.combine(
                duplicateFrames, weights: Array(repeating: 1, count: duplicateFrames.count),
                mode: .median, percentile: 0.5, sigma: 2.5, extent: bounds, context: context))
        #expect(abs(rgba(duplicateMedian, at: .zero, context: context)[0] - 0.08) < 0.001)
        let duplicateClipMean = try #require(
            StackPixelCombiner.combine(
                duplicateFrames, weights: Array(repeating: 1, count: duplicateFrames.count),
                mode: .percentileClipMean, percentile: 0.5, sigma: 2.5, extent: bounds,
                context: context))
        #expect(abs(rgba(duplicateClipMean, at: .zero, context: context)[0] - 0.08) < 0.001)

        let zeroCenterValues =
            Array(repeating: Float(-0.1), count: 10)
            + Array(repeating: Float(0.1), count: 10)
        let zeroCenterFrames = zeroCenterValues.map { grayImage([$0], width: 1, height: 1) }
        let zeroCenterClipMean = try #require(
            StackPixelCombiner.combine(
                zeroCenterFrames, weights: Array(repeating: 1, count: zeroCenterFrames.count),
                mode: .percentileClipMean, percentile: 0.5, sigma: 2.5, extent: bounds,
                context: context))
        #expect(abs(rgba(zeroCenterClipMean, at: .zero, context: context)[0]) < 0.001)
    }

    @Test(arguments: [(StackMode.mean, Float(0.3), Float(0.25)), (.weightedMean, 0.15, 0.275)])
    func excludesWarpPaddingButKeepsRealBlackPixels(mode: StackMode, upper: Float, lower: Float) throws {
        let reference = grayImage([0.8, 0.6, 0.4, 0.2], width: 2, height: 2)
        let moving = grayImage([0, 0.3], width: 1, height: 2)
            .transformed(by: CGAffineTransform(translationX: 1, y: 0))
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                [reference, moving], weights: [1, 3], mode: mode, percentile: 0.5, sigma: 2.5,
                extent: CGRect(x: 0, y: 0, width: 3, height: 2), context: context
            ))

        #expect(abs(rgba(result, at: CGPoint(x: 0, y: 1), context: context)[0] - 0.8) < 0.001)
        #expect(abs(rgba(result, at: CGPoint(x: 1, y: 1), context: context)[0] - upper) < 0.001)
        #expect(abs(rgba(result, at: CGPoint(x: 1, y: 0), context: context)[0] - lower) < 0.001)
        #expect(rgba(result, at: CGPoint(x: 2, y: 0), context: context) == [0, 0, 0, 0])
    }

    @Test func clipsAgainAfterALargeOutlierIsRemoved() throws {
        let frames = ([0.18, 0.19, 0.20, 0.20, 0.20, 0.30, 0.90] as [Float]).map {
            grayImage([$0], width: 1, height: 1)
        }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: .sigmaClipMean,
                percentile: 0.5, sigma: 2.2, extent: frames[0].extent, context: context
            ))
        #expect(abs(rgba(result, at: .zero, context: context)[0] - 0.1975) < 0.001)
    }

    @Test func kappaSigmaClipsIterativelyAroundTheMean() throws {
        let frames = ([0.18, 0.19, 0.20, 0.20, 0.20, 0.30, 0.90] as [Float]).map {
            grayImage([$0], width: 1, height: 1)
        }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: .kappaSigmaClipping,
                percentile: 0.5, sigma: 2, extent: frames[0].extent, context: context
            ))
        #expect(abs(rgba(result, at: .zero, context: context)[0] - 0.194) < 0.001)
    }

    @Test func kappaSigmaRejectsHighAndLowOutliers() throws {
        let values: [Float] = [0.1, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.9]
        let frames = values.map { grayImage([$0], width: 1, height: 1) }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: .kappaSigmaClipping,
                percentile: 0.5, sigma: 1.6, extent: frames[0].extent, context: context
            ))
        #expect(abs(rgba(result, at: .zero, context: context)[0] - 0.4) < 0.001)
    }

    @Test(arguments: [
        ([Float(0.2)], Float(0.2)),
        ([Float(0.2), 0.8], Float(0.5)),
        ([Float(0.2), 0.2, 0.2], Float(0.2)),
    ])
    func kappaSigmaHandlesFewOrEqualSamples(values: [Float], expected: Float) throws {
        let frames = values.map { grayImage([$0], width: 1, height: 1) }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: .kappaSigmaClipping,
                percentile: 0.5, sigma: 2, extent: frames[0].extent, context: context
            ))
        #expect(abs(rgba(result, at: .zero, context: context)[0] - expected) < 0.001)
    }

    @Test(arguments: [StackMode.minHorizonNoise, .maxHorizonAccuracy])
    func horizonPoliciesClipBeforeAveragingTheMiddleHalfOfRanks(mode: StackMode) throws {
        let values: [Float] = [0, 0.1, 0.2, 0.3, 0.4, 0.45, 0.5, 0.55, 0.6, 0.65, 3]
        let frames = values.enumerated().map { index, value in
            let full = grayImage([value, index == 0 ? 0.2 : 0.8], width: 2, height: 1)
            return index < 2 ? full : full.cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: frames.count), mode: mode,
                percentile: 0.9, sigma: 2.5, extent: frames[0].extent, context: context))

        #expect(abs(rgba(result, at: .zero, context: context)[0] - 0.405) < 0.001)
        #expect(abs(rgba(result, at: CGPoint(x: 1, y: 0), context: context)[0] - 0.5) < 0.001)
    }
}

@MainActor
struct StackBackgroundNormalizerTests {
    @Test func usesOnlyCoveredMaskPixelsAndPreservesStarContrast() throws {
        let width = 12
        let height = 8
        let reference = grayImage(Array(repeating: 0.2, count: width * height), width: width, height: height)
        var values = Array(repeating: Float(0.95), count: width * height)
        values.replaceSubrange(0..<48, with: repeatElement(0.1, count: 48))
        values[17] = 0.6
        let moving = grayImage(values, width: width, height: height)
            .cropped(to: CGRect(x: 2, y: 0, width: 10, height: 8))
        let mask = grayImage(
            Array(repeating: 1, count: 48) + Array(repeating: 0, count: 48), width: width, height: height
        )
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackBackgroundNormalizer.normalize(
                [reference, moving], mask: mask, extent: reference.extent, context: context
            ))
        let corrected = result[1]

        #expect(abs(rgba(corrected, at: CGPoint(x: 2, y: 6), context: context)[0] - 0.2) < 0.001)
        #expect(abs(rgba(corrected, at: CGPoint(x: 5, y: 6), context: context)[0] - 0.7) < 0.001)
        #expect(rgba(corrected, at: CGPoint(x: 0, y: 6), context: context)[3] == 0)
    }

    @Test func matchesEachColorChannelToTheBase() throws {
        let base = colorImage([0.05, 0.06, 0.08])
        let moving = colorImage([0.07, 0.068, 0.08])
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackBackgroundNormalizer.normalize([base, moving], mask: nil, extent: base.extent, context: context))
        let corrected = rgba(result[1], at: CGPoint(x: 8, y: 8), context: context)
        #expect(zip(corrected, [0.05, 0.06, 0.08] as [Float]).allSatisfy { abs($0 - $1) < 0.0002 }, "\(corrected)")
    }

    @Test func appliesTransparencyBeforeMatchingTheBackground() throws {
        let width = 32
        var values = Array(repeating: Float(0.05), count: width * width)
        values[width * 16 + 16] = 0.35
        let base = grayImage(values, width: width, height: width)
        let hazy = grayImage(values.map { 0.7 * $0 + 0.03 }, width: width, height: width)
        let context = StackPixelCombiner.makeContext()
        let result = try #require(
            StackBackgroundNormalizer.normalize(
                [base, hazy], mask: nil, extent: base.extent, context: context, scales: [1, 1 / 0.7]))
        #expect(abs(rgba(result[1], at: CGPoint(x: 16, y: 15), context: context)[0] - 0.35) < 0.001)
        #expect(abs(rgba(result[1], at: CGPoint(x: 4, y: 4), context: context)[0] - 0.05) < 0.001)
    }

    @Test func weightsPhotosByTheInverseOfTheirNoiseVariance() throws {
        let deviations: [Float] = [1, 1, 2, 4]
        let context = StackPixelCombiner.makeContext()
        let side = 400
        // Different gradients and brightness must not change the weights.
        let photos = deviations.enumerated().map { index, deviation in
            noisyPhoto(side: side, level: 0.05 + 0.03 * Float(index), deviation: 0.002 * deviation, seed: UInt64(index))
        }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let weights = StackNoiseWeights.inverseVariance(of: photos, mask: nil, extent: extent, context: context)
        for (weight, deviation) in zip(weights, deviations) {
            #expect(abs(weight / weights[0] * deviation * deviation - 1) < 0.05, "\(weights)")
        }
        let scaled = StackNoiseWeights.inverseVariance(
            of: [photos[0], photos[1]], scales: [1, 2], mask: nil, extent: extent, context: context)
        #expect(abs(scaled[0] / scaled[1] - 4) < 0.2, "\(scaled)")

        func noise(_ weights: [Float]) throws -> Float {
            let flat = deviations.enumerated().map { index, deviation in
                noisyPhoto(side: 128, level: 0.05, deviation: 0.002 * deviation, seed: UInt64(10 + index), slope: 0)
            }
            let bounds = CGRect(x: 0, y: 0, width: 128, height: 128)
            let result = try #require(
                StackPixelCombiner.combine(
                    flat, weights: weights, mode: .weightedMean, percentile: 0.5, sigma: 2.5, extent: bounds,
                    context: context))
            var pixels = [Float](repeating: 0, count: 128 * 128 * 4)
            context.render(
                result, toBitmap: &pixels, rowBytes: 128 * 16, bounds: bounds, format: .RGBAf,
                colorSpace: StackPixelCombiner.colorSpace)
            let squares = stride(from: 0, to: pixels.count, by: 4).map { pow(pixels[$0] - 0.05, 2) }
            return (squares.reduce(0, +) / Float(squares.count)).squareRoot()
        }
        let best = 0.002 / deviations.reduce(0) { $0 + 1 / ($1 * $1) }.squareRoot()
        #expect(abs(try noise(weights) / best - 1) < 0.03)
        #expect(try noise([1, 1, 1, 1]) > 1.5 * best)
    }

    @Test func noiseWeightsStayEqualWhenNoiseCannotBeMeasured() {
        let flat = grayImage(Array(repeating: 0.2, count: 64 * 64), width: 64, height: 64)
        let context = StackPixelCombiner.makeContext()
        #expect(
            StackNoiseWeights.inverseVariance(of: [flat, flat], mask: nil, extent: flat.extent, context: context)
                == [1, 1])
        let mask = grayImage(Array(repeating: 0, count: 64 * 64), width: 64, height: 64)
        #expect(
            StackNoiseWeights.inverseVariance(of: [flat, flat], mask: mask, extent: flat.extent, context: context)
                == [1, 1])
    }

    private func noisyPhoto(side: Int, level: Float, deviation: Float, seed: UInt64, slope: Float = 0.02) -> CIImage {
        var random = SeededNoise(seed: seed)
        let values = (0..<(side * side)).map { index in
            level + slope * Float(index % side) / Float(side) + deviation * Float(random.next())
        }
        return grayImage(values, width: side, height: side)
    }

    @Test(arguments: [Float(0.7), 1, 1.3])
    func measuresTransparencyFromMatchedStars(_ transparency: Float) {
        let context = StackPixelCombiner.makeContext()
        let base = photometryField(transparency: 1, seed: 1)
        let moving = photometryField(transparency: transparency, seed: 2)
        let matches = (0..<25).map { index -> StarAlignment.Match in
            let point = CGPoint(x: 24.5 + Double(index % 5) * 40, y: 24.5 + Double(index / 5) * 40)
            return .init(reference: point, moving: point)
        }
        let scale = StarPhotometry.scale(reference: base, moving: moving, matches: matches, context: context)
        if transparency == 1 {
            #expect(scale == 1, "Noise alone must not change the exposure")
        } else {
            #expect(abs(scale * transparency - 1) < 0.02, "\(scale)")
        }
    }

    private func colorImage(_ color: [Float]) -> CIImage {
        let pixels: [Float] = (0..<256).flatMap { _ -> [Float] in color + [1] }
        return CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: 256,
            size: CGSize(width: 16, height: 16), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
    }

    private func photometryField(transparency: Float, seed: UInt64) -> CIImage {
        let width = 210
        var state = seed
        var values = (0..<(width * width)).map { _ -> Float in
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return 0.04 + 0.004 * (Float(state >> 40) / Float(1 << 24) - 0.5)
        }
        for star in 0..<25 {
            let amplitude = transparency * (0.15 + 0.02 * Float(star))
            for offset in 0..<169 {
                let x = offset % 13 - 6
                let y = offset / 13 - 6
                values[(24 + star / 5 * 40 + y) * width + 24 + star % 5 * 40 + x] +=
                    amplitude * exp(-Float(x * x + y * y) / 4)
            }
        }
        return grayImage(values, width: width, height: width)
            .transformed(by: CGAffineTransform(scaleX: 1, y: -1))
            .transformed(by: CGAffineTransform(translationX: 0, y: CGFloat(width)))
    }
}

@MainActor
struct StackRegistrationTests {
    private let stars = [(19, 29), (47, 44), (91, 38), (21, 85), (58, 70), (100, 99), (40, 112), (78, 93)]

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTRUX_RAW_REGRESSION_DIR"] != nil))
    func alignsAndStacksLongIntervalRawSequence() async throws {
        let names = ["DSC03201.ARW", "DSC03200.ARW", "DSC03153.ARW", "DSC03154.ARW"]
        let directory = try #require(ProcessInfo.processInfo.environment["ASTRUX_RAW_REGRESSION_DIR"])
        let images = try names.map { name in
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return try #require(ImportedImageSource.decode(data: data, fileName: name))
        }
        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8)
        try #require(preview.estimates.count == names.count - 1)
        for (index, estimate) in preview.estimates.enumerated() {
            let alignment = try #require(estimate, "\(names[index + 1]) should align")
            let context = StackPixelCombiner.makeContext()
            let reference = images[0].normalizedCIImage
            let warped = try #require(alignment.warp(images[index + 1].normalizedCIImage, to: reference.extent))
            let seeds = try ImageStackProcessor.detectStarsDoG(from: images[0], maxDimension: 2048)
                .map { CGPoint(x: CGFloat($0.x), y: reference.extent.height - CGFloat($0.y)) }
                .filter { $0.y > reference.extent.height * 0.4 }
            let anchors = StarCentroid.measure(
                in: reference, near: Array(seeds.prefix(120)), searchRadius: 5, context: context
            )
            .compactMap { $0 }
            .filter { before in
                !alignment.matches.contains {
                    hypot(before.x - $0.reference.x, before.y - $0.reference.y) < 25
                }
            }
            let afters = StarCentroid.measure(in: warped, near: anchors, searchRadius: 8, context: context)
            let errors = zip(anchors, afters).compactMap { before, after in
                after.map { hypot(before.x - $0.x, before.y - $0.y) }
            }.sorted()
            try #require(errors.count >= 20)
            let p90 = errors[Int(ceil(0.9 * Double(errors.count))) - 1]
            #expect(p90 < 5, "\(names[index + 1]) held-out star P90: \(p90) px")
        }
        let stacked = try #require(try stack(images, groundMask: []))
        #expect(stacked.includedFrameCount == 4)
    }
    #endif

    @Test func registersRotationAndVerticalShiftDespiteReorderedStars() throws {
        let moving = stars.map { StarPoint(x: Float($0.0), y: Float($0.1), brightness: 1) }
        let angle: Float = 0.08
        let reference =
            moving.reversed().map { point in
                StarPoint(
                    x: cos(angle) * point.x - sin(angle) * point.y + 4,
                    y: sin(angle) * point.x + cos(angle) * point.y - 7, brightness: 1
                )
            } + [StarPoint(x: 4, y: 120, brightness: 1)]
        let result = try #require(
            StarRegistration(reference: reference, tolerance: 2).estimate(moving: moving))
        #expect(abs(result.matrix.tx - 4) < 0.01)
        #expect(abs(result.matrix.ty + 7) < 0.01)
        #expect(abs(atan2(result.matrix.b, result.matrix.a) - CGFloat(angle)) < 0.001)
        #expect(abs(hypot(result.matrix.a, result.matrix.b) - 1) < 0.001)
    }

    @Test func registersScaleAndRotationWhenBrightestStarsAreUnmatched() throws {
        let common = stars.map { StarPoint(x: Float($0.0) * 3, y: Float($0.1) * 3, brightness: 1) }
        let distractors = (0..<16).map { index -> StarPoint in
            let x = 520 + (index % 4) * 20
            let y = 500 + (index / 4) * 22
            return StarPoint(x: Float(x), y: Float(y), brightness: 2)
        }
        let angle: CGFloat = 0.24
        let transform = CGAffineTransform(scaleX: 1.055, y: 1.055).rotated(by: angle)
            .concatenating(CGAffineTransform(translationX: 25, y: -18))
        let reference = common.reversed().map { star in
            let point = CGPoint(x: CGFloat(star.x), y: CGFloat(star.y)).applying(transform)
            return StarPoint(x: Float(point.x), y: Float(point.y), brightness: 1)
        }
        let result = try #require(
            StarRegistration(reference: reference, tolerance: 2).estimate(moving: distractors + common)
        )
        #expect(abs(hypot(result.matrix.a, result.matrix.b) - 1.055) < 0.001)
        #expect(abs(atan2(result.matrix.b, result.matrix.a) - angle) < 0.001)
        for star in common {
            let point = CGPoint(x: CGFloat(star.x), y: CGFloat(star.y))
            let actual = point.applying(result.matrix)
            let expected = point.applying(transform)
            #expect(hypot(actual.x - expected.x, actual.y - expected.y) < 0.05)
        }
    }

    @Test func matchesStarsAcrossTheWholeFieldRegardlessOfTheirPosition() throws {
        // Stars far from the origin, on both sides of it, and alone in their cell all stay reachable.
        var random = SeededNoise(seed: 16)
        let reference = (0..<200).map { _ in
            StarPoint(
                x: Float(random.uniform() * 1200 - 300), y: Float(random.uniform() * 900 - 200), brightness: 1)
        }
        let shift = SIMD2<Float>(37.25, -18.5)
        let moving = reference.reversed().map {
            StarPoint(x: $0.x - shift.x, y: $0.y - shift.y, brightness: 1)
        }
        let result = try #require(
            StarRegistration(reference: reference, tolerance: 2).estimate(moving: Array(moving)))
        #expect(result.matches.count > 190)
        #expect(result.rmsError < 0.001)
        #expect(abs(result.matrix.tx - CGFloat(shift.x)) < 0.001 && abs(result.matrix.ty - CGFloat(shift.y)) < 0.001)
    }

    @Test func rejectsMirroredStarFields() {
        let reference = stars.map { StarPoint(x: Float($0.0), y: Float($0.1), brightness: 1) }
        let mirrored = reference.map { StarPoint(x: 128 - $0.x, y: $0.y, brightness: 1) }
        #expect(StarRegistration(reference: reference, tolerance: 2).estimate(moving: mirrored) == nil)
    }

    @Test func rejectsALargeCentroidResidualBeforeRefitting() throws {
        let reference = stars.map { StarPoint(x: Float($0.0), y: Float($0.1), brightness: 1) }
        let moving = reference.enumerated().map { index, point in
            StarPoint(x: point.x - 5 + (index == 0 ? 1.7 : 0), y: point.y + 4, brightness: 1)
        }
        let result = try #require(StarRegistration(reference: reference, tolerance: 2).estimate(moving: moving))
        #expect(abs(result.matrix.tx - 5) < 0.01)
        #expect(abs(result.matrix.ty + 4) < 0.01)
        #expect(abs(hypot(result.matrix.a, result.matrix.b) - 1) < 0.001)
        #expect(result.matches.count == reference.count - 1)
    }

    @Test func measuresASubpixelStarAgainstItsLocalBackground() throws {
        let side = 80
        let center = CGPoint(x: 42.2, y: 35.7)
        let values = (0..<(side * side)).map { index -> Float in
            let dx = Double(index % side) + 0.5 - center.x
            let dy = Double(side - index / side) - 0.5 - center.y
            return 0.14 + 0.6 * Float(exp(-(dx * dx / 9 + dy * dy / 5)))
        }
        let image = grayImage(values, width: side, height: side)
        let context = StackPixelCombiner.makeContext()
        let seed = CGPoint(x: 37, y: 38)
        let measured = try #require(
            StarCentroid.measure(in: image, near: seed, searchRadius: 7, context: context)
        )
        #expect(hypot(measured.x - center.x, measured.y - center.y) < 0.1)
        let outside = CGPoint(x: 5, y: 5)
        let otherSeed = CGPoint(x: 45, y: 31)
        let seeds = [outside, seed] + Array(repeating: otherSeed, count: 16)
        let batched = StarCentroid.measure(in: image, near: seeds, searchRadius: 7, context: context)
        let expected = seeds.map { StarCentroid.measure(in: image, near: $0, searchRadius: 7, context: context) }
        #expect(batched == expected)
    }

    @Test func tracksTheNearestStarInsteadOfABrighterNeighbor() throws {
        let side = 100
        let target = CGPoint(x: 42.2, y: 45.7)
        let brighterNeighbor = CGPoint(x: 50.2, y: 45.7)
        let values = (0..<(side * side)).map { index -> Float in
            let x = Double(index % side) + 0.5
            let y = Double(side - index / side) - 0.5
            let targetDistance = pow(x - target.x, 2) + pow(y - target.y, 2)
            let neighborDistance = pow(x - brighterNeighbor.x, 2) + pow(y - brighterNeighbor.y, 2)
            return 0.04 + 0.25 * Float(exp(-targetDistance / 5)) + 0.85 * Float(exp(-neighborDistance / 5))
        }
        let image = grayImage(values, width: side, height: side)
        let measured = try #require(
            StarCentroid.measure(
                in: image, near: CGPoint(x: 40, y: 46), searchRadius: 12, context: StackPixelCombiner.makeContext())
        )

        #expect(hypot(measured.x - target.x, measured.y - target.y) < 0.5)
    }

    @Test(arguments: [(3, 19), (4, 34), (5, 57)])
    func adaptsRansacTrialsToInlierRatio(_ trial: (sampleCount: Int, expected: Int)) {
        let sampleCount = trial.sampleCount
        #expect(
            StarAlignment.ransacIterationLimit(inlierCount: 60, matchCount: 100, sampleCount: sampleCount)
                == trial.expected)
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 80, matchCount: 100, sampleCount: sampleCount) == 16)
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 100, matchCount: 100, sampleCount: sampleCount) == 16)
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 0, matchCount: 100, sampleCount: sampleCount) == 256)
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 1, matchCount: 100, sampleCount: sampleCount) == 256)
    }

    @Test func ransacTrialLimitHandlesLowInlierRates() {
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 50, matchCount: 100, sampleCount: 5) == 146)
        #expect(StarAlignment.ransacIterationLimit(inlierCount: 30, matchCount: 100, sampleCount: 5) == 256)
    }

    @Test func globallyRefinesLargeTranslationAndDistortionWithOutliers() throws {
        let extent = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        func target(_ point: CGPoint) -> CGPoint {
            let x = point.x - 512
            let y = point.y - 512
            let w = 1 + 0.00006 * x - 0.00005 * y
            return CGPoint(x: 682 + (x + 0.045 * y) / w, y: 402 + (y + 0.025 * x) / w)
        }
        let pairs = (0..<64).map { index in
            let point = CGPoint(x: 130 + (index % 8) * 95, y: 130 + (index / 8) * 95)
            let noise = index.isMultiple(of: 5) ? CGAffineTransform(translationX: -50, y: 40) : .identity
            return StarAlignment.Match(reference: target(point).applying(noise), moving: point)
        }
        #expect(StarAlignment.refine(pairs, coarse: .identity, extent: extent, searchRadius: 8) == nil)
        let alignment = try #require(StarAlignment.refineGlobally(pairs, coarse: .identity, extent: extent))
        #expect(alignment.model == .projective)
        #expect(alignment.matches.count >= 50)
        let independent = CGPoint(x: 430, y: 740)
        let actual = alignment.project(independent)
        let expected = target(independent)
        #expect(hypot(actual.x - expected.x, actual.y - expected.y) < 0.05)
    }

    @Test(arguments: ["scale", "reflection", "rotation", "projective"])
    func globallyRejectsImplausibleOrUnstableGeometry(kind: String) {
        let extent = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        let pairs = (0..<64).map { index -> StarAlignment.Match in
            let point = CGPoint(x: 120 + (index % 8) * 110, y: 120 + (index / 8) * 110)
            let x = point.x - 512
            let y = point.y - 512
            let target: CGPoint
            switch kind {
            case "scale": target = CGPoint(x: 512 + 1.5 * x, y: 512 + 1.5 * y)
            case "reflection": target = CGPoint(x: 512 - x, y: 512 + y)
            case "rotation": target = CGPoint(x: 512 - y, y: 512 + x)
            default:
                let w = 1 + 0.002 * x
                target = CGPoint(x: 512 + x / w, y: 512 + y / w)
            }
            return .init(reference: target, moving: point)
        }
        #expect(StarAlignment.refineGlobally(pairs, coarse: .identity, extent: extent) == nil)
    }

    /// Matches of a fixed camera pointed 40 degrees above the southern horizon at latitude 35.
    private func skyRotationMatches(focal: Double, minutes: Double, extent: CGRect) -> [StarAlignment.Match] {
        let altitude = 40.0 * .pi / 180
        let latitude = 35.0 * .pi / 180
        let axis = SIMD3(
            0, cos(altitude) * sin(latitude) + sin(altitude) * cos(latitude),
            sin(altitude) * sin(latitude) - cos(altitude) * cos(latitude))
        let rotation = simd_double3x3(simd_quatd(angle: 2 * .pi * minutes / 1436.07, axis: axis))
        let scale = focal / 35.9 * extent.width
        return (0..<300).compactMap { index in
            let point = CGPoint(
                x: extent.width * (Double(index % 20) + 0.5) / 20, y: extent.height * (Double(index / 20) + 0.5) / 15)
            let seen = rotation * SIMD3((point.x - extent.midX) / scale, (point.y - extent.midY) / scale, 1)
            let moved = CGPoint(x: extent.midX + scale * seen.x / seen.z, y: extent.midY + scale * seen.y / seen.z)
            guard seen.z > 0.1, extent.contains(moved) else { return nil }
            return .init(reference: point, moving: moved)
        }
    }

    @Test(arguments: [(14.0, 15.0), (14, 35), (14, 60), (24, 35), (24, 60), (50, 60)])
    func acceptsLongSkyRotationOfAFixedCamera(focal: Double, minutes: Double) throws {
        let extent = CGRect(x: 0, y: 0, width: 7008, height: 4672)
        let matches = skyRotationMatches(focal: focal, minutes: minutes, extent: extent)
        let alignment = try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
        #expect(alignment.model == .projective)
        #expect(alignment.matches.count == matches.count)
        #expect(alignment.rmsError < 0.01)
    }

    @Test func rejectsStrongDistortionThatNoCameraRotationExplains() {
        let extent = CGRect(x: 0, y: 0, width: 7008, height: 4672)
        let matches = skyRotationMatches(focal: 14, minutes: 60, extent: extent)
        // The same stretch in one direction only, a sheared copy, and more rotation than two hours of sky.
        let variants: [(String, (CGPoint) -> CGPoint)] = [
            ("stretch", { CGPoint(x: $0.x, y: 4672 / 2 + 1.35 * ($0.y - 4672 / 2)) }),
            ("shear", { CGPoint(x: $0.x + 0.35 * ($0.y - 4672 / 2), y: $0.y) }),
        ]
        for (name, change) in variants {
            let altered = matches.map { StarAlignment.Match(reference: change($0.reference), moving: $0.moving) }
            #expect(StarAlignment.refineGlobally(altered, coarse: .identity, extent: extent) == nil, "\(name)")
        }
        let tooLong = skyRotationMatches(focal: 24, minutes: 150, extent: extent)
        #expect(StarAlignment.refineGlobally(tooLong, coarse: .identity, extent: extent) == nil)
    }

    @Test func globallyRejectsTooFewOrMostlyFalseMatches() {
        let extent = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        let points: [CGPoint] = (0..<36).map { index in
            let x = 120 + (index % 6) * 150
            let y = 120 + (index / 6) * 150
            return CGPoint(x: x, y: y)
        }
        let correct = points.map { StarAlignment.Match(reference: $0, moving: $0) }
        let falseMatches = points.enumerated().map { index, point in
            StarAlignment.Match(reference: points[(index * 7 + 5) % points.count], moving: point)
        }
        #expect(StarAlignment.refineGlobally(Array(correct.prefix(8)), coarse: .identity, extent: extent) == nil)
        let mostlyFalse = Array(correct.prefix(12)) + falseMatches
        #expect(StarAlignment.refineGlobally(mostlyFalse, coarse: .identity, extent: extent) == nil)
    }

    @Test func alignsDistortedStarFieldWhenGlobalSimilarityIsInsufficient() async throws {
        let side = 384
        var state: UInt64 = 123_456
        func jitter() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Int((state >> 32) % 18)
        }
        let points = (0..<120).map { index -> CGPoint in
            let column = index % 12
            let row = index / 12
            let x = 18 + column * 29 + jitter()
            let y = 22 + row * 34 + jitter()
            return CGPoint(x: x, y: y)
        }
        func moved(_ point: CGPoint) -> CGPoint {
            let x = point.x - 192
            let y = point.y - 192
            let w = 1 + 0.0003 * x - 0.00016 * y
            return CGPoint(x: 227 + (x + 0.045 * y) / w, y: 172 + (y + 0.025 * x) / w)
        }
        let movingPoints = points.map(moved)
        func starPoints(_ points: [CGPoint]) -> [StarPoint] {
            points.filter { $0.x >= 4 && $0.y >= 4 && $0.x < 380 && $0.y < 380 }.map {
                StarPoint(x: Float($0.x), y: Float($0.y), brightness: 1)
            }
        }
        let coarse = try #require(
            StarRegistration(reference: starPoints(points), tolerance: 2).estimate(moving: starPoints(movingPoints)))
        let coarseErrors = zip(points, movingPoints).map { reference, moving in
            let projected = moving.applying(coarse.matrix)
            return hypot(projected.x - reference.x, projected.y - reference.y)
        }
        #expect((coarseErrors.max() ?? 0) > 2)

        func image(_ points: [CGPoint]) -> CIImage {
            var pixels = [Float](repeating: 0.05, count: side * side)
            for point in points {
                let centerX = Int(point.x.rounded())
                let centerY = Int(point.y.rounded())
                guard centerX >= -5, centerX < side + 5, centerY >= -5, centerY < side + 5 else { continue }
                for y in max(0, centerY - 5)...min(side - 1, centerY + 5) {
                    for x in max(0, centerX - 5)...min(side - 1, centerX + 5) {
                        let dx = CGFloat(x) - point.x
                        let dy = CGFloat(y) - point.y
                        pixels[(side - 1 - y) * side + x] += Float(0.8 * exp(-(dx * dx + dy * dy) / 5))
                    }
                }
            }
            return grayImage(pixels, width: side, height: side)
        }
        let context = StackPixelCombiner.makeContext()
        let reference = image(points)
        let frames = try [reference, image(movingPoints)].map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
        }
        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: frames, groundBrushMask: [], brushMaskResolution: 8)
        let alignment = try #require(preview.estimates.first ?? nil)
        for (reference, moving) in zip(points, movingPoints)
        where moving.x > 20 && moving.x < 364 && moving.y > 20 && moving.y < 364 {
            let source = moving.applying(CGAffineTransform(translationX: 0.5, y: 0.5))
            let target = reference.applying(CGAffineTransform(translationX: 0.5, y: 0.5))
            let actual = alignment.project(source)
            #expect(hypot(actual.x - target.x, actual.y - target.y) < 1)
        }
        let result = try #require(try stack(frames, groundMask: []))
        #expect(result.includedFrameCount == 2)
    }

    @Test(arguments: [StarAlignment.Model.similarity, .affine, .projective])
    func choosesTheSimplestSupportedGeometry(model: StarAlignment.Model) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let moving = (0..<25).map { index -> CGPoint in
            let row = index / 5
            let column = index % 5
            return CGPoint(x: 30 + column * 46 + row, y: 30 + row * 46 + column)
        }
        func target(_ point: CGPoint) -> CGPoint {
            let x = point.x - extent.midX
            let y = point.y - extent.midY
            let shear = model == .similarity ? 0.0 : 0.025
            let w = model == .projective ? (1 + 0.00035 * x - 0.0002 * y) : 1
            return CGPoint(x: extent.midX + (x + shear * y) / w, y: extent.midY + y / w)
        }
        let pairs = moving.enumerated().map { index, point in
            StarAlignment.Match(
                reference: target(point).applying(
                    index % 8 == 0 ? CGAffineTransform(translationX: 5, y: -3) : .identity
                ), moving: point)
        }
        let result = try #require(StarAlignment.refine(pairs, coarse: .identity, extent: extent, searchRadius: 8))
        #expect(result.model == model)
        #expect(result.matches.count == 21)
        let independent = CGPoint(x: 225.5, y: 112.5)
        let expected = target(independent)
        let projected = result.project(independent)
        #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.02)
        let context = StackPixelCombiner.makeContext()
        let stamp = grayImage(
            (0..<169).map {
                let x = Float($0 % 13 - 6)
                let y = Float($0 / 13 - 6)
                return exp(-(x * x + y * y) / 6)
            }, width: 13, height: 13
        ).transformed(by: CGAffineTransform(translationX: 219, y: 106))
        let field = stamp.composited(over: CIImage(color: .black).cropped(to: extent))
        let warped = try #require(result.warp(field, to: extent))
        let measured = try #require(StarCentroid.measure(in: warped, near: expected, searchRadius: 4, context: context))
        #expect(hypot(measured.x - expected.x, measured.y - expected.y) < 0.15)
    }

    @Test(arguments: AlignmentLeastSquaresSolver.allCases)
    func solvesAlignmentWithSelectedLeastSquaresSolver(solver: AlignmentLeastSquaresSolver) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        let moving = (0..<25).map { index -> CGPoint in
            let row = index / 5
            let column = index % 5
            return CGPoint(x: 24 + column * 48 + row, y: 28 + row * 46 + column)
        }
        let matches = moving.map { point in
            StarAlignment.Match(
                reference: CGPoint(x: point.x + 0.025 * (point.y - 128) + 2, y: point.y - 1.5),
                moving: point)
        }

        let alignment = try #require(
            StarAlignment.refine(
                matches, coarse: .identity, extent: extent, searchRadius: 8, solver: solver))
        let expected = CGPoint(x: 219 + 0.025 * (112 - 128) + 2, y: 112 - 1.5)
        let projected = alignment.project(CGPoint(x: 219, y: 112))
        #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.02)
    }

    @Test(arguments: AlignmentLeastSquaresSolver.allCases)
    func solvesProjectiveAlignmentWithSelectedLeastSquaresSolver(solver: AlignmentLeastSquaresSolver) throws {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        func target(_ point: CGPoint) -> CGPoint {
            let x = point.x - extent.midX
            let y = point.y - extent.midY
            let w = 1 + 0.00035 * x - 0.0002 * y
            return CGPoint(x: extent.midX + (x + 0.025 * y) / w, y: extent.midY + y / w)
        }
        let matches = (0..<25).map { index in
            let point = CGPoint(x: 30 + 46 * (index % 5), y: 30 + 46 * (index / 5))
            return StarAlignment.Match(reference: target(point), moving: point)
        }
        let result = try #require(
            StarAlignment.refine(matches, coarse: .identity, extent: extent, searchRadius: 8, solver: solver))
        #expect(result.model == .projective)
        let point = CGPoint(x: 220, y: 115)
        let expected = target(point)
        let projected = result.project(point)
        #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.02)
    }

    @Test func rejectsAPreciseFitConfinedToOneSmallPartOfTheFrame() {
        let pairs = stars.map { x, y in
            let point = CGPoint(x: x, y: y)
            return StarAlignment.Match(reference: point, moving: point)
        }

        #expect(
            StarAlignment.refine(
                pairs, coarse: .identity, extent: CGRect(x: 0, y: 0, width: 1024, height: 1024), searchRadius: 4
            ) == nil
        )
    }

    @Test func rejectsMatchesWhenEitherImageHasAConcentratedStarField() {
        let extent = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let expanded = CGAffineTransform(a: 10, b: 0, c: 0, d: 10, tx: -4500, ty: -4500)
        let pairs = (0..<25).map { index in
            let point = CGPoint(x: 480 + 10 * (index % 5), y: 480 + 10 * (index / 5))
            return StarAlignment.Match(reference: point.applying(expanded), moving: point)
        }
        #expect(StarAlignment.refine(pairs, coarse: expanded, extent: extent, searchRadius: 8) == nil)
        let reversed = pairs.map { StarAlignment.Match(reference: $0.moving, moving: $0.reference) }
        #expect(StarAlignment.refine(reversed, coarse: expanded.inverted(), extent: extent, searchRadius: 8) == nil)
    }

    @Test(arguments: [false, true])
    func rejectsProjectiveSamplesWithNearlyCollinearPointsOnEitherSide(degenerateReference: Bool) {
        let extent = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let spread = [
            CGPoint(x: 100, y: 100), CGPoint(x: 900, y: 100),
            CGPoint(x: 100, y: 900), CGPoint(x: 900, y: 900), CGPoint(x: 500, y: 500),
        ]
        let nearlyCollinear = [
            CGPoint(x: 100, y: 500), CGPoint(x: 300, y: 500.001),
            CGPoint(x: 600, y: 499.999), CGPoint(x: 900, y: 500),
            CGPoint(x: 400, y: 900),
        ]
        let good = spread.map { StarAlignment.Match(reference: $0, moving: $0) }
        let bad = zip(spread, nearlyCollinear).map { point, linePoint in
            StarAlignment.Match(
                reference: degenerateReference ? linePoint : point,
                moving: degenerateReference ? point : linePoint)
        }
        #expect(StarAlignment.projectiveSampleIsWellConditioned(good, extent: extent))
        #expect(!StarAlignment.projectiveSampleIsWellConditioned(bad, extent: extent))
    }

    @Test func rejectsRankDeficientProjectiveSystems() {
        func rows(_ points: [CGPoint]) -> [[Double]] {
            points.flatMap { point -> [[Double]] in
                let x = Double(point.x)
                let y = Double(point.y)
                return [
                    [x, y, 1, 0, 0, 0, -x * x, -x * y],
                    [0, 0, 0, x, y, 1, -y * x, -y * y],
                ]
            }
        }
        let spread = [
            CGPoint(x: -0.8, y: -0.8), CGPoint(x: 0.8, y: -0.8),
            CGPoint(x: -0.8, y: 0.8), CGPoint(x: 0.8, y: 0.8), CGPoint(x: 0, y: 0),
        ]
        let nearlyCollinear = [
            CGPoint(x: -0.8, y: 0), CGPoint(x: -0.4, y: 0.0000001),
            CGPoint(x: 0.4, y: -0.0000001), CGPoint(x: 0.8, y: 0),
            CGPoint(x: 0.1, y: 0.8),
        ]
        #expect(StarAlignment.projectiveSystemIsWellConditioned(rows(spread)))
        #expect(!StarAlignment.projectiveSystemIsWellConditioned(rows(nearlyCollinear)))
    }

    @Test func findsDistributedFitEvenWhenALocalFalseMatchHasLessError() throws {
        let extent = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let spread = [
            (150, 140), (510, 90), (820, 220), (120, 520),
            (860, 560), (220, 860), (500, 810), (850, 900),
        ]
        let correct = spread.enumerated().map { index, point in
            let offset = index.isMultiple(of: 2) ? 0.15 : -0.15
            return StarAlignment.Match(
                reference: CGPoint(x: Double(point.0) + 2 + offset, y: Double(point.1) - 3),
                moving: CGPoint(x: point.0, y: point.1)
            )
        }
        let local = (0..<8).map { index -> StarAlignment.Match in
            let x = 460 + index % 3 * 7
            let y = 440 + index / 3 * 11
            return .init(reference: CGPoint(x: x - 6, y: y + 5), moving: CGPoint(x: x, y: y))
        }
        let fit = try #require(
            StarAlignment.refine(correct + local, coarse: .identity, extent: extent, searchRadius: 8)
        )
        let projected = fit.project(CGPoint(x: 500, y: 600))
        #expect(hypot(projected.x - 502, projected.y - 597) < 0.3)
    }

    @Test(arguments: [1.0, 1.05])
    func warpsSkyInImageCoordinatesAndRejectsAFrameWithoutStars(scale: Double) throws {
        let image = starField()
        let moved = movedSky(image, scale: CGFloat(scale))
        let blank = grayImage(Array(repeating: 0.05, count: 128 * 128), width: 128, height: 128)
        let context = StackPixelCombiner.makeContext()
        let registered = ImageStackProcessor.alignImages([image, moved, blank], context: context, extent: image.extent)
        #expect(registered.count == 2)
        let corrected = try #require(registered.dropFirst().first)
        for (x, y) in stars {
            let point = CGPoint(x: x, y: y)
            #expect(rgba(corrected, at: point, context: context)[0] > 0.65)
        }
        #expect(ImageStackProcessor.alignImages([blank, image], context: context, extent: image.extent).count == 1)
    }

    @Test func previewKeepsRejectedFrameSlotsAndReportsTheResidualOfThePlottedStars() async throws {
        let reference = starField()
        let blank = CIImage(color: .black).cropped(to: reference.extent)
        let context = StackPixelCombiner.makeContext()
        let images = try [reference, blank, movedSky(reference)].map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
        }
        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8
        )
        try #require(preview.estimates.count == 2)
        #expect(preview.estimates[0] == nil)
        let estimate = try #require(preview.estimates[1])
        #expect(estimate.matches.count >= 6)
        var beforeSquared = CGFloat.zero
        var afterSquared = CGFloat.zero
        for match in estimate.matches {
            let corrected = estimate.project(match.moving)
            beforeSquared += pow(match.moving.x - match.reference.x, 2) + pow(match.moving.y - match.reference.y, 2)
            afterSquared += pow(corrected.x - match.reference.x, 2) + pow(corrected.y - match.reference.y, 2)
        }
        let plottedRMS = sqrt(afterSquared / CGFloat(estimate.matches.count))
        #expect(beforeSquared > 100 * afterSquared)
        #expect(abs(CGFloat(estimate.rmsError) - plottedRMS) < 0.001)
    }

    /// The app swaps the base with the first photo, so the photos farthest from a middle base are aligned first.
    /// In sky 9, six accidental matches used to pass as an alignment and mislead the photos after them. In sky 29, a
    /// transform that fits only part of one photo used to pass.
    @Test(arguments: [(0, 7), (6, 7), (11, 7), (11, 9), (11, 29)] as [(Int, UInt64)])
    func alignsEveryFrameOfALongSequenceWhicheverPhotoIsTheBase(base: Int, sky seed: UInt64) async throws {
        let size = (width: 768, height: 512)
        let extent = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let focal = 14 / 35.9 * extent.width
        let altitude = 40.0 * .pi / 180
        let latitude = 35.0 * .pi / 180
        let axis = SIMD3(
            0, cos(altitude) * sin(latitude) + sin(altitude) * cos(latitude),
            sin(altitude) * sin(latitude) - cos(altitude) * cos(latitude))
        /// The sky after `index` steps of three minutes.
        func rotation(_ index: Int) -> simd_double3x3 {
            simd_double3x3(simd_quatd(angle: 2 * .pi * Double(index) * 3 / 1436.07, axis: axis))
        }
        func project(_ direction: SIMD3<Double>) -> CGPoint {
            CGPoint(
                x: extent.midX + focal * direction.x / direction.z, y: extent.midY + focal * direction.y / direction.z)
        }
        var random = SeededNoise(seed: seed)
        let sky = (0..<900).map { _ in
            (
                direction: simd_normalize(SIMD3(random.next(), random.next(), random.next())),
                brightness: 0.05 + 0.5 * pow(random.uniform(), 3)
            )
        }
        let context = StackPixelCombiner.makeContext()
        var images = try (0..<12).map { index in
            var values = (0..<(size.width * size.height)).map { _ in Float(0.03 + 0.001 * random.next()) }
            for star in sky {
                let seen = rotation(index) * star.direction
                let point = project(seen)
                guard seen.z > 0.05, extent.insetBy(dx: 8, dy: 8).contains(point) else { continue }
                for y in (Int(point.y) - 6)...(Int(point.y) + 6) {
                    for x in (Int(point.x) - 6)...(Int(point.x) + 6) {
                        let distance = pow(Double(x) + 0.5 - point.x, 2) + pow(Double(y) + 0.5 - point.y, 2)
                        // Bitmap rows start at the top of the image.
                        values[(size.height - 1 - y) * size.width + x] += Float(star.brightness * exp(-distance / 2.2))
                    }
                }
            }
            let image = grayImage(values, width: size.width, height: size.height)
            return StackImage(cgImage: try #require(context.createCGImage(image, from: extent)))
        }
        var order = Array(0..<12)
        images.swapAt(0, base)
        order.swapAt(0, base)

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8)

        #expect(preview.estimates.count == 11)
        for (index, estimate) in zip(order.dropFirst(), preview.estimates) {
            let alignment = try #require(estimate, "Photo \(index) should align with photo \(base)")
            // Compare with the known rotation in the part of the sky that both photos show.
            for x in stride(from: 100.0, through: 668, by: 142) {
                for y in stride(from: 100.0, through: 412, by: 104) {
                    let direction = SIMD3((x - extent.midX) / focal, (y - extent.midY) / focal, 1)
                    let expected = project(rotation(base) * rotation(index).transpose * direction)
                    guard extent.contains(expected) else { continue }
                    let projected = alignment.project(CGPoint(x: x, y: y))
                    #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.5)
                }
            }
        }
    }

    @Test func rejectedFramesDoNotBecomeSequentialAlignmentReferences() async throws {
        let reference = starField()
        let blank = grayImage(Array(repeating: 0.05, count: 128 * 128), width: 128, height: 128)
        let unrelated = starField(including: [
            (12, 12), (40, 15), (85, 12), (112, 18),
            (12, 48), (43, 61), (83, 52), (113, 65),
        ])
        let context = StackPixelCombiner.makeContext()
        let images = try [reference, blank, unrelated, unrelated].map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
        }

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8
        )

        #expect(preview.estimates.count == 3)
        #expect(preview.estimates.allSatisfy { $0 == nil })
    }

    @Test(arguments: [30, 120])
    func alignmentRemainsAnchoredToTheBaseAcrossManyFrames(frameCount: Int) async throws {
        let alignmentStars = (0..<36).map { index -> (Int, Int) in
            let row = index / 6
            let column = index % 6
            return (12 + column * 18 + (row * 3 + column * 5) % 5, 12 + row * 17 + (column * 7 + row * 2) % 5)
        }
        let reference = grayImage(
            (0..<(128 * 128)).map { index in
                let x = index % 128
                let y = 127 - index / 128
                return 0.05
                    + alignmentStars.reduce(Float.zero) { value, star in
                        let dx = x - star.0
                        let dy = y - star.1
                        return value + 0.8 * exp(-Float(dx * dx + dy * dy) / 5)
                    }
            },
            width: 128,
            height: 128
        )
        let context = StackPixelCombiner.makeContext()
        let translations = (1...frameCount).map { index in
            CGAffineTransform(translationX: CGFloat(index) * 0.3, y: CGFloat(index) * -0.2)
        }
        let images = try
            ([reference]
            + translations.map {
                reference.transformed(by: $0).cropped(to: reference.extent)
            }).map {
                StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
            }

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8,
            alignmentStarCount: AlignmentStarCountPreset.fast.resolvedCount
        )

        try #require(preview.estimates.count == translations.count)
        for (index, estimate) in preview.estimates.enumerated() {
            let alignment = try #require(estimate, "Frame \(index + 2) should align")
            for (x, y) in alignmentStars {
                let basePoint = CGPoint(x: x, y: y)
                let framePoint = basePoint.applying(translations[index])
                let projected = alignment.project(framePoint)
                try #require(
                    hypot(projected.x - basePoint.x, projected.y - basePoint.y) < 0.5,
                    "Frame \(index + 2), expected \(basePoint), got \(projected), \(alignment.model)")
            }
        }
    }

    @Test func stacksThirtyFramesWhenTheBaseStarsDisappearAfterTheFirstFrame() async throws {
        let relayStars = [
            (18, 40), (43, 40), (82, 40), (95, 40),
            (18, 63), (73, 63), (95, 63), (43, 70),
            (18, 100), (63, 100), (89, 100), (95, 100),
            (74, 48), (90, 49), (33, 85), (88, 92),
        ]
        let reference = starField()
        let context = StackPixelCombiner.makeContext()
        let baseImage = StackImage(cgImage: try #require(context.createCGImage(reference, from: reference.extent)))
        let movingImages = try (1...29).map { index in
            let field = starField(including: index == 1 ? stars + relayStars : relayStars)
            let transform = CGAffineTransform(translationX: CGFloat(index), y: CGFloat(index) * -1)
            return StackImage(
                cgImage: try #require(
                    context.createCGImage(
                        field.transformed(by: transform).cropped(to: reference.extent), from: reference.extent))
            )
        }
        let images = [baseImage] + movingImages

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8
        )
        try #require(preview.estimates.count == 29)
        for (index, estimate) in preview.estimates.enumerated() {
            let alignment = try #require(estimate, "Frame \(index + 2) should align from the relay stars")
            let transform = CGAffineTransform(translationX: CGFloat(index + 1), y: CGFloat(index + 1) * -1)
            for (x, y) in relayStars {
                let expected = CGPoint(x: x, y: y)
                let projected = alignment.project(expected.applying(transform))
                #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.5)
            }
        }

        let result = try #require(try stack(images, groundMask: []))

        #expect(result.includedFrameCount == 30)
    }

    @Test func previewDoesNotUseStarsCoveredByTheGroundMask() async throws {
        let reference = starField()
        let context = StackPixelCombiner.makeContext()
        let image = StackImage(cgImage: try #require(context.createCGImage(reference, from: reference.extent)))
        let selectedStars = stars.map { point in
            return DetectedStarState(
                x: Double(point.0) / 128, y: Double(128 - point.1) / 128,
                brightness: 1, isSelected: true)
        }
        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: [image, image], groundBrushMask: Array(repeating: 255, count: 64),
            brushMaskResolution: 8, detectedStars: selectedStars
        )
        #expect(preview.referenceStarCount == 0)
        #expect(preview.estimates.count == 1)
        #expect(preview.estimates.allSatisfy { $0 == nil })
    }

    @Test func alignmentUsesSelectedBaseImageStarsAsReferenceCandidates() async throws {
        let reference = starField()
        let movingReference = starField(including: Array(stars.prefix(6)))
        let context = StackPixelCombiner.makeContext()
        let images = try [reference, movedSky(movingReference)].map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
        }
        let selectedStars = stars.enumerated().map { entry in
            let point = entry.element
            return DetectedStarState(
                x: Double(point.0) / 128, y: Double(128 - point.1) / 128,
                brightness: entry.offset < 6 ? 1 : 0.1, isSelected: true)
        }

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8,
            detectedStars: selectedStars, alignmentStarCount: 6
        )

        #expect(preview.referenceStarCount == 6)
        let estimate = try #require(preview.estimates.first ?? nil)
        #expect(estimate.matches.count == 6)
        for match in estimate.matches {
            #expect(
                selectedStars.contains { star in
                    let selected = CGPoint(x: star.x * 128, y: 128 - star.y * 128)
                    return hypot(match.reference.x - selected.x, match.reference.y - selected.y) < 3
                })
        }

        let deselected = selectedStars.map { star in
            DetectedStarState(
                id: star.id, x: star.x, y: star.y, brightness: star.brightness, isSelected: false)
        }
        let withoutSelectedStars = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8, detectedStars: deselected
        )
        #expect(withoutSelectedStars.referenceStarCount == 0)
        #expect(withoutSelectedStars.estimates.allSatisfy { $0 == nil })

        let manySelections = (0..<400).flatMap { _ in selectedStars }
        let boundedPreview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: [], brushMaskResolution: 8, detectedStars: manySelections
        )
        #expect(boundedPreview.referenceStarCount <= 300)
    }

    @Test func excludesUnregisteredFramesWhenAutomaticSelectionIsNotConfigured() throws {
        let reference = starField()
        let blank = CIImage(color: .black).cropped(to: reference.extent)
        let context = StackPixelCombiner.makeContext()
        let images = try [reference, blank, movedSky(reference)].map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: reference.extent)))
        }

        let result = try #require(try stack(images, groundMask: []))

        #expect(result.includedFrameCount == 2)
    }

    @Test(arguments: [BlendPolicy.hardMask, .luminanceGuidedBlend])
    func keepsTheForegroundFixedWhileStackingTheSky(policy: BlendPolicy) throws {
        let sky = starField()
        let foreground = grayImage([0.9], width: 1, height: 1)
            .transformed(by: CGAffineTransform(translationX: 70, y: 6))
        let context = StackPixelCombiner.makeContext()
        let frames = [sky, movedSky(sky)].map { foreground.composited(over: $0) }
        let images = try frames.map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        let groundMask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        let result = try #require(try stack(images, groundMask: groundMask, policy: policy))

        #expect(result.includedFrameCount == 2)
        let output = try #require(ciImage(result.image))
        #expect(rgba(output, at: CGPoint(x: 70, y: 6), context: context)[0] > 0.85)
        #expect(rgba(output, at: CGPoint(x: 69, y: 6), context: context)[0] < 0.1)
        #expect(rgba(output, at: CGPoint(x: 19, y: 29), context: context)[0] > 0.70)
        #expect(rgba(output, at: CGPoint(x: 21, y: 78), context: context)[0] < 0.1)
    }

    @Test func keepsGroundBoundaryOutOfTheAlignedSkyStack() throws {
        let sky = starField()
        let foreground = grayImage(Array(repeating: 0.8, count: 128 * 16), width: 128, height: 16)
        let context = StackPixelCombiner.makeContext()
        let frames = [sky, movedSky(sky)].map { foreground.composited(over: $0) }
        let images = try frames.map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        let groundMask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        let result = try #require(try stack(images, groundMask: groundMask))
        let output = try #require(ciImage(result.image))
        let boundary = rgba(output, at: CGPoint(x: 64, y: 18), context: context)

        #expect(boundary[0] < 0.1)
        #expect(boundary[3] > 0.99)
    }

    @Test(arguments: [StackMode.mean, .median])
    func preservesSmoothSkyAtGroundMaskBoundary(mode: StackMode) throws {
        let sky = starField(gradient: 0.003)
        let foreground = grayImage(Array(repeating: 0.8, count: 128 * 16), width: 128, height: 16)
        let context = StackPixelCombiner.makeContext()
        let images = try [sky, movedSky(sky)].map { frame in
            let image = foreground.composited(over: frame)
            return StackImage(cgImage: try #require(context.createCGImage(image, from: sky.extent)))
        }
        let groundMask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        let result = try #require(try stack(images, groundMask: groundMask, skyMode: mode))
        let output = try #require(ciImage(result.image))
        for y in 20..<26 {
            let current = rgba(output, at: CGPoint(x: 64, y: y), context: context)
            let next = rgba(output, at: CGPoint(x: 64, y: y + 1), context: context)
            #expect(next[0] >= current[0] - 0.001)
            #expect(current[3] > 0.99)
        }
    }

    @Test func horizonStackPoliciesOverrideTheSavedHorizonTreatment() throws {
        let sky = starField()
        let ground = grayImage(Array(repeating: 0.8, count: 128 * 16), width: 128, height: 16)
        let context = StackPixelCombiner.makeContext()
        let frames = [sky, movedSky(sky)].map { ground.composited(over: $0) }
        let images = try frames.map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        let mask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        var protection = StarProtection()
        protection.horizon = .accuracy
        let noise = try #require(try stack(images, groundMask: mask, skyMode: .minHorizonNoise, protection: protection))
        protection.horizon = .noise
        let accuracy = try #require(
            try stack(images, groundMask: mask, skyMode: .maxHorizonAccuracy, protection: protection))
        let noiseImage = try #require(ciImage(noise.image))
        let accuracyImage = try #require(ciImage(accuracy.image))

        let nearHorizon = CGPoint(x: 26, y: 18)
        #expect(rgba(accuracyImage, at: nearHorizon, context: context)[0] < 0.09)
        #expect(rgba(noiseImage, at: nearHorizon, context: context)[0] > 0.14)
        let groundPoint = CGPoint(x: 26, y: 5)
        #expect(abs(rgba(accuracyImage, at: groundPoint, context: context)[0] - 0.8) < 0.02)
        #expect(abs(rgba(noiseImage, at: groundPoint, context: context)[0] - 0.8) < 0.02)
    }

    @Test(arguments: [false, true])
    func reportsCombiningProgressAndSelectedSkyFrameCount(protectForeground: Bool) async throws {
        let sky = starField()
        let context = StackPixelCombiner.makeContext()
        let images = try [sky, movedSky(sky), sky].map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        let mask =
            protectForeground
            ? Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8) : []
        var protection = StarProtection()
        protection.excludedFrames = [2]
        let (updates, continuation) = AsyncStream<ImageStackProcessor.Progress>.makeStream()
        let result = try #require(
            try stack(
                images, groundMask: mask, protection: protection, progress: { continuation.yield($0) }
            )
        )
        continuation.finish()

        var progress: [ImageStackProcessor.Progress] = []
        for await update in updates { progress.append(update) }
        if case .aligning(let fraction) = progress.first {
            #expect(fraction == 0)
        } else {
            Issue.record("Alignment should be reported first")
        }
        let alignmentFractions = progress.compactMap { update -> Double? in
            guard case .aligning(let fraction) = update else { return nil }
            return fraction
        }
        #expect(alignmentFractions == alignmentFractions.sorted())
        #expect(alignmentFractions.last == 1)
        #expect(alignmentFractions.filter { $0 == 1 }.count == 1)
        let firstCombiningIndex = try #require(
            progress.firstIndex {
                if case .combining = $0 { return true }
                return false
            })
        #expect(firstCombiningIndex > 0)
        if firstCombiningIndex > 0, case .aligning(let fraction) = progress[firstCombiningIndex - 1] {
            #expect(fraction == 1)
        } else {
            Issue.record("Alignment should complete immediately before combining")
        }
        let fractions = progress.compactMap { update -> Double? in
            guard case .combining(let fraction, let count) = update else { return nil }
            #expect(count == 2)
            return fraction
        }
        #expect(result.includedFrameCount == 2)
        #expect(fractions.first == 0)
        #expect(fractions.last == 1)
        #expect(fractions == fractions.sorted())
    }

    @Test func doesNotCompleteAlignmentWhenFrameSelectionFails() async throws {
        let sky = starField()
        let context = StackPixelCombiner.makeContext()
        let images = try [sky, movedSky(sky)].map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        var protection = StarProtection()
        protection.excludedFrames = [1]
        let (updates, continuation) = AsyncStream<ImageStackProcessor.Progress>.makeStream()
        let result = try stack(images, groundMask: [], protection: protection, progress: { continuation.yield($0) })
        continuation.finish()

        #expect(result == nil)
        for await update in updates {
            if case .aligning(let fraction) = update {
                #expect(fraction < 1)
            } else {
                Issue.record("Combining should not begin when frame selection fails")
            }
        }
    }

    @Test(arguments: [
        (StackMode.mean, StarProtection.Sampling.drizzle2, 2),
        (.drizzleIntegration, .bicubic, 2),
        (.drizzleIntegration, .drizzle3, 3),
    ])
    func drizzleCanExcludeASkyFrameWithoutDroppingItsGround(
        skyMode: StackMode, sampling: StarProtection.Sampling, factor: Int
    ) throws {
        let sky = starField()
        let context = StackPixelCombiner.makeContext()
        let foreground = grayImage(Array(repeating: 0.9, count: 16), width: 4, height: 4)
            .transformed(by: CGAffineTransform(translationX: 70, y: 6))
        let frames = [sky, movedSky(sky), foreground.composited(over: sky)]
        let images = try frames.map { frame in
            StackImage(cgImage: try #require(context.createCGImage(frame, from: sky.extent)))
        }
        let mask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        var protection = StarProtection()
        protection.excludedFrames = [2]
        protection.sampling = sampling
        protection.horizon = .accuracy
        let result = try #require(try stack(images, groundMask: mask, skyMode: skyMode, protection: protection))
        let output = try #require(ciImage(result.image))

        #expect(result.includedFrameCount == 2)
        #expect(output.extent.size == CGSize(width: 128 * factor, height: 128 * factor))
        #expect(rgba(output, at: CGPoint(x: 71 * factor + 1, y: 7 * factor + 1), context: context)[0] > 0.25)
        #expect(rgba(output, at: CGPoint(x: 19 * factor + 1, y: 29 * factor + 1), context: context)[0] > 0.55)
    }

    @Test func standardMaskedDrizzleIncludesFramesAcrossTheOutput() throws {
        let sky = starField()
        let stamp = grayImage(Array(repeating: 0.8, count: 16), width: 4, height: 4)
            .transformed(by: CGAffineTransform(translationX: 100, y: 80))
        let context = StackPixelCombiner.makeContext()
        let frames = [sky, movedSky(stamp.composited(over: sky))]
        let images = try frames.map {
            StackImage(cgImage: try #require(context.createCGImage($0, from: sky.extent)))
        }
        let mask = Array(repeating: UInt8(0), count: 56) + Array(repeating: UInt8(255), count: 8)
        var protection = StarProtection()
        protection.sampling = .drizzle2
        let result = try #require(try stack(images, groundMask: mask, protection: protection))
        let output = try #require(ciImage(result.image))

        #expect(result.includedFrameCount == 2)
        #expect(rgba(output, at: CGPoint(x: 202, y: 162), context: context)[0] > 0.15)
    }

    @Test func drizzlePlacesAHalfPixelShiftOnTheFinerGrid() throws {
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 128)
        let reference = grayImage(Array(repeating: 0.2, count: 128 * 128), width: 128, height: 128)
        let stamp = grayImage([0.8], width: 1, height: 1)
            .transformed(by: CGAffineTransform(translationX: 40, y: 40))
        let moving = stamp.composited(over: reference)
        let matches = stars.map { x, y in
            StarAlignment.Match(
                reference: CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y)),
                moving: CGPoint(x: x, y: y))
        }
        let alignment = try #require(
            StarAlignment.refine(matches, coarse: .identity, extent: bounds, searchRadius: 5))
        let fixed = try #require(
            StackResampler.warp(reference, alignment: nil, extent: bounds, sampling: .drizzle2)
        )
        let shifted = try #require(
            StackResampler.warp(
                moving, alignment: alignment, extent: bounds, sampling: .drizzle2))
        let result = try #require(
            StackPixelCombiner.combine(
                [fixed, shifted], weights: [1, 3], mode: .drizzleIntegration, percentile: 0.5, sigma: 2.5,
                extent: CGRect(x: 80, y: 80, width: 4, height: 1), context: context, fractionalCoverage: true))

        for (x, expected) in zip(80...83, [Float(0.2), 0.65, 0.65, 0.2]) {
            let pixel = rgba(result, at: CGPoint(x: x, y: 80), context: context)
            #expect(abs(pixel[0] - expected) < 0.002)
            #expect(pixel[3] == 1)
        }
    }

    #if STACK_PERFORMANCE_TEST
    @Test(arguments: [false, true])
    func previewsAllOriginalFixturesUsingThePlatformImporter(protectForeground: Bool) async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let images = try (1...5).map { index in
            let url = root.appending(path: "testdata/stack/img\(index).jpg")
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return try #require(StackImage(data: data))
        }
        let mask = protectForeground ? Array(repeating: UInt8(0), count: 48) + Array(repeating: 255, count: 16) : []
        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: mask, brushMaskResolution: 8
        )
        #expect(preview.extent.size == CGSize(width: 7008, height: 4672))
        try #require(preview.estimates.count == 4)
        for (index, estimate) in preview.estimates.enumerated() {
            #expect(estimate != nil, "img\(index + 2) should align; foreground protection: \(protectForeground)")
        }
    }
    #endif

    #if os(macOS)
    #if STACK_PERFORMANCE_TEST
    @Test
    func stacksFullSizeSampleWithForegroundProtection() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let images = try (1...5).map { index in
            let url = root.appending(path: "testdata/stack/img\(index).jpg")
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            return StackImage(cgImage: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        }
        let mask = Array(repeating: UInt8(0), count: 48) + Array(repeating: UInt8(255), count: 16)
        let clock = ContinuousClock()
        let start = clock.now
        let result = try #require(try stack(images, groundMask: mask, policy: .featherBlend, groundMode: .median))
        print("Full-size stack: \(start.duration(to: clock.now))")
        #expect(result.includedFrameCount == 5)
        #expect(result.image.cgImage.width == images[0].cgImage.width)
        #expect(result.image.cgImage.height == images[0].cgImage.height)

        let preview = try await ImageStackProcessor.makeAlignmentPreview(
            from: images, groundBrushMask: mask, brushMaskResolution: 8
        )
        let context = StackPixelCombiner.makeContext()
        let reference = CIImage(cgImage: images[0].cgImage)
        let seeds = try StarDetectProcessor.detectStarsDoG(from: images[0].cgImage, maxDimension: 2048)
            .map { CGPoint(x: CGFloat($0.x), y: reference.extent.height - CGFloat($0.y)) }
            .filter { $0.y > reference.extent.height * 0.3 }
        let anchors = seeds.prefix(80).compactMap { seed in
            StarCentroid.measure(in: reference, near: seed, searchRadius: 5, context: context)
        }
        for (i, optional) in preview.estimates.enumerated() {
            let fit = try #require(optional, "img\(i + 2) should align at original resolution")
            let warped = try #require(fit.warp(CIImage(cgImage: images[i + 1].cgImage), to: reference.extent))
            let errors = anchors.compactMap { before -> Double? in
                guard
                    !fit.matches.contains(where: { hypot(before.x - $0.reference.x, before.y - $0.reference.y) < 25 }),
                    let after = StarCentroid.measure(in: warped, near: before, searchRadius: 5, context: context)
                else { return nil }
                return hypot(before.x - after.x, before.y - after.y)
            }.sorted()
            try #require(errors.count >= 25)
            let p90 = errors[Int(ceil(0.9 * Double(errors.count))) - 1]
            print("Full-size img\(i + 2): held-out \(errors.count) stars, raw-pixel P90 \(p90)")
            #expect(p90 <= 1)
        }

        let output = CIImage(cgImage: result.image.cgImage)
        let widthRatios = anchors.compactMap { center -> Double? in
            guard let referenceWidth = starRMSRadius(reference, at: center, context: context),
                let stackedWidth = starRMSRadius(output, at: center, context: context)
            else { return nil }
            return stackedWidth / referenceWidth
        }.sorted()
        try #require(widthRatios.count >= 25)
        let widthP90 = widthRatios[Int(ceil(0.9 * Double(widthRatios.count))) - 1]
        print("Full-size stack/reference star RMS radius ratio: P90 \(widthP90)")
        #expect(widthP90 <= 1.2)
    }

    private func starRMSRadius(_ image: CIImage, at center: CGPoint, context: CIContext) -> Double? {
        let side = 24
        let x = floor(center.x) - 12
        let y = floor(center.y) - 12
        let bounds = CGRect(x: x, y: y, width: 24, height: 24)
        let row = side * 4
        var rgba = [Float](repeating: 0, count: row * side)
        context.render(
            image, toBitmap: &rgba, rowBytes: row * MemoryLayout<Float>.stride, bounds: bounds,
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        let values = stride(from: 0, to: rgba.count, by: 4).map {
            (rgba[$0] + rgba[$0 + 1] + rgba[$0 + 2]) / 3
        }
        let border = values.indices.filter {
            $0 % side == 0 || $0 % side == side - 1 || $0 / side == 0 || $0 / side == side - 1
        }.map { values[$0] }.sorted()
        let background = border[border.count / 2]
        let peak = (values.max() ?? background) - background
        guard peak > 0.01 else { return nil }
        var sum = 0.0
        var moment = 0.0
        for (index, value) in values.enumerated() {
            let dx = bounds.minX + Double(index % side) + 0.5 - center.x
            let dy = bounds.maxY - Double(index / side) - 0.5 - center.y
            let r2 = dx * dx + dy * dy
            guard r2 <= 100 else { continue }
            let weight = Double(max(0, value - background - 0.1 * peak))
            moment += weight * r2
            sum += weight
        }
        guard sum > 0, moment > 0 else { return nil }
        return sqrt(moment / sum)
    }
    #endif

    @Test func stacksTheRepositorySampleSequence() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appending(path: "testdata/stack")
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
            ] as [CFString: Any]
        let images = try (1...5).map { index in
            let url = folder.appending(path: "img\(index).jpg")
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "Cannot load img\(index).jpg")
            let thumbnail = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
            return StackImage(cgImage: thumbnail)
        }
        let result = try #require(try stack(images, groundMask: []))
        #expect(result.includedFrameCount >= 4)
        #expect(result.image.cgImage.width == images[0].cgImage.width)
        #expect(result.image.cgImage.height == images[0].cgImage.height)
    }

    @Test(arguments: zip([StackMode.mean, .drizzleIntegration], [1, 2]))
    func estimatesPSFThenStacksTheRepositorySampleSequence(mode: StackMode, scale: Int) async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appending(path: "testdata/stack")
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
            ] as [CFString: Any]
        let images = try (1...2).map { index in
            let source = try #require(
                CGImageSourceCreateWithURL(folder.appending(path: "img\(index).jpg") as CFURL, nil))
            let thumbnail = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
            return StackImage(cgImage: thumbnail)
        }
        let detected = try ImageStackProcessor.detectStarsDoG(from: images[0], maxDimension: 1024)
        let positions = detected.sorted { $0.brightness > $1.brightness }.prefix(100).map {
            CGPoint(x: CGFloat($0.x) / images[0].size.width, y: CGFloat($0.y) / images[0].size.height)
        }
        try #require(!positions.isEmpty)
        let estimates = try await StarPSF.estimate(image: images[0], positions: positions, model: .gaussian)
        try #require(!estimates.isEmpty)
        let (updates, continuation) = AsyncStream<ImageStackProcessor.Progress>.makeStream()
        let result = try #require(
            try stack(images, groundMask: [], skyMode: mode, progress: { continuation.yield($0) }))
        continuation.finish()
        var progress: [ImageStackProcessor.Progress] = []
        for await update in updates { progress.append(update) }
        if case .aligning(let fraction) = progress.first {
            #expect(fraction == 0)
        } else {
            Issue.record("Alignment should be reported first")
        }
        let combined = progress.compactMap { update -> Double? in
            guard case .combining(let fraction, let count) = update else { return nil }
            #expect(count == result.includedFrameCount)
            return fraction
        }
        #expect(combined.first == 0)
        #expect(combined == combined.sorted())
        #expect(combined.last == 1)
        #expect(result.includedFrameCount >= 2)
        #expect(result.image.cgImage.width == images[0].cgImage.width * scale)
        #expect(result.image.cgImage.height == images[0].cgImage.height * scale)
    }
    #endif

    private func starField(gradient: Float = 0, including includedStars: [(Int, Int)]? = nil) -> CIImage {
        let side = 128
        let pointSources = includedStars ?? stars
        let values = (0..<(side * side)).map { index -> Float in
            let x = index % side
            let y = side - 1 - index / side
            return 0.05 + Float(y) * gradient
                + pointSources.reduce(Float.zero) { result, star in
                    let dx = x - star.0
                    let dy = y - star.1
                    return result + 0.8 * exp(-Float(dx * dx + dy * dy) / 5)
                }
        }
        return grayImage(values, width: side, height: side)
    }

    private func movedSky(_ image: CIImage, scale: CGFloat = 1) -> CIImage {
        image.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale).rotated(by: 0.06)
                .concatenating(CGAffineTransform(translationX: 5, y: -8))
        ).cropped(to: image.extent)
    }

    private func stack(
        _ images: [StackImage], groundMask: [UInt8], policy: BlendPolicy = .hardMask,
        skyMode: StackMode = .mean, groundMode: StackMode = .mean,
        protection: StarProtection = StarProtection(),
        progress: @Sendable (ImageStackProcessor.Progress) -> Void = { _ in }
    ) throws -> (image: StackImage, linearImage: LinearStackImage, includedFrameCount: Int)? {
        try ImageStackProcessor.buildStackedImage(
            from: images, skyMode: skyMode, groundMode: groundMode, blendPolicy: policy, percentile: 0.75,
            sigmaClipSigma: 2.5, weightedStarBoost: 1, featherRadius: 0.02, exposureCompensation: 0,
            preserveForeground: !groundMask.isEmpty, detectedStars: [],
            groundBrushMask: groundMask, brushMaskResolution: 8, starProtection: protection, progress: progress
        )
    }

    private func ciImage(_ image: StackImage) -> CIImage? {
        #if os(macOS)
        CIImage(cgImage: image.cgImage)
        #else
        image.cgImage.map { CIImage(cgImage: $0) }
        #endif
    }
}
