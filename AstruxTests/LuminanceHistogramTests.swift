import CoreImage
import Testing

@testable import Astrux

struct LuminanceHistogramTests {
    @Test func comparisonNormalizesEachImageAndUsesSharedBins() async throws {
        let context = CIContext()
        let mixedExtent = CGRect(x: 0, y: 0, width: 2, height: 1)
        let black = CIImage(color: .black).cropped(to: mixedExtent)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 1, y: 0, width: 1, height: 1))
        let mixed = try #require(context.createCGImage(white.composited(over: black), from: mixedExtent))
        let bright = try #require(
            context.createCGImage(
                CIImage(color: .white), from: CGRect(x: 0, y: 0, width: 3, height: 2)
            ))

        let result = try #require(
            await LuminanceHistogram.compare(
                before: StackImage(cgImage: mixed), after: StackImage(cgImage: bright)
            ))

        #expect(result.before.count == 256)
        #expect(result.after.count == 256)
        #expect(result.before.first == 0.5)
        #expect(result.before.last == 0.5)
        #expect(result.after.last == 1)
        #expect(result.before.reduce(0, +) == 1)
        #expect(result.after.reduce(0, +) == 1)
    }
}
