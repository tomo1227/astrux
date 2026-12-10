import CoreGraphics
import CoreImage

nonisolated enum StarCentroid {
    private static let linearRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    private static let aperture = 14

    static func measure(
        in image: CIImage, near seed: CGPoint, searchRadius: CGFloat, context: CIContext
    ) -> CGPoint? {
        measure(in: image, near: [seed], searchRadius: searchRadius, context: context)[0]
    }

    static func measure(
        in image: CIImage, near seeds: [CGPoint], searchRadius: CGFloat, context: CIContext
    ) -> [CGPoint?] {
        let half = Int(ceil(searchRadius)) + aperture + 1
        let side = 2 * half + 1
        let batchSize = 16
        var result = [CGPoint?](repeating: nil, count: seeds.count)
        for start in stride(from: 0, to: seeds.count, by: batchSize) {
            if Task.isCancelled { break }
            autoreleasepool {
                var atlas: CIImage?
                var cutouts: [(index: Int, bounds: CGRect)] = []
                for index in start..<min(start + batchSize, seeds.count) {
                    let seed = seeds[index]
                    let bounds = CGRect(
                        x: floor(seed.x) - CGFloat(half), y: floor(seed.y) - CGFloat(half),
                        width: CGFloat(side), height: CGFloat(side)
                    )
                    guard image.extent.contains(bounds) else { continue }
                    let cutout = image.cropped(to: bounds).transformed(
                        by: CGAffineTransform(
                            translationX: CGFloat(cutouts.count * side) - bounds.minX, y: -bounds.minY))
                    atlas = atlas.map { cutout.composited(over: $0) } ?? cutout
                    cutouts.append((index, bounds))
                }
                guard let atlas else { return }
                let width = cutouts.count * side
                let rowFloats = ((width * 4 + 15) / 16) * 16
                var rgba = [Float](repeating: 0, count: rowFloats * side)
                context.render(
                    atlas, toBitmap: &rgba, rowBytes: rowFloats * MemoryLayout<Float>.stride,
                    bounds: CGRect(x: 0, y: 0, width: width, height: side), format: .RGBAf, colorSpace: linearRGB
                )
                for (slot, cutout) in cutouts.enumerated() {
                    result[cutout.index] = centroid(
                        rgba, rowFloats: rowFloats, columnOffset: slot * side * 4, side: side, half: half,
                        bounds: cutout.bounds, seed: seeds[cutout.index], searchRadius: searchRadius
                    )
                }
            }
        }
        return result
    }

    private static func centroid(
        _ rgba: [Float], rowFloats: Int, columnOffset: Int, side: Int, half: Int,
        bounds: CGRect, seed: CGPoint, searchRadius: CGFloat
    ) -> CGPoint? {
        let light = (0..<(side * side)).map { i in
            let offset = (i / side) * rowFloats + columnOffset + (i % side) * 4
            return 0.2126 * rgba[offset] + 0.7152 * rgba[offset + 1] + 0.0722 * rgba[offset + 2]
        }
        let border = light.indices.compactMap { i -> Float? in
            let (x, y) = (i % side, i / side)
            return x == 0 || x == side - 1 || y == 0 || y == side - 1 ? light[i] : nil
        }
        let background = StackPixelCombiner.quantile(border.sorted(), percentile: 0.5)
        let mad = StackPixelCombiner.quantile(border.map { abs($0 - background) }.sorted(), percentile: 0.5)

        func smoothed(_ x: Int, _ y: Int) -> Float {
            let i = y * side + x
            return (4 * light[i] + light[i - 1] + light[i + 1] + light[i - side] + light[i + side]) / 8
        }
        var peak = (x: half, y: half, value: -Float.infinity)
        let search = Int(ceil(searchRadius))
        for y in (half - search)...(half + search) {
            for x in (half - search)...(half + search) {
                let distance = hypot(CGFloat(x - half), CGFloat(y - half))
                guard distance <= searchRadius else { continue }
                let value = smoothed(x, y)
                if value > peak.value { peak = (x, y, value) }
            }
        }
        let signal = peak.value - background
        guard signal > max(0.001, 8 * mad) else { return nil }
        let threshold = max(4 * mad, 0.12 * signal)

        // Use the connected core, not unrelated bright pixels elsewhere in the cutout.
        let start = peak.y * side + peak.x
        guard light[start] - background > threshold else { return nil }
        var visited = [Bool](repeating: false, count: light.count)
        var core = [start]
        visited[start] = true
        var head = 0
        var sum = Double.zero
        var xSum = Double.zero
        var ySum = Double.zero
        while head < core.count {
            let i = core[head]
            head += 1
            let (x, y) = (i % side, i / side)
            let distanceSquared = (x - peak.x) * (x - peak.x) + (y - peak.y) * (y - peak.y)
            guard distanceSquared < aperture * aperture,
                rgba[y * rowFloats + columnOffset + 4 * x + 3] > 0.99
            else { return nil }
            let weight = Double(light[i] - background - threshold)
            sum += weight
            xSum += Double(x) * weight
            ySum += Double(y) * weight
            for neighbor in [i - 1, i + 1, i - side, i + side] where !visited[neighbor] {
                visited[neighbor] = true
                if light[neighbor] - background > threshold { core.append(neighbor) }
            }
        }
        guard core.count >= 4, sum > 0 else { return nil }
        let center = CGPoint(x: bounds.minX + xSum / sum + 0.5, y: bounds.maxY - ySum / sum - 0.5)
        guard hypot(center.x - seed.x, center.y - seed.y) <= searchRadius + 1 else { return nil }
        return center
    }
}
