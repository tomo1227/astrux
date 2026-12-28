import CoreImage
import Foundation
import Testing

@testable import Astrux

/// Sends synthetic photos with known contents through the whole stack.
@MainActor
struct StackPipelineTests {
    private struct Star {
        let x: Double
        let y: Double
        let peak: Double
    }

    private static let side = 320
    private static let background = SIMD3(0.05, 0.06, 0.08)
    private let context = CIContext(options: [.cacheIntermediates: false])

    private var stars: [Star] {
        var random = SeededNoise(seed: 18)
        return (0..<49).map { index in
            Star(
                x: 34 + Double(index % 7) * 42 + random.uniform() * 10,
                y: 34 + Double(index / 7) * 42 + random.uniform() * 10, peak: 0.15 + 0.35 * random.uniform())
        }
    }

    @Test(arguments: [StackMode.mean, .sigmaClipMean, .madClipMean, .weightedMean])
    func keepsColorAndStarLightThroughDriftAndHaze(mode: StackMode) throws {
        // The light pollution turns red while thin clouds dim two photos.
        let photos = try (0..<8).map { index -> StackImage in
            let progress = Double(index) / 7
            return try photo(
                shift: SIMD2(0.37, -0.61) * Double(index), transparency: index == 3 || index == 4 ? 0.7 : 1,
                glow: SIMD3(0.020, 0.008, 0) * progress, seed: UInt64(index))
        }
        let result = try #require(
            try ImageStackProcessor.buildStackedImage(
                from: photos, skyMode: mode, groundMode: .mean, blendPolicy: .hardMask, percentile: 0.5,
                sigmaClipSigma: 2.5, weightedStarBoost: 1, featherRadius: 0.02, exposureCompensation: 0,
                preserveForeground: false, detectedStars: [], groundBrushMask: [], brushMaskResolution: 0))
        #expect(result.includedFrameCount == photos.count)
        let pixels = render(result.linearImage.ciImage)

        for channel in 0..<3 {
            let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }.sorted()
            let median = Double(values[values.count / 2])
            #expect(
                abs(median / Self.background[channel] - 1) < 0.01, "channel \(channel): \(median)")
        }
        let ratios = stars.map { flux(pixels, of: $0) / (2 * .pi * 1.2 * 1.2 * $0.peak) }.sorted()
        #expect(abs(ratios[ratios.count / 2] - 1) < 0.01, "\(ratios[ratios.count / 2])")
    }

    private func photo(
        shift: SIMD2<Double>, transparency: Double, glow: SIMD3<Double>, seed: UInt64
    ) throws -> StackImage {
        let side = Self.side
        var light = [Double](repeating: 0, count: side * side)
        for star in stars {
            let center = SIMD2(star.x, star.y) + shift
            for y in Int(center.y) - 8...Int(center.y) + 8 {
                for x in Int(center.x) - 8...Int(center.x) + 8 where (0..<side).contains(x) && (0..<side).contains(y) {
                    let delta = SIMD2(Double(x) + 0.5, Double(y) + 0.5) - center
                    light[y * side + x] += star.peak * exp(-(delta * delta).sum() / (2 * 1.2 * 1.2))
                }
            }
        }
        var random = SeededNoise(seed: 100 + seed)
        let pixels = light.flatMap { value -> [Float] in
            (0..<3).map { channel in
                Float(transparency * (value + Self.background[channel]) + glow[channel] + 0.0008 * random.next())
            } + [1]
        }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16, size: extent.size, format: .RGBAf,
            colorSpace: StackPixelCombiner.colorSpace)
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return StackImage(
            cgImage: try #require(context.createCGImage(image, from: extent, format: .RGBA16, colorSpace: sRGB)))
    }

    private func render(_ image: CIImage) -> [Float] {
        var pixels = [Float](repeating: 0, count: Self.side * Self.side * 4)
        context.render(
            image, toBitmap: &pixels, rowBytes: Self.side * 16, bounds: image.extent, format: .RGBAf,
            colorSpace: StackPixelCombiner.colorSpace)
        return pixels
    }

    /// The green light within six pixels, without the background of a surrounding ring.
    private func flux(_ pixels: [Float], of star: Star) -> Double {
        var inside = (sum: 0.0, count: 0.0)
        var ring = (sum: 0.0, count: 0.0)
        for y in Int(star.y) - 12...Int(star.y) + 12 {
            for x in Int(star.x) - 12...Int(star.x) + 12 {
                let distance = hypot(Double(x) + 0.5 - star.x, Double(y) + 0.5 - star.y)
                let value = Double(pixels[(y * Self.side + x) * 4 + 1])
                if distance < 6 { inside = (inside.sum + value, inside.count + 1) }
                if distance > 8, distance < 12 { ring = (ring.sum + value, ring.count + 1) }
            }
        }
        return inside.sum - ring.sum / ring.count * inside.count
    }
}
