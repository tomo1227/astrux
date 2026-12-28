import CoreImage
import Foundation

#if !os(macOS)
import UIKit
#endif

nonisolated enum StretchMethod: String, CaseIterable, Codable, Identifiable {
    case mtf
    case asinh
    case histogram
    case localContrast
    case blanshanLinked
    case blanshanUnlinked

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mtf: "MTF"
        case .asinh: "Asinh"
        case .histogram: "Histogram"
        case .localContrast: "Local Contrast"
        case .blanshanLinked: "Blanshan Linked"
        case .blanshanUnlinked: "Blanshan Unlinked"
        }
    }
}

nonisolated struct StretchParameters: Codable, Equatable, Sendable {
    var midtones: Double = 0.25
    var asinhStrength: Double = 10
    var blackPoint: Double = 0.001
    var whitePoint: Double = 0.999
    var localContrastAmount: Double = 0.6
    var localContrastRadius: Double = 4
    var blanshanTargetBackground: Double = 0.2
    var blanshanCurve: Double = 1
    var blanshanClip: Double = 2.8
}

nonisolated extension StretchParameters {
    /// The background target as the sRGB value seen on screen and in exported files.
    ///
    /// Stretched pixels are still linear light, and `blanshanTargetBackground` is a level of that light.
    /// The display encoding brightens it: a linear 0.2 appears as 0.48.
    var blanshanDisplayBackground: Double {
        get {
            let linear = min(max(blanshanTargetBackground, 0), 1)
            return linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        }
        set {
            let encoded = min(max(newValue, 0), 1)
            blanshanTargetBackground = encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case midtones
        case asinhStrength
        case blackPoint
        case whitePoint
        case localContrastAmount
        case localContrastRadius
        case blanshanTargetBackground
        case blanshanCurve
        case blanshanClip
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        midtones = try container.decodeIfPresent(Double.self, forKey: .midtones) ?? 0.25
        asinhStrength = try container.decodeIfPresent(Double.self, forKey: .asinhStrength) ?? 10
        blackPoint = try container.decodeIfPresent(Double.self, forKey: .blackPoint) ?? 0.001
        whitePoint = try container.decodeIfPresent(Double.self, forKey: .whitePoint) ?? 0.999
        localContrastAmount = try container.decodeIfPresent(Double.self, forKey: .localContrastAmount) ?? 0.6
        localContrastRadius = try container.decodeIfPresent(Double.self, forKey: .localContrastRadius) ?? 4
        blanshanTargetBackground =
            try container.decodeIfPresent(Double.self, forKey: .blanshanTargetBackground) ?? 0.2
        blanshanCurve = try container.decodeIfPresent(Double.self, forKey: .blanshanCurve) ?? 1
        blanshanClip = try container.decodeIfPresent(Double.self, forKey: .blanshanClip) ?? 2.8
    }
}

nonisolated enum ImageStretchProcessor {
    enum Failure: LocalizedError {
        case invalidImage
        case render
        case insufficientMemory

        var errorDescription: String? {
            switch self {
            case .invalidImage: "Stretch対象の画像を読み込めません。"
            case .render: "Stretch結果を生成できません。"
            case .insufficientMemory: "Stretchに必要なメモリが不足しています。"
            }
        }
    }

    /// One bin for every half-precision value from 0 to 1. Unlike equal bins, their relative width is constant,
    /// so they stay accurate for the small values of dark linear images.
    private static let bins = Int(Swift.Float16(1).bitPattern) + 1
    private static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    struct ChannelStatistics {
        let median: Float
        let medianAbsoluteDeviation: Float
    }

    @concurrent static func apply(
        _ method: StretchMethod, to image: LinearStackImage, parameters: StretchParameters
    ) async throws -> StackImage {
        guard image.width > 0, image.height > 0 else { throw Failure.invalidImage }
        let (pixelCount, pixelOverflow) = image.width.multipliedReportingOverflow(by: image.height)
        // Local contrast also needs a filtered copy.
        let smallestBytesPerPixel = method == .localContrast ? 20 : 12
        let (requiredBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: smallestBytesPerPixel)
        guard !pixelOverflow, !byteOverflow else { throw Failure.invalidImage }
        let (requiredWithReserve, reserveOverflow) = UInt64(requiredBytes)
            .addingReportingOverflow(128 * 1024 * 1024)
        guard !reserveOverflow else { throw Failure.invalidImage }
        if let available = ImageProcessingMemory.availableBytes,
            available < requiredWithReserve
        {
            throw Failure.insufficientMemory
        }
        // Keep the precision of the stack while the result and its display image fit.
        let precision =
            image.precision == .half
            ? .half
            : LinearStackImage.Precision.best(pixelCount: pixelCount, otherBytes: UInt64(requiredBytes))
        if method == .blanshanLinked || method == .blanshanUnlinked {
            return try applyBlanshan(method, to: image, precision: precision, parameters: parameters)
        }
        if method == .localContrast {
            return try applyLocalContrast(image, precision: precision, parameters: parameters)
        }

        let bounds = method == .histogram ? histogramBounds(image, parameters: parameters) : nil
        try Task.checkCancellation()
        let outputImage = try transferPixels(
            image, precision: precision, method: method, parameters: parameters, bounds: bounds)
        let outputCIImage = outputImage.ciImage
        return try makeDisplayImage(outputCIImage, extent: outputCIImage.extent.integral)
    }

    @concurrent static func autoStretch(_ image: StackImage, maxDimension: Int = 2048) async throws -> StackImage {
        guard let source = ImageStackProcessor.normalizedCIImage(from: image),
            maxDimension > 0, !source.extent.isEmpty, !source.extent.isInfinite
        else { throw Failure.invalidImage }
        let extent = source.extent.integral
        let scale = min(1, CGFloat(maxDimension) / max(extent.width, extent.height))
        let scaledExtent = CGRect(
            x: 0, y: 0, width: max(1, Int(extent.width * scale)), height: max(1, Int(extent.height * scale)))
        let normalized = source.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).cropped(to: scaledExtent)
        let (pixelCount, pixelOverflow) = Int(scaledExtent.width).multipliedReportingOverflow(
            by: Int(scaledExtent.height))
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 8)
        guard !pixelOverflow, !byteOverflow else { throw Failure.invalidImage }
        var pixels = Data(count: byteCount)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { throw Failure.render }
            CIContext(options: [.cacheIntermediates: false]).render(
                scaled, toBitmap: baseAddress, rowBytes: Int(scaledExtent.width) * 8,
                bounds: scaledExtent, format: .RGBAh, colorSpace: StackPixelCombiner.colorSpace
            )
        }
        guard
            let linear = LinearStackImage(
                width: Int(scaledExtent.width), height: Int(scaledExtent.height), pixels: pixels)
        else { throw Failure.invalidImage }
        return try await apply(.histogram, to: linear, parameters: StretchParameters())
    }

    static func transfer(
        _ value: Float, method: StretchMethod, parameters: StretchParameters,
        bounds: (black: Float, white: Float)? = nil
    ) -> Float {
        guard value.isFinite else { return 0 }
        let input = min(max(value, 0), 1)
        let result: Float
        switch method {
        case .mtf:
            let midpoint = Float(min(max(parameters.midtones, 0.001), 0.999))
            let denominator = (2 * midpoint - 1) * input - midpoint
            result = denominator == 0 ? input : ((midpoint - 1) * input) / denominator
        case .asinh:
            let strength = Float(min(max(parameters.asinhStrength, 0.001), 100))
            result = asinh(strength * input) / asinh(strength)
        case .histogram:
            let black = bounds?.black ?? 0
            let white = bounds?.white ?? 1
            guard white > black else { return input == 0 ? 0 : 1 }
            result = (input - black) / (white - black)
        case .localContrast:
            result = input
        case .blanshanLinked, .blanshanUnlinked:
            result = input
        }
        return min(max(result.isFinite ? result : 0, 0), 1)
    }

    static func blanshanTransfer(
        _ value: Float,
        channelMedian: Float,
        channelDeviation: Float,
        referenceMedian: Float? = nil,
        referenceDeviation: Float? = nil,
        parameters: StretchParameters
    ) -> Float {
        guard value.isFinite else { return 0 }
        let input = min(max(value, 0), 1)
        let clippingMedian = referenceMedian ?? channelMedian
        let clippingDeviation = referenceDeviation ?? channelDeviation
        let clip = Float(min(max(parameters.blanshanClip, 0), 10))
        let blackPoint = min(max(clippingMedian - clip * 1.4826 * clippingDeviation, 0), 1)
        let range = 1 - blackPoint
        guard range > 0 else { return input }

        let normalized = max(0, (input - blackPoint) / range)
        // The median must pass through the same scaling as the pixels to land on the target.
        let median = max(0, (channelMedian - blackPoint) / range)
        guard median > Float.ulpOfOne else { return input }

        let target = Float(min(max(parameters.blanshanTargetBackground, 0.01), 0.49))
        let curve = Float(min(max(parameters.blanshanCurve, 1), 4))
        let exponent = min(1, 1 / curve)
        let midtonesDenominator = (2 * target - 1) * pow(median, exponent) - target
        guard midtonesDenominator.isFinite, abs(midtonesDenominator) > Float.ulpOfOne else { return input }

        let midtones = ((target - 1) * median) / midtonesDenominator
        let denominator = (2 * midtones - 1) * pow(normalized, exponent) - midtones
        guard denominator.isFinite, abs(denominator) > Float.ulpOfOne else { return input }

        let result = ((midtones - 1) * normalized) / denominator
        return min(max(result.isFinite ? result : 0, 0), 1)
    }

    private static func applyBlanshan(
        _ method: StretchMethod, to image: LinearStackImage, precision: LinearStackImage.Precision,
        parameters: StretchParameters
    ) throws -> StackImage {
        let statistics = try channelStatistics(image)
        let linked = method == .blanshanLinked
        let referenceMedian = linked ? statistics.map(\.median).reduce(0, +) / 3 : nil
        let referenceDeviation =
            linked
            ? statistics.map(\.medianAbsoluteDeviation).reduce(0, +) / 3
            : nil
        var output = Data(count: image.width * image.height * precision.bytesPerPixel)
        try image.pixels.withUnsafeBytes { source in
            try output.withUnsafeMutableBytes { destination in
                guard let sourceBase = source.baseAddress,
                    let destinationBase = destination.baseAddress
                else { throw Failure.render }
                for pixel in 0..<(image.width * image.height) {
                    if pixel.isMultiple(of: image.width * 16) { try Task.checkCancellation() }
                    let offset = pixel * 4
                    let alpha = min(max(read(image, sourceBase, offset + 3), 0), 1)
                    for channel in 0..<3 {
                        let input = alpha > 0 ? read(image, sourceBase, offset + channel) / alpha : 0
                        let channelStatistics = statistics[channel]
                        let transformed = blanshanTransfer(
                            input,
                            channelMedian: channelStatistics.median,
                            channelDeviation: channelStatistics.medianAbsoluteDeviation,
                            referenceMedian: referenceMedian,
                            referenceDeviation: referenceDeviation,
                            parameters: parameters
                        )
                        write(precision, transformed * alpha, destinationBase, offset + channel)
                    }
                    write(precision, alpha, destinationBase, offset + 3)
                }
            }
        }
        guard
            let outputImage = LinearStackImage(
                width: image.width, height: image.height, pixels: output, orientation: image.orientation)
        else { throw Failure.render }
        return try makeDisplayImage(outputImage.ciImage, extent: outputImage.ciImage.extent.integral)
    }

    static func channelStatistics(_ image: LinearStackImage) throws -> [ChannelStatistics] {
        let (histograms, sampleCount) = try channelHistograms(image)
        guard sampleCount > 0 else {
            return Array(repeating: ChannelStatistics(median: 0, medianAbsoluteDeviation: 0), count: 3)
        }

        let medians = histograms.map { median(in: $0, sampleCount: sampleCount) }
        let (deviationHistograms, deviationCount) = try channelHistograms(image, centers: medians)
        guard deviationCount == sampleCount else { throw Failure.invalidImage }
        return (0..<3).map { channel in
            ChannelStatistics(
                median: medians[channel],
                medianAbsoluteDeviation: median(in: deviationHistograms[channel], sampleCount: sampleCount))
        }
    }

    /// The bit patterns of positive half-precision numbers are in ascending order.
    private static func bin(for value: Float) -> Int {
        Int(Swift.Float16(min(max(value, 0), 1)).magnitude.bitPattern)
    }

    private static func binValue(_ bin: Int) -> Float {
        Float(Swift.Float16(bitPattern: UInt16(bin)))
    }

    private static func channelHistograms(
        _ image: LinearStackImage, centers: [Float]? = nil
    ) throws -> ([[Int]], Int) {
        var histograms = Array(repeating: Array(repeating: 0, count: bins), count: 3)
        var sampleCount = 0
        try image.pixels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw Failure.invalidImage }
            for pixel in 0..<(image.width * image.height) {
                if pixel.isMultiple(of: image.width * 16) { try Task.checkCancellation() }
                let offset = pixel * 4
                guard (0..<4).allSatisfy({ isFinite(image, base, offset + $0) }),
                    read(image, base, offset + 3) > 0
                else { continue }
                let alpha = read(image, base, offset + 3)
                for channel in 0..<3 {
                    let value = min(max(read(image, base, offset + channel) / alpha, 0), 1)
                    let sample = centers.map { abs(value - $0[channel]) } ?? value
                    histograms[channel][bin(for: sample)] += 1
                }
                sampleCount += 1
            }
        }
        return (histograms, sampleCount)
    }

    private static func median(in histogram: [Int], sampleCount: Int) -> Float {
        guard sampleCount > 0 else { return 0 }
        let target = (sampleCount - 1) / 2
        var cumulative = 0
        for (index, count) in histogram.enumerated() {
            cumulative += count
            if cumulative > target {
                return binValue(index)
            }
        }
        return 1
    }

    static func histogramBounds(
        _ image: LinearStackImage, parameters: StretchParameters
    ) -> (black: Float, white: Float) {
        var histogram = [Int](repeating: 0, count: bins)
        var sampleCount = 0
        image.pixels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for pixel in 0..<(image.width * image.height) {
                if pixel.isMultiple(of: image.width * 16), Task.isCancelled { return }
                let offset = pixel * 4
                guard (0..<4).allSatisfy({ isFinite(image, base, offset + $0) }) else { continue }
                let alpha = read(image, base, offset + 3)
                guard alpha.isFinite, alpha > 0 else { continue }
                let red = read(image, base, offset) / alpha
                let green = read(image, base, offset + 1) / alpha
                let blue = read(image, base, offset + 2) / alpha
                let luminance = red * luma.x + green * luma.y + blue * luma.z
                guard luminance.isFinite else { continue }
                histogram[bin(for: luminance)] += 1
                sampleCount += 1
            }
        }
        guard sampleCount > 0 else { return (0, 1) }
        let blackTarget = Int(Double(sampleCount - 1) * min(max(parameters.blackPoint, 0), 0.49))
        let whiteTarget = Int(Double(sampleCount - 1) * min(max(parameters.whitePoint, 0.51), 1))
        func percentileValue(_ target: Int) -> Float {
            var cumulative = 0
            for (index, count) in histogram.enumerated() {
                cumulative += count
                if cumulative > target { return binValue(index) }
            }
            return 1
        }
        return (percentileValue(blackTarget), percentileValue(whiteTarget))
    }

    private static func applyLocalContrast(
        _ image: LinearStackImage, precision: LinearStackImage.Precision, parameters: StretchParameters
    ) throws -> StackImage {
        var safePixels = Data(count: image.width * image.height * precision.bytesPerPixel)
        try image.pixels.withUnsafeBytes { source in
            try safePixels.withUnsafeMutableBytes { destination in
                guard let sourceBase = source.baseAddress,
                    let destinationBase = destination.baseAddress
                else { throw Failure.render }
                for pixel in 0..<(image.width * image.height) {
                    if pixel.isMultiple(of: image.width * 16) { try Task.checkCancellation() }
                    let offset = pixel * 4
                    for channel in 0..<4 {
                        let value = read(image, sourceBase, offset + channel)
                        write(precision, value, destinationBase, offset + channel)
                    }
                }
            }
        }
        guard
            let safeImage = LinearStackImage(
                width: image.width, height: image.height, pixels: safePixels, orientation: image.orientation)
        else { throw Failure.render }
        let radius = min(max(parameters.localContrastRadius, 0.1), 64)
        let amount = min(max(parameters.localContrastAmount, 0), 2)
        let safeCIImage = safeImage.ciImage
        let extent = safeCIImage.extent.integral
        let filtered =
            safeCIImage
            .applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    kCIInputRadiusKey: radius,
                    kCIInputIntensityKey: amount,
                ]
            )
            .cropped(to: extent)
        return try makeDisplayImage(filtered, extent: filtered.extent.integral)
    }

    private static func transferPixels(
        _ image: LinearStackImage, precision: LinearStackImage.Precision, method: StretchMethod,
        parameters: StretchParameters,
        bounds: (black: Float, white: Float)?
    ) throws -> LinearStackImage {
        var output = Data(count: image.width * image.height * precision.bytesPerPixel)
        try image.pixels.withUnsafeBytes { source in
            try output.withUnsafeMutableBytes { destination in
                guard let sourceBase = source.baseAddress,
                    let destinationBase = destination.baseAddress
                else { throw Failure.render }

                for pixel in 0..<(image.width * image.height) {
                    if pixel.isMultiple(of: image.width * 16) { try Task.checkCancellation() }
                    let offset = pixel * 4
                    let alpha = min(max(read(image, sourceBase, offset + 3), 0), 1)
                    for channel in 0..<3 {
                        let input = alpha > 0 ? read(image, sourceBase, offset + channel) / alpha : 0
                        let transformed = transfer(input, method: method, parameters: parameters, bounds: bounds)
                        write(precision, transformed * alpha, destinationBase, offset + channel)
                    }
                    write(precision, alpha, destinationBase, offset + 3)
                }
            }
        }
        guard
            let outputImage = LinearStackImage(
                width: image.width, height: image.height, pixels: output, orientation: image.orientation)
        else { throw Failure.render }
        return outputImage
    }

    private static func makeDisplayImage(_ image: CIImage, extent: CGRect) throws -> StackImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let cgImage = CIContext(options: [.cacheIntermediates: false])
                .createCGImage(
                    image, from: extent,
                    format: OutputDepth.best(pixelCount: Int(extent.width * extent.height)).format,
                    colorSpace: colorSpace)
        else { throw Failure.render }
        #if os(macOS)
        return StackImage(cgImage: cgImage)
        #else
        return StackImage(cgImage: cgImage)
        #endif
    }

    private static func read(_ image: LinearStackImage, _ base: UnsafeRawPointer, _ component: Int) -> Float {
        let value = image.precision.read(base, component: component)
        return value.isFinite ? value : 0
    }

    private static func isFinite(_ image: LinearStackImage, _ base: UnsafeRawPointer, _ component: Int) -> Bool {
        image.precision.read(base, component: component).isFinite
    }

    private static func write(
        _ precision: LinearStackImage.Precision, _ value: Float, _ base: UnsafeMutableRawPointer, _ component: Int
    ) {
        precision.write(value.isFinite ? min(max(value, 0), 1) : 0, base, component: component)
    }
}
