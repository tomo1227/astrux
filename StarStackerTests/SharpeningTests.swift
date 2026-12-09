import CoreImage
import Foundation
import ImageIO
import Testing

@testable import StarStacker

#if !os(macOS)
import UIKit
#endif

@MainActor
struct SharpeningTests {
    @Test(arguments: SharpeningMethod.allCases.filter { !$0.isExternal })
    func sharpensSyntheticStarWithoutChangingFlatBackground(_ method: SharpeningMethod) throws {
        let side = 64
        let center = side / 2 * side + side / 2
        let background: Float = 0.12
        let star = (0..<(side * side)).map { i in
            let x = Float(i % side - side / 2)
            let y = Float(i / side - side / 2)
            return background + 0.4 * exp(-(x * x + y * y) / 8)
        }
        let kernel: [Float] = [0.031, 0.120, 0.223, 0.252, 0.223, 0.120, 0.031]
        let spectrum = try #require(SharpeningSpectrum(side: side, kernel: kernel))
        let weights = method == .spatialPSF ? [Float](repeating: 0.5, count: star.count) : []
        let output = try SharpeningProcessor.filter(
            star, method: method, side: side, spectrum: spectrum, spatialWeights: weights)
        let isFinite = output.allSatisfy(\.isFinite)
        #expect(isFinite)
        #expect(output[center] > star[center] + 0.01)
        #expect(abs(output[0] - background) < 0.001)
        #expect(
            (output[center + 2] - background) / (output[center] - background)
                < (star[center + 2] - background) / (star[center] - background))
    }

    @Test func appliesMethodsInOrderAtFullResolution() async throws {
        let context = CIContext()
        let extent = CGRect(x: 0, y: 0, width: 393, height: 401)
        let background = CIImage(color: CIColor(red: 0.15, green: 0.15, blue: 0.15)).cropped(to: extent)
        let star = CIImage(color: CIColor(red: 0.55, green: 0.55, blue: 0.55))
            .cropped(to: CGRect(x: 382, y: 391, width: 3, height: 3))
        let image = star.composited(over: background)
        let source = StackImage(cgImage: try #require(context.createCGImage(image, from: extent)))
        let first = try await SharpeningProcessor.apply([.richardsonLucy, .multiscaleMedian], to: source)
        let second = try await SharpeningProcessor.apply([.multiscaleMedian, .richardsonLucy], to: source)
        let firstImage = try #require(ImageStackProcessor.normalizedCIImage(from: first))
        let secondImage = try #require(ImageStackProcessor.normalizedCIImage(from: second))
        #expect(firstImage.extent == extent)
        let point = CGPoint(x: 383, y: 392)
        #expect(pixel(firstImage, at: point, context: context) > pixel(image, at: point, context: context))
        #expect(
            abs(pixel(firstImage, at: point, context: context) - pixel(secondImage, at: point, context: context))
                > 0.002)
        #expect(
            abs(
                pixel(firstImage, at: CGPoint(x: 383, y: 8), context: context)
                    - pixel(image, at: CGPoint(x: 383, y: 8), context: context)) < 0.01)
    }

    @Test func spatialPSFUsesDifferentBlurModelsAcrossTheImage() throws {
        let side = 48
        let star = (0..<(side * side)).map { i in
            let x = Float(i % side - side / 2)
            let y = Float(i / side - side / 2)
            return 0.12 + 0.4 * exp(-(x * x + y * y) / 8)
        }
        let nearCenter = try SharpeningProcessor.filter(
            star, method: .spatialPSF, side: side, spectrum: nil,
            spatialWeights: [Float](repeating: 0, count: star.count))
        let nearEdge = try SharpeningProcessor.filter(
            star, method: .spatialPSF, side: side, spectrum: nil,
            spatialWeights: [Float](repeating: 1, count: star.count))
        let peak = side / 2 * side + side / 2
        #expect(nearEdge[peak] > nearCenter[peak] + 0.02)
    }

    @Test func externalTIFFRoundTripRejectsMismatchedDimensions() async throws {
        let context = CIContext()
        func image(width: Int) throws -> StackImage {
            let extent = CGRect(x: 0, y: 0, width: width, height: 13)
            let input = CIImage(color: .gray).cropped(to: extent)
            return StackImage(cgImage: try #require(context.createCGImage(input, from: extent)))
        }
        let original = try image(width: 11)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("tiff")
        let data = try await SharpeningProcessor.externalInput(original)
        let tiff = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let rendered = try #require(CGImageSourceCreateImageAtIndex(tiff, 0, nil))
        #expect(rendered.bitsPerComponent == 16)
        try data.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let output = try await SharpeningProcessor.readExternalOutput(path, matching: original)
        #expect(output.size == original.size)
        let different = try image(width: 12)
        await #expect(throws: SharpeningProcessor.Failure.invalidExternalImage) {
            try await SharpeningProcessor.readExternalOutput(path, matching: different)
        }
    }

    private func pixel(_ image: CIImage, at point: CGPoint, context: CIContext) -> Float {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        return pixel[0]
    }
}
