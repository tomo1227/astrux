import CoreImage
import Foundation
import Testing

@testable import Astrux

@MainActor
struct StackRejectionTests {
    struct Limit: Sendable {
        let mode: StackMode
        /// The shared sigma factor, or the factor of Linear Fit Clipping.
        let sigma: Double
        /// The fewest photos that remove one outlier and two outliers.
        let one: Int
        let two: Int
    }

    nonisolated private static let outlier = 80.0

    // Measured with +80 sigma outliers in docs/audit2/verification/results/a24_after.txt and stack_blind.txt.
    nonisolated private static let limits = [
        Limit(mode: .sigmaClipMean, sigma: 2.5, one: 7, two: 12),
        Limit(mode: .sigmaClipMean, sigma: 3, one: 10, two: 18),
        Limit(mode: .kappaSigmaClipping, sigma: 2.5, one: 9, two: 16),
        Limit(mode: .kappaSigmaClipping, sigma: 3, one: 11, two: 21),
        Limit(mode: .medianSigmaClipMean, sigma: 2.5, one: 7, two: 12),
        Limit(mode: .medianSigmaClipMean, sigma: 3, one: 10, two: 18),
        Limit(mode: .linearFitClipMean, sigma: 2.5, one: 8, two: 15),
        Limit(mode: .linearFitClipMean, sigma: 3, one: 9, two: 18),
        Limit(mode: .linearFitClipMean, sigma: 5, one: 14, two: 28),
        Limit(mode: .winsorizedSigmaClipMean, sigma: 2.5, one: 4, two: 5),
        Limit(mode: .winsorizedSigmaClipMean, sigma: 3, one: 4, two: 6),
        Limit(mode: .madClipMean, sigma: 2.5, one: 3, two: 5),
        Limit(mode: .madClipMean, sigma: 3, one: 3, two: 5),
        Limit(mode: .generalizedESDMean, sigma: 2.5, one: 5, two: 10),
    ]

    @Test(arguments: limits)
    func removesOutliersOnlyFromTheMeasuredPhotoCount(limit: Limit) throws {
        let context = StackPixelCombiner.makeContext()
        for (outliers, minimum) in [(1, limit.one), (2, limit.two)] {
            for count in (outliers + 2)...max(21, minimum) {
                let remaining = try remainingOutlier(
                    limit.mode, count: count, outliers: outliers, sigma: limit.sigma, context: context)
                if count >= minimum {
                    #expect(remaining < 0.02, "\(limit.mode) N=\(count) outliers=\(outliers)")
                } else if count < minimum - 2 {
                    // Just below the limit only some of the noise patterns are cleaned.
                    #expect(remaining > 0.5, "\(limit.mode) N=\(count) outliers=\(outliers)")
                }
            }
        }
    }

