import CoreImage
import Foundation
import Testing

@testable import Astrux

struct StarPSFTests {
    @Test(arguments: [StarPSF.Model.gaussian, .moffat])
    func fitsSyntheticStars(_ model: StarPSF.Model) throws {
        let side = 21
        let width = model == .gaussian ? 1.8 : 3.2
        let beta = 2.5
        let pixels = (0..<(side * side)).map { i in
            let x = Double(i % side) - 10.3
            let y = Double(i / side) - 9.7
            let r = (x * x + y * y) / (width * width)
            return 0.05 + 0.5 * (model == .gaussian ? exp(-r / 2) : pow(1 + r, -beta))
        }
        let fit = try #require(StarPSF.fit(pixels, side: side, model: model))
        let expected =
            model == .gaussian
            ? 2 * sqrt(2 * log(2)) * width
            : 2 * width * sqrt(pow(2, 1 / beta) - 1)
        #expect(abs(fit.fwhm - expected) < 0.12)
        #expect(fit.error < 0.01)
    }

    @Test func rejectsFlatAndSaturatedInput() {
        #expect(StarPSF.fit([Double](repeating: 0.1, count: 441), side: 21, model: .gaussian) == nil)
        var saturated = [Double](repeating: 0.1, count: 441)
        saturated[220] = 1
        #expect(StarPSF.fit(saturated, side: 21, model: .gaussian) == nil)
    }

    @Test func estimatesSelectedStarFromImageAndRejectsEdge() async throws {
        let side = 64
        let pixels: [Float] = (0..<(side * side)).flatMap { i in
            let x = Double(i % side) - 30
            let y = Double(i / side) - 22
            let value = Float(0.05 + 0.5 * exp(-(x * x + y * y) / 8))
            return [value, value, value, 1]
        }
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        let cgImage = try #require(CIContext().createCGImage(image, from: image.extent))
        let result = try await StarPSF.estimate(
            image: StackImage(cgImage: cgImage),
            positions: [CGPoint(x: 30.0 / 64, y: 22.0 / 64), CGPoint(x: 0, y: 0)],
            model: .gaussian
        )
        #expect(result.count == 1)
        #expect(abs(result[0].fwhm - 2 * sqrt(2 * log(2)) * 2) < 0.3)
    }
}
