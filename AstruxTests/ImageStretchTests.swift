import CoreImage
import Foundation
import Testing

@testable import Astrux

#if !os(macOS)
import UIKit
#endif

struct ImageStretchTests {
    @Test(
        arguments: StretchMethod.allCases.filter {
            $0 != .localContrast && $0 != .blanshanLinked && $0 != .blanshanUnlinked
        })
    func transferFunctionsLiftShadowsAndPreserveHighlights(_ method: StretchMethod) {
        var parameters = StretchParameters()
        if method == .histogram {
            parameters.blackPoint = 0
            parameters.whitePoint = 1
        }
        let bounds: (black: Float, white: Float)? = method == .histogram ? (0, 0.9) : nil
        let shadow = ImageStretchProcessor.transfer(0.1, method: method, parameters: parameters, bounds: bounds)
        let highlight = ImageStretchProcessor.transfer(0.9, method: method, parameters: parameters, bounds: bounds)
        #expect(shadow > 0.1)
        #expect(highlight <= 1)
        #expect(ImageStretchProcessor.transfer(.nan, method: method, parameters: parameters) == 0)
        #expect(ImageStretchProcessor.transfer(.infinity, method: method, parameters: parameters) == 0)
        #expect(ImageStretchProcessor.transfer(-1, method: method, parameters: parameters) == 0)
        #expect(ImageStretchProcessor.transfer(2, method: method, parameters: parameters) == 1)
    }

    @Test func histogramUsesLuminancePercentilesAndHandlesFlatFrames() throws {
        let image = try makeLinearImage(values: [0.02, 0.05, 0.1, 0.2, 0.7, 0.9])
        let bounds = ImageStretchProcessor.histogramBounds(image, parameters: StretchParameters())
        #expect(bounds.black < bounds.white)
        #expect(bounds.black >= 0)
        #expect(bounds.white <= 1)

        let black = try makeLinearImage(values: [0, 0, 0, 0])
        let blackBounds = ImageStretchProcessor.histogramBounds(black, parameters: StretchParameters())
        #expect(blackBounds.black == blackBounds.white)
        #expect(
            ImageStretchProcessor.transfer(0, method: .histogram, parameters: StretchParameters(), bounds: blackBounds)
                == 0
        )