    @Test(arguments: limits)
    func guideAgreesWithTheMeasuredLimit(limit: Limit) throws {
        let minimum = try #require(
            StackRejectionGuide.minimumFrameCount(
                limit.mode, sigma: limit.sigma,
                rejection: StackRejectionParameters(linearFitFactor: limit.sigma)))
        #expect((limit.one - 1...limit.one).contains(minimum), "\(limit.mode) k=\(limit.sigma): \(minimum)")
    }

    @Test func sigmaMethodsShareOneDefinitionOfTheDeviation() {
        // Both reject around the median, so the same factor must need the same number of photos.
        for sigma in stride(from: 1.6, through: 4, by: 0.2) {
            let counts = [StackMode.sigmaClipMean, .medianSigmaClipMean].map {
                StackRejectionGuide.minimumFrameCount($0, sigma: sigma, rejection: .init())
            }
            #expect(counts[0] == counts[1], "k=\(sigma): \(counts)")
        }
    }

    @Test func warnsOnlyWhenTheMethodCannotWorkAndNamesOnesThatCan() throws {
        let warning = try #require(
            StackRejectionGuide.warning(for: .kappaSigmaClipping, frameCount: 6, sigma: 2.5, rejection: .init()))
        #expect(warning.contains("9枚以上"))
        #expect(warning.contains(StackMode.madClipMean.displayName))
        #expect(warning.contains(StackMode.winsorizedSigmaClipMean.displayName))
        #expect(
            StackRejectionGuide.warning(for: .kappaSigmaClipping, frameCount: 9, sigma: 2.5, rejection: .init()) == nil)
        #expect(StackRejectionGuide.warning(for: .mean, frameCount: 3, sigma: 2.5, rejection: .init()) == nil)
        let twoPhotos = try #require(
            StackRejectionGuide.warning(for: .madClipMean, frameCount: 2, sigma: 2.5, rejection: .init()))
        #expect(!twoPhotos.contains(StackMode.winsorizedSigmaClipMean.displayName))
    }

    @Test(arguments: [StackMode.minHorizonNoise, .maxHorizonAccuracy, .percentileClipMean])
    func trimmingDoesNotDarkenANoisyBackground(mode: StackMode) throws {
        for count in [5, 10, 20] {
            let bias = try meanOffset(
                mode, count: count, outliers: 0, sigma: 2.5, context: StackPixelCombiner.makeContext())
            #expect(abs(bias) < 0.03, "N=\(count): \(bias) sigma")
        }
    }

    @Test(arguments: [StackMode.madClipMean, .winsorizedSigmaClipMean], [0.0004, 0.0008])
    func keepsNeighboringTonesOfEightBitPhotos(mode: StackMode, deviation: Double) throws {
        func encode(_ value: Double) -> Double { 1.055 * pow(value, 1 / 2.4) - 0.055 }
        func decode(_ value: Double) -> Double { pow((value + 0.055) / 1.055, 2.4) }
        var random = SeededNoise(seed: 23)
        var scratch = [Float](repeating: 0, count: 20)
        func combine(_ values: [Float], step: Double) -> Double {
            let sorted = values.sorted()
            return Double(
                mode == .madClipMean
                    ? StackRejection.madMean(sorted[...], k: 2.5, encodedStep: step, scratch: &scratch)
                    : StackRejection.winsorizedMean(sorted[...], k: 2.5, encodedStep: step))
        }
        var errors = (mean: 0.0, limited: 0.0, plain: 0.0)
        var largestShift = 0.0
        for index in 0..<3000 {
            // The true level drifts across several tones, as it does in a sky gradient.
            let level = 0.02 + 0.002 * Double(index) / 3000
            var values = (0..<20).map { _ in
                Float(decode((encode(level + deviation * random.next()) * 255).rounded() / 255))
            }
            errors.mean += pow(values.reduce(0) { $0 + Double($1) } / 20 - level, 2)
            errors.limited += pow(combine(values, step: 1 / 255) - level, 2)
            errors.plain += pow(combine(values, step: 0) - level, 2)
            values[0] = 0.1
            largestShift = max(largestShift, abs(combine(values, step: 1 / 255) - level))
        }
        #expect((errors.limited / errors.mean).squareRoot() < 1.25)
        #expect((errors.plain / errors.mean).squareRoot() > 1.2)
        // The outlier would shift the result by 0.004.
        #expect(largestShift < 0.002, "\(largestShift)")
    }

    @Test func linearFitClippingKeepsMostCleanSamples() throws {
        // The default factor must not follow the shared sigma factor.
        #expect(StackRejectionParameters().linearFitFactor == 5)
        #expect(!StackMode.linearFitClipMean.usesSigmaClipping)
        var random = SeededNoise(seed: 5)
        var scratch = [Float](repeating: 0, count: 50)
        func variance(factor: Double) -> Double {
            let means = (0..<4000).map { _ -> Double in
                let sorted = (0..<50).map { _ in Float(random.next()) }.sorted()
                return Double(StackRejection.linearFitMean(sorted[...], k: factor, scratch: &scratch))
            }
            return means.reduce(0) { $0 + $1 * $1 } / Double(means.count)
        }
        #expect(1 / (50 * variance(factor: StackRejectionParameters().linearFitFactor)) > 0.8)
        #expect(1 / (50 * variance(factor: 2.5)) < 0.6)
    }

    @Test func percentileClippingUsesTheSelectedWidth() throws {
        let context = StackPixelCombiner.makeContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        // More than 16 photos use a different code path.
        for copies in [1, 5] {
            let values = [Float](repeating: 0.2, count: 3 * copies) + Array(repeating: 0.26, count: copies)
            let frames = values.map { value in
                CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: bounds).applyingFilter(
                    "CIColorMatrix",
                    parameters: ["inputBiasVector": CIVector(x: CGFloat(value), y: CGFloat(value), z: CGFloat(value))])
            }
            for (width, expected) in [(0.2, Float(0.2)), (0.4, 0.215)] {
                var rejection = StackRejectionParameters()
                rejection.percentileClipWidth = width
                let result = try #require(
                    StackPixelCombiner.combine(
                        frames, weights: Array(repeating: 1, count: frames.count), mode: .percentileClipMean,
                        percentile: 0.5, sigma: 2.5, rejection: rejection, extent: bounds, context: context))
                var pixel = [Float](repeating: 0, count: 4)
                context.render(
                    result, toBitmap: &pixel, rowBytes: 16, bounds: bounds, format: .RGBAf,
                    colorSpace: StackPixelCombiner.colorSpace)
                #expect(abs(pixel[0] - expected) < 0.001, "width \(width), \(frames.count) photos")
            }
        }
    }

    /// The outliers' share of the result, relative to a plain mean (1 means nothing was removed).
    private func remainingOutlier(_ mode: StackMode, count: Int, outliers: Int, sigma: Double, context: CIContext)
        throws -> Double
    {
        let offset = try meanOffset(mode, count: count, outliers: outliers, sigma: sigma, context: context)
        return offset / (Self.outlier * Double(outliers) / Double(count))
    }

    /// The error of the combined background, in units of one photo's noise.
    private func meanOffset(
        _ mode: StackMode, count: Int, outliers: Int, sigma: Double, context: CIContext
    ) throws -> Double {
        let side = outliers == 0 ? 48 : 12
        let noise = 0.005
        var random = SeededNoise(seed: UInt64(count * 10 + outliers))
        let frames = (0..<count).map { frame -> CIImage in
            let pixels = (0..<(side * side)).flatMap { _ -> [Float] in
                let level = frame < outliers ? 0.1 + Self.outlier * noise : 0.1
                return (0..<3).map { _ in Float(level + noise * random.next()) } + [1]
            }
            return CIImage(
                bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
                size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let result = try #require(
            StackPixelCombiner.combine(
                frames, weights: Array(repeating: 1, count: count), mode: mode, percentile: 0.5, sigma: sigma,
                rejection: StackRejectionParameters(linearFitFactor: sigma), extent: bounds, context: context))
        var output = [Float](repeating: 0, count: side * side * 4)
        context.render(
            result, toBitmap: &output, rowBytes: side * 16, bounds: bounds, format: .RGBAf,
            colorSpace: StackPixelCombiner.colorSpace)
        let values = output.indices.filter { $0 % 4 != 3 }.map { Double(output[$0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean - 0.1) / noise
    }
}

/// Repeatable Gaussian noise with a deviation of 1.
struct SeededNoise {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> Double {
        let radius = (-2 * log(1 - uniform())).squareRoot()
        return radius * cos(2 * .pi * uniform())
    }

    /// SplitMix64, scaled to 0..<1.
    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((value ^ (value >> 31)) >> 11) / Double(UInt64(1) << 53)
    }
}
