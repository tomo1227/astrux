import CoreGraphics
import Foundation
import Testing

@testable import Astrux

struct StarDetectorTests {
    @Test(arguments: [
        (1.0, 60), (25.0, 1500), (100.0, 6000),
    ])
    func detectionResolutionUsesImagePercentage(percentage: Double, expected: Int) throws {
        let maxDimension = StarDetectProcessor.maxDimension(forPercentage: percentage, imageLongSide: 6000)
        #expect(maxDimension == expected)

        let context = try #require(
            CGContext(
                data: nil, width: 6000, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let (gray, _) = try #require(StarDetectProcessor.makeGrayImage(from: image, maxDimension: maxDimension))
        #expect(gray.width == expected)
    }

    @Test func fullResolutionDetectionIsNotCappedAt4096Pixels() throws {
        let width = 6000
        let height = 64
        let starX = 3005
        let starY = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in (starY - 5)...(starY + 5) {
            for x in (starX - 5)...(starX + 5) {
                let distance = Double((x - starX) * (x - starX) + (y - starY) * (y - starY))
                let value = UInt8((255 * exp(-distance / 4.5)).rounded())
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = value
                pixels[index + 3] = 255
            }
        }
        let image = try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(
                CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try #require(context.makeImage())
        }
        let stars = try StarDetectProcessor.detectStarsDoG(from: image, maxDimension: width)
        let star = try #require(stars.first)
        #expect(abs(star.x - Float(starX)) < 0.25)
    }

    @Test func legacyPixelResolutionConvertsToPercentage() {
        #expect(StarDetectProcessor.percentage(forMaxDimension: 1536, imageLongSide: 6000) == 26)
        #expect(StarDetectProcessor.percentage(forMaxDimension: 4096, imageLongSide: 2000) == 100)
        #expect(StarDetectProcessor.percentage(forMaxDimension: 100, imageLongSide: 30000) == 1)
    }

    @Test func rejectsInsufficientMemoryForDetection() {
        #expect(throws: StarDetectProcessor.ResolutionFailure.insufficientMemory) {
            try StarDetectProcessor.validateResolution(
                imageSize: CGSize(width: 6000, height: 4000), maxDimension: 6000, availableMemory: 500_000_000)
        }
        #expect(throws: Never.self) {
            try StarDetectProcessor.validateResolution(
                imageSize: CGSize(width: 6000, height: 4000), maxDimension: 600, availableMemory: 500_000_000)
        }
    }

    @Test func rejectsDetectionImagesOverPixelLimit() {
        #expect(throws: Never.self) {
            try StarDetectProcessor.validateResolution(
                imageSize: CGSize(width: 40_000, height: 4_000), maxDimension: 40_000, availableMemory: nil)
        }
        #expect(throws: StarDetectProcessor.ResolutionFailure.imageTooLarge) {
            try StarDetectProcessor.validateResolution(
                imageSize: CGSize(width: 40_001, height: 4_000), maxDimension: 40_001, availableMemory: nil)
        }
    }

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
