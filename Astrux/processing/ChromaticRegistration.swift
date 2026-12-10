import CoreImage
import Foundation

nonisolated enum ChromaticRegistration {
    struct Shifts: Equatable {
        let red: SIMD2<Int>
        let blue: SIMD2<Int>
    }

    static func estimate(
        image: CIImage, stars: [CGPoint], context: CIContext, colorSpace: CGColorSpace
    ) throws -> Shifts {
        let side = 21
        let radius = 3
        var red: [SIMD2<Int>] = []
        var blue: [SIMD2<Int>] = []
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

    private static func shift(_ pixels: [Float], side: Int, channel: Int, radius: Int) -> SIMD2<Int>? {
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
        return best > 0.75 ? bestShift : nil
    }

    private static func consensus(_ shifts: [SIMD2<Int>]) -> SIMD2<Int>? {
        guard shifts.count >= 3 else { return nil }
        let xs = shifts.map(\.x).sorted()
        let ys = shifts.map(\.y).sorted()
        let median = SIMD2(xs[xs.count / 2], ys[ys.count / 2])
        guard shifts.filter({ abs($0.x - median.x) <= 1 && abs($0.y - median.y) <= 1 }).count >= 3 else {
            return nil
        }
        return median
    }

    static func apply(_ shifts: Shifts, to pixels: inout [Float], side: Int) {
        let original = pixels
        for y in 0..<side {
            for x in 0..<side {
                let p = 4 * (y * side + x)
                for (channel, shift) in [(0, shifts.red), (2, shifts.blue)] {
                    let sourceX = min(max(x + shift.x, 0), side - 1)
                    let sourceY = min(max(y + shift.y, 0), side - 1)
                    let source = 4 * (sourceY * side + sourceX)
                    let alpha = original[source + 3]
                    pixels[p + channel] = alpha > 0 ? original[source + channel] * original[p + 3] / alpha : 0
                }
            }
        }
    }
}
