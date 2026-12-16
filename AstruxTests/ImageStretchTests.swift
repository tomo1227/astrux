import CoreImage
import Foundation
import Testing

@testable import Astrux

#if !os(macOS)
import UIKit
#endif

struct ImageStretchTests {
    @Test(arguments: StretchMethod.allCases.filter { $0 != .localContrast })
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
        let result = try await ImageStretchProcessor.apply(
            .asinh, to: image, parameters: StretchParameters())
        #if os(macOS)
        let cgImage = result.cgImage
        #else
        let cgImage = try #require(result.cgImage)
        #endif
        #expect(cgImage.width == 4)
        #expect(cgImage.height == 1)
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