        let white = try makeLinearImage(values: [1, 1, 1, 1])
        let whiteBounds = ImageStretchProcessor.histogramBounds(white, parameters: StretchParameters())
        #expect(
            ImageStretchProcessor.transfer(1, method: .histogram, parameters: StretchParameters(), bounds: whiteBounds)
                == 1
        )
    }

    @Test func appliesEachStretchWithoutChangingLinearInputOrResolution() async throws {
        let input = try makeLinearImage(
            width: 8, height: 6,
            values: (0..<48).map { Float($0) / 96 })
        let originalPixels = input.pixels

        for method in StretchMethod.allCases {
            let result = try await ImageStretchProcessor.apply(
                method, to: input, parameters: StretchParameters())
            #if os(macOS)
            let cgImage = result.cgImage
            #else
            let cgImage = try #require(result.cgImage)
            #endif
            #expect(cgImage.width == 8)
            #expect(cgImage.height == 6)
            #expect(input.pixels == originalPixels)
        }
    }

    @Test func parameterChangesAlterTheMtfTransfer() {
        var gentle = StretchParameters()
        gentle.midtones = 0.4
        var strong = gentle
        strong.midtones = 0.1
        let gentleResult = ImageStretchProcessor.transfer(0.2, method: .mtf, parameters: gentle)
        let strongResult = ImageStretchProcessor.transfer(0.2, method: .mtf, parameters: strong)
        #expect(strongResult > gentleResult)
    }

    @Test func blanshanStretchLiftsBackgroundAndCompressesHighlights() {
        var parameters = StretchParameters()
        let background = ImageStretchProcessor.blanshanTransfer(
            0.1, channelMedian: 0.1, channelDeviation: 0.04, parameters: parameters)
        let normalHighlight = ImageStretchProcessor.blanshanTransfer(
            0.9, channelMedian: 0.1, channelDeviation: 0.04, parameters: parameters)
        parameters.blanshanCurve = 1.5
        let compressedHighlight = ImageStretchProcessor.blanshanTransfer(
            0.9, channelMedian: 0.1, channelDeviation: 0.04, parameters: parameters)

        #expect(abs(background - 0.2) < 0.002)
        #expect(compressedHighlight < normalHighlight)
    }

    @Test(arguments: [(Float(0.002), Float(0.0001)), (0.05, 0.002), (0.2, 0.02), (0.6, 0.05)], [0.1, 0.2, 0.4])
    func blanshanMovesTheBackgroundToTheTarget(background: (median: Float, deviation: Float), target: Double) {
        var parameters = StretchParameters()
        parameters.blanshanTargetBackground = target
        let output = ImageStretchProcessor.blanshanTransfer(
            background.median, channelMedian: background.median, channelDeviation: background.deviation,
            parameters: parameters)
        #expect(abs(Double(output) - target) < 0.002, "\(output)")
    }

    @Test(arguments: [(Float(0.002), Float(0.0001)), (0.01, 0.0003), (0.05, 0.002), (0.2, 0.02)])
    func measuresTheNoiseOfDarkStacks(median: Float, deviation: Float) throws {
        let side = 256
        var random = SeededNoise(seed: 14)
        let values = (0..<(side * side)).map { _ in median + deviation * Float(random.next()) }
        let image = try makeLinearImage(width: side, height: side, values: values)
        let statistics = try ImageStretchProcessor.channelStatistics(image)[0]
        #expect(abs(statistics.median / median - 1) < 0.005, "\(statistics)")
        #expect(abs(1.4826 * statistics.medianAbsoluteDeviation / deviation - 1) < 0.03, "\(statistics)")
        let background = ImageStretchProcessor.blanshanTransfer(
            median, channelMedian: statistics.median, channelDeviation: statistics.medianAbsoluteDeviation,
            parameters: StretchParameters())
        #expect(abs(background - 0.2) < 0.002, "\(background)")

        let bounds = ImageStretchProcessor.histogramBounds(image, parameters: StretchParameters())
        #expect(abs((median - bounds.black) / deviation - 3.09) < 0.3, "\(bounds)")
        #expect(abs((bounds.white - median) / deviation - 3.09) < 0.3, "\(bounds)")
    }

    @Test(arguments: [nil, 0.15, 0.3, 0.6] as [Double?])
    func backgroundAppearsAtTheDisplayedLevel(_ level: Double?) async throws {
        let side = 128
        var random = SeededNoise(seed: 19)
        let values = (0..<(side * side)).map { _ in 0.01 + 0.0005 * Float(random.next()) }
        let image = try makeLinearImage(width: side, height: side, values: values)
        var parameters = StretchParameters()
        if let level { parameters.blanshanDisplayBackground = level }
        let result = try await ImageStretchProcessor.apply(.blanshanLinked, to: image, parameters: parameters)

        // Read the stored sRGB numbers, which are what a viewer or another app shows.
        let cgImage: CGImage? = result.cgImage
        let source = CIImage(cgImage: try #require(cgImage))
        var pixels = [UInt16](repeating: 0, count: side * side * 4)
        CIContext().render(
            source, toBitmap: &pixels, rowBytes: side * 8, bounds: source.extent, format: .RGBA16,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        let sorted = stride(from: 1, to: pixels.count, by: 4).map { pixels[$0] }.sorted()
        let background = Double(sorted[sorted.count / 2]) / 65535
        #expect(abs(background - parameters.blanshanDisplayBackground) < 0.004, "\(background)")
    }

    @Test func displayedBackgroundKeepsTheSavedLinearTarget() {
        // Projects store the linear target, so their results must not change.
        #expect(StretchParameters().blanshanTargetBackground == 0.2)
        #expect(abs(StretchParameters().blanshanDisplayBackground - 0.4845) < 0.0001)
        for target in [0.01, 0.05, 0.2, 0.45] {
            var parameters = StretchParameters()
            parameters.blanshanTargetBackground = target
            parameters.blanshanDisplayBackground = parameters.blanshanDisplayBackground
            #expect(abs(parameters.blanshanTargetBackground - target) < 1e-12)
        }
    }

    @Test func linkedBlanshanUsesSharedChannelBackgroundStatistics() {
        func transfer(_ value: Float, linked: Bool) -> Float {
            ImageStretchProcessor.blanshanTransfer(
                value, channelMedian: 0.2, channelDeviation: 0.02,
                referenceMedian: linked ? 0.1 : nil, referenceDeviation: linked ? 0.01 : nil,
                parameters: StretchParameters())
        }
        // The black point differs, but both keep the background of the channel on the target.
        #expect(abs(transfer(0.2, linked: true) - transfer(0.2, linked: false)) < 0.001)
        #expect(abs(transfer(0.18, linked: true) - transfer(0.18, linked: false)) > 0.01)
    }

    @Test func decodesStretchParametersWithoutBlanshanSettings() throws {
        let data = Data(
            #"{"midtones":0.3,"asinhStrength":8,"blackPoint":0.002,"whitePoint":0.998,"localContrastAmount":0.5,"localContrastRadius":3}"#
                .utf8)
        let parameters = try JSONDecoder().decode(StretchParameters.self, from: data)

        #expect(parameters.blanshanTargetBackground == 0.2)
        #expect(parameters.blanshanCurve == 1)
        #expect(parameters.blanshanClip == 2.8)
    }

    @Test func changingParametersChangesRenderedPixels() async throws {
        let input = try makeLinearImage(values: [0.02, 0.08, 0.15, 0.3])
        var gentle = StretchParameters()
        gentle.midtones = 0.4
        var strong = gentle
        strong.midtones = 0.1
        let gentleResult = try await ImageStretchProcessor.apply(.mtf, to: input, parameters: gentle)
        let strongResult = try await ImageStretchProcessor.apply(.mtf, to: input, parameters: strong)
        #expect(try pixelBytes(gentleResult) != pixelBytes(strongResult))
    }

    @Test func autoStretchCreatesOnlyADownscaledPreview() async throws {
        let extent = CGRect(x: 0, y: 0, width: 8, height: 4)
        let source = CIImage(color: CIColor(red: 0.04, green: 0.04, blue: 0.04)).cropped(to: extent)
        let cgImage = try #require(CIContext().createCGImage(source, from: extent))
        let image = StackImage(cgImage: cgImage)

        let preview = try await ImageStretchProcessor.autoStretch(image, maxDimension: 4)
        #if os(macOS)
        let previewCGImage = preview.cgImage
        #else
        let previewCGImage = try #require(preview.cgImage)
        #endif
        #expect(previewCGImage.width == 4)
        #expect(previewCGImage.height == 2)
        #expect(cgImage.width == 8)
        #expect(cgImage.height == 4)
    }

    @Test func handlesNonFiniteChannelsAndDegenerateHistogramRange() async throws {
        let image = try makeLinearImage(values: [.nan, .infinity, -.infinity, 0])
        let bounds = ImageStretchProcessor.histogramBounds(image, parameters: StretchParameters())
        #expect(bounds.black == 0)
        #expect(bounds.white == 0)
        for method in [StretchMethod.asinh, .blanshanLinked, .blanshanUnlinked] {
            let result = try await ImageStretchProcessor.apply(method, to: image, parameters: StretchParameters())
            #if os(macOS)
            let cgImage = result.cgImage
            #else
            let cgImage = try #require(result.cgImage)
            #endif
            #expect(cgImage.width == 4)
            #expect(cgImage.height == 1)
        }
    }

    @Test func blanshanPreservesFlatFrames() {
        let output = ImageStretchProcessor.blanshanTransfer(
            0.2, channelMedian: 0.2, channelDeviation: 0, parameters: StretchParameters())
        #expect(output == 0.2)
    }

    private func makeLinearImage(width: Int? = nil, height: Int = 1, values: [Float]) throws -> LinearStackImage {
        let resolvedWidth = width ?? values.count
        #expect(values.count == resolvedWidth * height)
        var components = [Float16]()
        components.reserveCapacity(values.count * 4)
        for value in values {
            components.append(Float16(value))
            components.append(Float16(value))
            components.append(Float16(value))
            components.append(1)
        }
        let pixels = components.withUnsafeBytes { Data($0) }
        return try #require(LinearStackImage(width: resolvedWidth, height: height, pixels: pixels))
    }

    private func pixelBytes(_ image: StackImage) throws -> [UInt8] {
        #if os(macOS)
        let cgImage = image.cgImage
        #else
        let cgImage = try #require(image.cgImage)
        #endif
        let data = try #require(cgImage.dataProvider?.data)
        let count = CFDataGetLength(data)
        let baseAddress = try #require(CFDataGetBytePtr(data))
        return Array(UnsafeBufferPointer(start: baseAddress, count: count))
    }
}
