import CoreImage
import Testing

@testable import Astrux

struct StretchTransformTests {
    private let luma = StackPixelCombiner.luma

    // MARK: - MTF (Siril mtf.c)

    @Test func mtfIsIdentityAtDefaults() {
        #expect(StretchTransform.mtf(0.3, midtones: 0.5, blackPoint: 0, whitePoint: 1) == 0.3)
        #expect(StretchTransform.mtf(0.25, midtones: 0.5, blackPoint: 0, whitePoint: 1) == 0.25)
    }

    @Test func mtfClampsInputRangeToEndpoints() {
        #expect(StretchTransform.mtf(-0.5, midtones: 0.25, blackPoint: 0, whitePoint: 1) == 0)
        #expect(StretchTransform.mtf(0, midtones: 0.25, blackPoint: 0, whitePoint: 1) == 0)
        #expect(StretchTransform.mtf(1, midtones: 0.25, blackPoint: 0, whitePoint: 1) == 1)
        #expect(StretchTransform.mtf(2, midtones: 0.25, blackPoint: 0, whitePoint: 1) == 1)
        #expect(StretchTransform.mtf(0.5, midtones: 0.25, blackPoint: 0.5, whitePoint: 1) == 0)
        #expect(StretchTransform.mtf(0.4, midtones: 0.25, blackPoint: 0, whitePoint: 0.4) == 1)
    }

