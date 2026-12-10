import CoreGraphics
import Testing

@testable import Astrux

#if !os(macOS)
import UIKit
#endif

@MainActor
struct ImageComparisonCacheTests {
    @Test func reusesOnlyTheMostRecentImagePair() async throws {
        let before = try makeImage()
        let after = try makeImage()
        let rotatedAfter = after.rotated(clockwise: true)
        let original = ImageComparisonKey(before: before, after: after)
        let rotated = ImageComparisonKey(before: before, after: rotatedAfter)
        let cache = ImageComparisonCache<Int>()

        #expect(await cache.value(for: original) { 1 } == 1)
        #expect(await cache.value(for: original) { 2 } == 1)
        #expect(await cache.value(for: rotated) { 3 } == 3)
        #expect(await cache.value(for: rotated) { 4 } == 3)
        #expect(await cache.value(for: original) { 5 } == 5)
        withExtendedLifetime((before, after, rotatedAfter)) {}
    }

    @Test func doesNotReuseRejectedResults() async throws {
        let before = try makeImage()
        let after = try makeImage()
        let key = ImageComparisonKey(before: before, after: after)
        let cache = ImageComparisonCache<Int>()

        #expect(await cache.value(for: key, shouldCache: { _ in false }, generate: { 1 }) == 1)
        #expect(await cache.value(for: key) { 2 } == 2)
        withExtendedLifetime((before, after)) {}
    }

    private func makeImage() throws -> StackImage {
        let context = try #require(
            CGContext(
                data: nil, width: 2, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return StackImage(cgImage: try #require(context.makeImage()))
    }
}
