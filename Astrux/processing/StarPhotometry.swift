import CoreGraphics
import CoreImage

/// Compares the light of matched stars to detect transparency changes such as thin clouds.
nonisolated enum StarPhotometry {
    private static let side = 21
    private static let apertureRadius = 6
    private static let backgroundRadius = 8
    private static let maximumStarCount = 96
    private static let minimumStarCount = 12
    private static let plausibleScale: ClosedRange<Float> = 0.25...4

    /// The multiplier that matches the moving photo's star light to the base, or 1 when no change is significant.
    static func scale(
        reference: CIImage, moving: CIImage, matches: [StarAlignment.Match], context: CIContext
    ) -> Float {
        guard matches.count >= minimumStarCount else { return 1 }
        let step = max(1, (matches.count + maximumStarCount - 1) / maximumStarCount)
        let stars = stride(from: 0, to: matches.count, by: step).map { matches[$0] }
        let base = light(in: reference, at: stars.map(\.reference), context: context)
        let other = light(in: moving, at: stars.map(\.moving), context: context)
        let ratios = zip(base, other).compactMap { base, other -> Float? in
            guard let base, let other else { return nil }
            return base / other
        }.sorted()
        guard ratios.count >= minimumStarCount else { return 1 }

        let median = StackPixelCombiner.quantile(ratios, percentile: 0.5)
        let deviations = ratios.map { abs($0 - median) }.sorted()
        let spread = 1.4826 * StackPixelCombiner.quantile(deviations, percentile: 0.5)
        // The standard error of a median is about 1.25 times that of a mean.
        let error = 1.2533 * spread / Float(ratios.count).squareRoot()
        guard plausibleScale.contains(median), abs(median - 1) > max(0.01, 3 * error) else { return 1 }
        return median
    }

    private static func light(in image: CIImage, at points: [CGPoint], context: CIContext) -> [Float?] {
        let batchSize = 16
        var result = [Float?](repeating: nil, count: points.count)
        for start in stride(from: 0, to: points.count, by: batchSize) {
            if Task.isCancelled { break }
            autoreleasepool {
                var atlas = CIImage.empty()
                let batch = start..<min(start + batchSize, points.count)
                for (slot, index) in batch.enumerated() {
                    let bounds = CGRect(
                        x: floor(points[index].x) - CGFloat(side / 2), y: floor(points[index].y) - CGFloat(side / 2),
                        width: CGFloat(side), height: CGFloat(side))
                    guard image.extent.contains(bounds) else { continue }
                    atlas = image.cropped(to: bounds).transformed(
                        by: CGAffineTransform(translationX: CGFloat(slot * side) - bounds.minX, y: -bounds.minY)
                    ).composited(over: atlas)
                }
                let width = batch.count * side
                var pixels = [Float](repeating: 0, count: width * side * 4)
                context.render(
                    atlas, toBitmap: &pixels, rowBytes: width * 16,
                    bounds: CGRect(x: 0, y: 0, width: width, height: side), format: .RGBAf,
                    colorSpace: StackPixelCombiner.colorSpace)
                for (slot, index) in batch.enumerated() {
                    result[index] = apertureLight(pixels, rowWidth: width, column: slot * side)
                }
            }
        }
        return result
    }

    private static func apertureLight(_ pixels: [Float], rowWidth: Int, column: Int) -> Float? {
        let luma = StackPixelCombiner.luma
        var aperture: [Float] = []
        var background: [Float] = []
        for y in 0..<side {
            for x in 0..<side {
                let offset = (y * rowWidth + column + x) * 4
                guard pixels[offset + 3] > 0.99 else { return nil }
                let dx = x - side / 2
                let dy = y - side / 2
                let distance = dx * dx + dy * dy
                let green = pixels[offset + 1] * luma.y
                let value = pixels[offset] * luma.x + green + pixels[offset + 2] * luma.z
                if distance <= apertureRadius * apertureRadius { aperture.append(value) }
                if distance >= backgroundRadius * backgroundRadius { background.append(value) }
            }
        }
        background.sort()
        let level = StackPixelCombiner.quantile(background, percentile: 0.5)
        let deviations = background.map { abs($0 - level) }.sorted()
        let noise = 1.4826 * StackPixelCombiner.quantile(deviations, percentile: 0.5)
        // Clipped cores do not follow transparency, and faint stars bias a ratio of two noisy measurements.
        guard let peak = aperture.max(), peak < 0.9 else { return nil }
        let light = aperture.reduce(0) { $0 + $1 - level }
        guard light > 0, light > 20 * noise * Float(aperture.count).squareRoot() else { return nil }
        return light
    }
}