    @Test func mtfMatchesSirilFormula() {
        // f(n) = (m - 1) * n / ((2m - 1) * n - m) evaluated in Double precision; the
        // implementation computes in Float, so compare with a tolerance.
        func siril(_ n: Double, midtones m: Double) -> Double {
            let value = (m - 1) * n / ((2 * m - 1) * n - m)
            return min(1, max(0, value))
        }
        for midtones: Double in [0.1, 0.25, 0.7, 0.9] {
            for n: Float in [0.05, 0.2, 0.5, 0.8, 0.95] {
                #expect(
                    abs(
                        Double(
                            StretchTransform.mtf(
                                n, midtones: Float(midtones), blackPoint: 0, whitePoint: 1)
                        ) - siril(Double(n), midtones: midtones)) < 1e-5)
            }
        }
    }

    @Test func mtfLiftsShadowsForSmallMidtones() {
        let lifted = StretchTransform.mtf(0.05, midtones: 0.2, blackPoint: 0, whitePoint: 1)
        #expect(lifted > 0.05)
        #expect(lifted < 0.5)
    }

    // MARK: - Asinh stretch

    @Test func asinhMapsUnitRangeAndPreservesEndpoints() {
        #expect(StretchTransform.asinhStretch(0, stretchFactor: 10, blackPoint: 0) == 0)
        #expect(StretchTransform.asinhStretch(1, stretchFactor: 10, blackPoint: 0) == 1)
        #expect(StretchTransform.asinhStretch(1, stretchFactor: 10, blackPoint: 0.5) == 1)
        #expect(StretchTransform.asinhStretch(0, stretchFactor: 10, blackPoint: 0.5) == 0)
        #expect(StretchTransform.asinhStretch(-1, stretchFactor: 10, blackPoint: 0).isFinite)
    }

    @Test func asinhUsesBlackPointPreNormalization() {
        // With blackPoint 0.5 the halfway input maps to 0 before the stretch.
        #expect(StretchTransform.asinhStretch(0.5, stretchFactor: 10, blackPoint: 0.5) == 0)
        // f(x) = asinh(k * n) / asinh(k) for n = (x - b) / (1 - b).
        let x: Float = 0.75
        let blackPoint: Float = 0.5
        let factor: Float = 10
        let normalized = (x - blackPoint) / (1 - blackPoint)
        let expected = asinh(factor * normalized) / asinh(factor)
        #expect(StretchTransform.asinhStretch(x, stretchFactor: factor, blackPoint: blackPoint) == expected)
    }

    @Test func asinhRGBPreservesChannelRatios() {
        // A 1:2:3 channel mix keeps its ratios because the scale factor is derived
        // from the shared luminance.
        let input = (Float(0.02), Float(0.04), Float(0.06))
        let output = StretchTransform.asinhStretchRGB(
            input.0, input.1, input.2, stretchFactor: 10, blackPoint: 0, luma: luma)
        let inRatio = input.1 / input.0
        let outRatio = output.1 / output.0
        #expect(abs(outRatio - inRatio) < 1e-4)
        #expect(abs(output.2 / output.0 - input.2 / input.0) < 1e-4)
    }

    @Test func asinhRGBRescalesToKeepHueWhenClipping() {
        // Very bright star channels exceed 1 after the stretch; RESCALE divides all
        // channels by the maximum so the hue survives the 0...1 clamp.
        let output = StretchTransform.asinhStretchRGB(
            2, 4, 0.5, stretchFactor: 10, blackPoint: 0, luma: luma)
        #expect(output.0 <= 1 && output.1 == 1 && output.2 <= 1)
        #expect(abs(output.0 - 0.5) < 1e-4)
    }

    // MARK: - Histogram stretch

    @Test func histogramStretchRemapsRangeLinearly() {
        #expect(StretchTransform.histogramStretch(0.25, blackPoint: 0.25, whitePoint: 0.75, gamma: 1) == 0)
        #expect(StretchTransform.histogramStretch(0.75, blackPoint: 0.25, whitePoint: 0.75, gamma: 1) == 1)
        #expect(StretchTransform.histogramStretch(0.5, blackPoint: 0.25, whitePoint: 0.75, gamma: 1) == 0.5)
        #expect(StretchTransform.histogramStretch(0, blackPoint: 0.25, whitePoint: 0.75, gamma: 1) == 0)
        #expect(StretchTransform.histogramStretch(1, blackPoint: 0.25, whitePoint: 0.75, gamma: 1) == 1)
    }

    @Test func histogramStretchAppliesGamma() {
        // g(n) = n^(1/gamma): gamma > 1 lifts midtones, gamma < 1 deepens them.
        let lifted = StretchTransform.histogramStretch(0.25, blackPoint: 0, whitePoint: 1, gamma: 2)
        let deepened = StretchTransform.histogramStretch(0.25, blackPoint: 0, whitePoint: 1, gamma: 0.5)
        #expect(lifted == 0.5)
        #expect(deepened == 0.0625)
        #expect(StretchTransform.histogramStretch(0.5, blackPoint: 0, whitePoint: 1, gamma: 0) == 0.5)
    }

    // MARK: - CLAHE

    @Test func claheWithZeroStrengthLeavesPixelsUnchanged() {
        var pixels: [Float] = []
        for y in 0..<8 {
            for x in 0..<8 {
                let value = Float(y * 8 + x) / 64
                pixels += [value * 0.5, value * 0.5, value * 0.5, 1]
            }
        }
        var output = pixels
        StretchTransform.applyCLAHE(&output, side: 8, tileCount: 2, clipLimit: 3, strength: 0, luma: luma)
        #expect(output == pixels)
    }

    @Test func claheKeepsOutputFiniteAndScaledWithStrength() {
        var pixels: [Float] = []
        for y in 0..<16 {
            for x in 0..<16 {
                // A gradient with a bright patch so equalization has something to move.
                let value = x < 8 ? Float(y) / 32 : Float(y) / 32 + 0.5
                pixels += [value * 0.3, value * 0.3, value * 0.3, 1]
            }
        }
        var weak = pixels
        var strong = pixels
        StretchTransform.applyCLAHE(&weak, side: 16, tileCount: 4, clipLimit: 3, strength: 0.25, luma: luma)
        StretchTransform.applyCLAHE(&strong, side: 16, tileCount: 4, clipLimit: 3, strength: 0.75, luma: luma)
        for i in 0..<pixels.count {
            #expect(weak[i].isFinite && strong[i].isFinite)
            let delta = abs(strong[i] - pixels[i])
            #expect(delta >= abs(weak[i] - pixels[i]) - 1e-5)
        }
    }

    @Test func claheAppliesLuminanceDeltaEvenlyToChannels() {
        var pixels: [Float] = []
        for y in 0..<8 {
            for x in 0..<8 {
                pixels += [0.1, 0.2, 0.3, 1]
            }
        }
        var output = pixels
        StretchTransform.applyCLAHE(&output, side: 8, tileCount: 2, clipLimit: 3, strength: 1, luma: luma)
        for i in stride(from: 0, to: output.count, by: 4) {
            let channelDelta = output[i + 1] - output[i]
            #expect(abs(channelDelta - (0.2 - 0.1)) < 1e-4)
            #expect(abs(output[i + 2] - output[i] - 0.2) < 1e-4)
        }
    }

    // MARK: - Luminance sampling

    @Test func luminanceSamplesUnpremultipliesByAlpha() {
        // Premultiplied pixels: RGB already carries alpha, so divide it back out.
        // Storing RGB 0.5/1.0/0.25 at alpha 0.5 would overbrighten by 2x if the
        // implementation forgot to divide.
        let pixels: [Float] = [0.25, 0.5, 0.125, 0.5]
        let samples = StretchTransform.luminanceSamples(pixels, width: 1, height: 1, luma: luma)
        #expect(samples.count == 1)
        let expected = 0.5 * luma.x + 1.0 * luma.y + 0.25 * luma.z
        #expect(abs(samples[0] - expected) < 1e-5)
    }

    @Test func luminanceSamplesSkipsTransparentPixelsAndLimitsCount() {
        var pixels: [Float] = []
        pixels += [0, 0, 0, 0]
        for _ in 0..<10 {
            pixels += [0.4, 0.4, 0.4, 1]
        }
        let samples = StretchTransform.luminanceSamples(pixels, width: 11, height: 1, luma: luma)
        #expect(samples.count == 10)
        #expect(samples.allSatisfy { abs($0 - 0.4) < 1e-5 })
    }

    @Test func luminanceSamplesReturnsEmptyForInvalidBuffer() {
        #expect(StretchTransform.luminanceSamples([], width: 2, height: 2, luma: luma).isEmpty)
        #expect(
            StretchTransform.luminanceSamples(
                [0, 0, 0, 1, 0, 0, 0, 1], width: 2, height: 2, luma: luma
            ).isEmpty)
    }

    // MARK: - Auto stretch estimation

    @Test func autoStretchFallbackForTooFewSamples() {
        let parameters = StretchTransform.autoStretchParameters(samples: [0.1, 0.2, 0.3])
        #expect(parameters == StretchTransform.AutoStretchParameters())
    }

    @Test func autoStretchSolvesMidtonesToTargetMedian() {
        // Background near 0.01 with tight noise: after stretching, the median should
        // land on the requested target.
        var samples: [Float] = (0..<400).map { _ in Float.random(in: 0.005...0.015) }
        samples += (0..<20).map { _ in Float.random(in: 0.1...0.5) }
        let parameters = StretchTransform.autoStretchParameters(samples: samples, targetMedian: 0.25)
        let stretched = StretchTransform.mtf(
            samples.sorted()[samples.count / 2], midtones: parameters.midtones,
            blackPoint: parameters.blackPoint, whitePoint: parameters.whitePoint)
        #expect(abs(stretched - 0.25) < 0.02)
        #expect(parameters.blackPoint < samples.sorted()[samples.count / 2])
        #expect(parameters.whitePoint == 1)
    }

    @Test func estimatedParametersCarriesTargetMedianAndAutoMethod() {
        var samples: [Float] = (0..<100).map { _ in Float.random(in: 0.008...0.012) }
        samples += (0..<20).map { _ in Float.random(in: 0.2...0.6) }
        let parameters = StretchTransform.Parameters.estimated(from: samples, targetMedian: 0.3)
        #expect(parameters.method == .autoMTF)
        #expect(parameters.autoTargetMedian == 0.3)
        #expect(parameters.midtones > 0.0001 && parameters.midtones < 0.9999)
        #expect(parameters.resolvedMethod == .manualMTF)
    }

    // MARK: - Processor memory guard

    @Test func processorRequiresHeadroomForOutput() {
        let bytes = 4_096 * 4_096 * 4
        let oneGiB: UInt64 = 1024 * 1024 * 1024
        #expect(StretchProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: false, availableBytes: oneGiB))
        #expect(StretchProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: true, availableBytes: oneGiB))
        let tight: UInt64 = 256 * 1024 * 1024
        #expect(!StretchProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: false, availableBytes: tight))
    }

    // MARK: - End-to-end application

    @MainActor
    @Test func applyProducesUprightEightBitResultAndKeepsSource() async throws {
        let extent = CGRect(x: 0, y: 0, width: 16, height: 16)
        // A faint linear source: uniform 0.01 gray.
        let image = CIImage(color: CIColor(red: 0.01, green: 0.01, blue: 0.01)).cropped(to: extent)
        let context = CIContext()
        let cg = try #require(context.createCGImage(image, from: extent))
        let source = StackImage(cgImage: cg)
        var parameters = StretchTransform.Parameters()
        parameters.method = .manualMTF
        parameters.midtones = 0.08

        let output = try await StretchProcessor.apply(parameters, to: source)
        let outCG = try #require(output.cgImage)
        #expect(outCG.width == 16)
        #expect(outCG.height == 16)
        #expect(outCG.bitsPerComponent == 8)

        // The lifted result must be visibly brighter than the linear input.
        var average = 0.0
        let rgba = try #require(outCG.dataProvider?.data as Data?)
        var bitmap = [UInt8](repeating: 0, count: rgba.count)
        _ = bitmap.withUnsafeMutableBytes { rgba.copyBytes(to: $0) }
        for byte in bitmap { average += Double(byte) }
        average /= Double(max(1, bitmap.count))
        #expect(average > 64)
        #expect(average < 255)
    }

    @MainActor
    @Test func applyRasterizesNonIntegralExtentToIntegralResult() async throws {
        let extent = CGRect(x: 0, y: 0, width: 4.5, height: 4.5)
        let image = CIImage(color: .black).cropped(to: extent)
        #if os(macOS)
        // StackImage wraps a CGImage on macOS and CGImage pixel dimensions are always
        // integral, so a non-integral extent cannot reach apply(). Rasterizing the
        // fractional extent must yield an integral 5x5 bitmap instead.
        let cg = try #require(CIContext().createCGImage(image, from: extent))
        let stack = StackImage(cgImage: cg)
        #else
        // UIImage rasterizes CIImage-backed content on demand, so .cgImage is non-nil
        // even for a fractional-extent source and the extent is integral by the time
        // the image reaches apply().
        let stack = StackImage(ciImage: image)
        #endif
        let result = try await StretchProcessor.apply(StretchTransform.Parameters(), to: stack)
        #expect(result.size == CGSize(width: 5, height: 5))
    }

    // MARK: - Preview rendering (Display Stretch)

    private func makeSource(
        red: Double, green: Double, blue: Double, width: Int, height: Int
    ) throws -> StackImage {
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let image = CIImage(color: CIColor(red: red, green: green, blue: blue)).cropped(to: extent)
        let cg = try #require(CIContext().createCGImage(image, from: extent))
        return StackImage(cgImage: cg)
    }

    @MainActor
    @Test func renderPreviewLiftsFaintSourceWithBlackPoint() async throws {
        // A faint linear source: uniform 0.01 gray. A black point of 0.05 must clamp
        // it to black instead of leaving the linear value untouched.
        let source = try makeSource(red: 0.01, green: 0.01, blue: 0.01, width: 16, height: 16)
        var parameters = StretchTransform.Parameters()
        parameters.method = .manualMTF
        parameters.midtones = 0.2
        parameters.blackPoint = 0.05

        let preview = try await StretchProcessor.renderPreview(parameters, to: source)
        let cg = try #require(preview.cgImage)
        #expect(cg.width == 16)
        #expect(cg.height == 16)
        #expect(cg.bitsPerComponent == 8)

        var average = 0.0
        let rgba = try #require(cg.dataProvider?.data as Data?)
        var bitmap = [UInt8](repeating: 0, count: rgba.count)
        _ = bitmap.withUnsafeMutableBytes { rgba.copyBytes(to: $0) }
        // Skip the alpha channel: opaque previews contribute 255 per pixel.
        for byte in stride(from: 0, to: bitmap.count, by: 4) {
            average += Double(bitmap[byte]) + Double(bitmap[byte + 1]) + Double(bitmap[byte + 2])
        }
        average /= Double(max(1, bitmap.count / 4 * 3))
        #expect(average == 0)
    }

    @MainActor
    @Test func renderPreviewAutoMTFResolvesWithoutThrowing() async throws {
        let source = try makeSource(red: 0.02, green: 0.02, blue: 0.02, width: 32, height: 32)
        let preview = try await StretchProcessor.renderPreview(
            StretchTransform.Parameters(), to: source)
        let cg = try #require(preview.cgImage)
        #expect(cg.width == 32)
        #expect(cg.height == 32)
    }

    @MainActor
    @Test func renderPreviewDownscalesLargeSourceToMaxDimension() async throws {
        let source = try makeSource(red: 0.01, green: 0.01, blue: 0.01, width: 2000, height: 1000)
        let preview = try await StretchProcessor.renderPreview(
            StretchTransform.Parameters(), to: source)
        let cg = try #require(preview.cgImage)
        #expect(cg.width <= 1400)
        #expect(cg.height <= 1400)
        #expect(max(cg.width, cg.height) == 1400)
    }

    @MainActor
    @Test func renderPreviewHonorsCancellation() async throws {
        let source = try makeSource(red: 0.01, green: 0.01, blue: 0.01, width: 64, height: 64)
        let task = Task.detached {
            try await StretchProcessor.renderPreview(
                StretchTransform.Parameters(), to: source)
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }
    }
}
