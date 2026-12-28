import CoreImage
import Foundation

nonisolated enum ChromaticRegistration {
    struct Shifts: Equatable {
        let red: SIMD2<Float>
        let blue: SIMD2<Float>
    }

    static func estimate(
        image: CIImage, stars: [CGPoint], context: CIContext, colorSpace: CGColorSpace
    ) throws -> Shifts {
        let side = 21
        let radius = 3
        var red: [SIMD2<Float>] = []
        var blue: [SIMD2<Float>] = []
        for star in stars.prefix(100) {
            try Task.checkCancellation()
            guard star.x.isFinite, star.y.isFinite, (0...1).contains(star.x), (0...1).contains(star.y) else {
                continue
            }
            let x = image.extent.minX + star.x * image.extent.width
            let y = image.extent.maxY - star.y * image.extent.height
            let bounds = CGRect(x: floor(x) - 10, y: floor(y) - 10, width: CGFloat(side), height: CGFloat(side))
            guard image.extent.contains(bounds) else { continue }
            var pixels = [Float](repeating: 0, count: side * side * 4)
            context.render(
                image, toBitmap: &pixels, rowBytes: side * 16, bounds: bounds, format: .RGBAf,
                colorSpace: colorSpace)
            guard stride(from: 3, to: pixels.count, by: 4).allSatisfy({ pixels[$0] > 0.99 }),
                let redShift = shift(pixels, side: side, channel: 0, radius: radius),
                let blueShift = shift(pixels, side: side, channel: 2, radius: radius)
            else { continue }
            red.append(redShift)
            blue.append(blueShift)
        }
        guard let redShift = consensus(red), let blueShift = consensus(blue) else {
            throw SharpeningProcessor.Failure.insufficientChromaticStars
        }
        return Shifts(red: redShift, blue: blueShift)
    }

    private static func shift(_ pixels: [Float], side: Int, channel: Int, radius: Int) -> SIMD2<Float>? {
        let border = (0..<side).flatMap { x in [pixels[4 * x + 1], pixels[4 * ((side - 1) * side + x) + 1]] }
        let background = border.reduce(0, +) / Float(border.count)
        let center = side / 2
        var peak: Float = 0
        for y in -2...2 {
            for x in -2...2 {
                let i = (center + y) * side + center + x
                peak = max(peak, pixels[4 * i + 1])
            }
        }
        guard peak - background > 0.01, peak < 0.98 else { return nil }
        var best = -Float.infinity
        var bestShift = SIMD2<Int>(0, 0)
        for dy in -radius...radius {
            for dx in -radius...radius {
                var sumGreen: Float = 0
                var sumOther: Float = 0
                var sumGreenSquared: Float = 0
                var sumOtherSquared: Float = 0
                var sumCross: Float = 0
                for y in radius..<(side - radius) {
                    for x in radius..<(side - radius) {
                        let green = pixels[4 * (y * side + x) + 1]
                        let other = pixels[4 * ((y + dy) * side + x + dx) + channel]
                        sumGreen += green
                        sumOther += other
                        sumGreenSquared += green * green
                        sumOtherSquared += other * other
                        sumCross += green * other
                    }
                }
                let count = Float((side - 2 * radius) * (side - 2 * radius))
                let covariance = sumCross - sumGreen * sumOther / count
                let varianceGreen = sumGreenSquared - sumGreen * sumGreen / count
                let varianceOther = sumOtherSquared - sumOther * sumOther / count
                guard varianceGreen > 0.00001, varianceOther > 0.00001 else { continue }
                let score = covariance / sqrt(varianceGreen * varianceOther)
                if score > best {
                    best = score
                    bestShift = SIMD2(dx, dy)
                }
            }
        }
        guard best > 0.75 else { return nil }
        // The best whole-pixel shift is only a starting point; the two light centers give the fraction.
        let middle = SIMD2(repeating: Float(center))
        guard let green = lightCenter(pixels, side: side, channel: 1, start: middle),
            let other = lightCenter(pixels, side: side, channel: channel, start: middle + SIMD2<Float>(bestShift))
        else { return nil }
        let shift = other - green
        let correction = shift - SIMD2<Float>(bestShift)
        return max(abs(correction.x), abs(correction.y)) <= 1 ? shift : nil
    }

    /// The center of a star under a Gaussian window that follows it, so neighbors and noise far away have no pull.
    private static func lightCenter(
        _ pixels: [Float], side: Int, channel: Int, start: SIMD2<Float>
    ) -> SIMD2<Float>? {
        let border = (0..<side).flatMap { i in
            [i, (side - 1) * side + i, i * side, i * side + side - 1].map { pixels[4 * $0 + channel] }
        }
        let background = StackPixelCombiner.quantile(border.sorted(), percentile: 0.5)
        var center = start
        for _ in 0..<20 {
            var total: Float = 0
            var offset = SIMD2<Float>.zero
            for y in 0..<side {
                for x in 0..<side {
                    let delta = SIMD2(Float(x), Float(y)) - center
                    let window = exp(-(delta * delta).sum() / 8)
                    let light = window * (pixels[4 * (y * side + x) + channel] - background)
                    total += light
                    offset += light * delta
                }
            }
            guard total > 0 else { return nil }
            // The window pulls a star of similar width about halfway back, so take a larger step.
            let step = 1.5 * offset / total
            center += step
            guard abs(center.x - start.x) <= 3, abs(center.y - start.y) <= 3 else { return nil }
            if max(abs(step.x), abs(step.y)) < 0.001 { return center }
        }
        return center
    }

    private static func consensus(_ shifts: [SIMD2<Float>]) -> SIMD2<Float>? {
        guard shifts.count >= 3 else { return nil }
        let median = SIMD2(
            StackPixelCombiner.quantile(shifts.map(\.x).sorted(), percentile: 0.5),
            StackPixelCombiner.quantile(shifts.map(\.y).sorted(), percentile: 0.5))
        guard shifts.filter({ abs($0.x - median.x) <= 1 && abs($0.y - median.y) <= 1 }).count >= 3 else {
            return nil
        }
        return median
    }

    static func apply(_ shifts: Shifts, to pixels: inout [Float], side: Int) {
        let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        for (channel, shift) in [(0, shifts.red), (2, shifts.blue)] {
            let plane = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }
            let color = shifted(plane, by: shift, side: side)
            let coverage = shifted(alpha, by: shift, side: side)
            for index in alpha.indices {
                pixels[4 * index + channel] =
                    coverage[index] > 0.5 ? color[index] * alpha[index] / coverage[index] : 0
            }
        }
    }

    /// Reads every pixel at `position + shift` with cubic interpolation, first along rows and then along columns.
    private static func shifted(_ plane: [Float], by shift: SIMD2<Float>, side: Int) -> [Float] {
        func taps(_ shift: Float) -> (base: Int, weights: SIMD4<Float>) {
            let base = floor(shift)
            let t = shift - base
            let weights = SIMD4(
                ((-0.5 * t + 1) * t - 0.5) * t, (1.5 * t - 2.5) * t * t + 1,
                ((-1.5 * t + 2) * t + 0.5) * t, (0.5 * t - 0.5) * t * t)
            return (Int(base), weights)
        }
        func position(_ value: Int) -> Int { min(max(value, 0), side - 1) }
        let horizontal = taps(shift.x)
        let vertical = taps(shift.y)
        var rows = plane
        for x in 0..<side {
            let sources = (0..<4).map { position(x + horizontal.base + $0 - 1) }
            for y in 0..<side {
                let row = y * side
                let values = SIMD4(
                    plane[row + sources[0]], plane[row + sources[1]], plane[row + sources[2]], plane[row + sources[3]])
                rows[row + x] = (horizontal.weights * values).sum()
            }
        }
        var result = rows
        for y in 0..<side {
            let sources = (0..<4).map { position(y + vertical.base + $0 - 1) * side }
            for x in 0..<side {
                let values = SIMD4(
                    rows[sources[0] + x], rows[sources[1] + x], rows[sources[2] + x], rows[sources[3] + x])
                result[y * side + x] = (vertical.weights * values).sum()
            }
        }
        return result
    }
}
