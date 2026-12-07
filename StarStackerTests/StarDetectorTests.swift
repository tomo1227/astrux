import Foundation
import Testing

@testable import StarStacker

struct StarDetectorTests {
    @MainActor
    @Test(arguments: [0.0, 0.25] as [Float])
    func detectsPointSourcesAndHonorsBottomExclusion(bottomExclusionRatio: Float) throws {
        let side = 64
        let x = 29
        let centerY = 24
        let bottomY = 53
        let pixels = (0..<(side * side)).map { index -> Float in
            let dx = Double(index % side - x)
            let centerDY = Double(index / side - centerY)
            let bottomDY = Double(index / side - bottomY)
            let center = 0.8 * exp(-(dx * dx + centerDY * centerDY) / 5)
            let bottom = 0.6 * exp(-(dx * dx + bottomDY * bottomDY) / 5)
            return Float(center + bottom)
        }
        let image = try GrayImage(width: side, height: side, pixels32: pixels, maxValue: 1)
        var config = NativeDoGStarDetector.Configuration()
        config.hotPixelSigma = 100
        config.bottomExclusionRatio = bottomExclusionRatio

        let stars = try NativeDoGStarDetector(config: config).detectStars(in: image)

        #expect(stars.count == (bottomExclusionRatio == 0 ? 2 : 1))
        let first = try #require(stars.first)
        #expect(abs(first.x - Double(x)) < 0.5)
        #expect(abs(first.y - Double(centerY)) < 0.5)
        if bottomExclusionRatio == 0 {
            let last = try #require(stars.last)
            #expect(abs(last.x - Double(x)) < 0.5)
            #expect(abs(last.y - Double(bottomY)) < 0.5)
        }
    }
}
