import CoreGraphics
import CoreImage

/// Gives each photo the weight that minimizes the noise of a weighted mean: 1 / variance.
nonisolated enum StackNoiseWeights {
    private static let patchSide = 64
    private static let patchesPerAxis = 5
    /// Demosaicing correlates the noise of neighboring pixels, so compare pixels a few steps apart.
    private static let lag = 4
    private static let minimumSampleCount = 256

    /// Measures the unwarped photos, because interpolation smooths each photo by a different amount.
    static func inverseVariance(
        of images: [CIImage], scales: [Float]? = nil, mask: CIImage?, extent: CGRect, context: CIContext
    ) -> [Float] {
        let maskPatches = mask.map { patches(of: $0, extent: extent, context: context) }
        let noises = images.map { image -> Float? in
            guard !Task.isCancelled else { return nil }
            return noise(patches(of: image, extent: extent, context: context), mask: maskPatches)
        }
        let measured = noises.compactMap { $0 }.sorted()
        guard !measured.isEmpty else { return images.map { _ in 1 } }
        let typical = StackPixelCombiner.quantile(measured, percentile: 0.5)
        guard typical > 0 else { return images.map { _ in 1 } }
        return noises.enumerated().map { index, noise in
            // Coarse 8-bit steps can hide the noise completely, which must not give one photo all the weight.
            let relative = max(noise ?? typical, typical / 4) / typical
            // Scaling a dim photo up also scales its noise.
            let scaled = relative * (scales?[index] ?? 1)
            return 1 / (scaled * scaled)
        }
    }

    private struct Patches {
        let pixels: [Float]
        let width: Int
        let height: Int
        let side: (x: Int, y: Int)
    }

    /// Copies a grid of small full-resolution patches with a single render.
    private static func patches(of image: CIImage, extent: CGRect, context: CIContext) -> Patches {
        let side = (x: min(patchSide, Int(extent.width)), y: min(patchSide, Int(extent.height)))
        let columns = min(patchesPerAxis, max(1, Int(extent.width) / side.x))
        let rows = min(patchesPerAxis, max(1, Int(extent.height) / side.y))
        let width = columns * side.x
        let height = rows * side.y
        var atlas = CIImage.empty()
        for row in 0..<rows {
            for column in 0..<columns {
                let source = CGRect(
                    x: extent.minX + floor((extent.width / CGFloat(columns)) * (CGFloat(column) + 0.5))
                        - CGFloat(side.x / 2),
                    y: extent.minY + floor((extent.height / CGFloat(rows)) * (CGFloat(row) + 0.5))
                        - CGFloat(side.y / 2),
                    width: CGFloat(side.x), height: CGFloat(side.y))
                atlas = image.cropped(to: source).transformed(
                    by: CGAffineTransform(
                        translationX: CGFloat(column * side.x) - source.minX, y: CGFloat(row * side.y) - source.minY)
                ).composited(over: atlas)
            }
        }
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            atlas, toBitmap: &pixels, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        return Patches(pixels: pixels, width: width, height: height, side: side)
    }

    /// Differences cancel the sky gradient, and their median ignores stars.
    private static func noise(_ patches: Patches, mask: Patches?) -> Float? {
        let luma = StackPixelCombiner.luma
        func value(_ index: Int) -> Float? {
            let offset = index * 4
            guard patches.pixels[offset + 3] > 0.99, (mask?.pixels[offset] ?? 1) >= 0.5 else { return nil }
            let color = SIMD3(patches.pixels[offset], patches.pixels[offset + 1], patches.pixels[offset + 2])
            return (color * luma).sum()
        }
        var differences: [Float] = []
        differences.reserveCapacity(patches.width * patches.height)
        for y in 0..<patches.height {
            for x in 0..<patches.width where x % patches.side.x + lag < patches.side.x {
                let index = y * patches.width + x
                guard let first = value(index), let second = value(index + lag), (first - second).isFinite else {
                    continue
                }
                differences.append(abs(first - second))
            }
        }
        guard differences.count >= minimumSampleCount else { return nil }
        return 1.4826 * StackPixelCombiner.quantile(differences.sorted(), percentile: 0.5) / Float(2).squareRoot()
    }
}
