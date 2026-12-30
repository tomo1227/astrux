import Foundation

nonisolated enum StackRejection {
    static func percentileMean(_ sorted: ArraySlice<Float>, width: Double) -> Float {
        let center = median(sorted)
        let radius = width * abs(center)
        let kept = within(sorted, low: center - radius, high: center + radius)
        return kept.isEmpty ? Float(center) : mean(kept)
    }

    /// The linear width of one tone of a gamma-encoded photo, such as `encodedStep` 1/255 for 8 bits.
    ///
    /// Rounding alone can move a value and the median one tone apart, so a narrower limit would reject good values
    /// whenever most photos agree on a tone and the measured spread is zero.
    static func toneWidth(at level: Double, encodedStep: Double) -> Double {
        guard encodedStep > 0 else { return 0 }
        // The derivative of the sRGB decoding curve, with some room for photos matched to a different background.
        let slope = level <= 0.0031308 ? 1 / 12.92 : 2.4 / 1.055 * pow(level, 1.4 / 2.4)
        return 1.1 * slope * encodedStep
    }

    static func madMean(
        _ sorted: ArraySlice<Float>, k: Double, encodedStep: Double = 0, scratch: inout [Float]
    ) -> Float {
        var values = sorted
        for _ in 0..<5 where values.count >= 3 {
            let center = median(values)
            for (index, value) in values.enumerated() {
                scratch[index] = Float(abs(Double(value) - center))
            }
            scratch.withUnsafeMutableBufferPointer { $0[..<values.count].sort() }
            let radius = max(
                k * 1.4826 * median(scratch[..<values.count]), toneWidth(at: center, encodedStep: encodedStep))
            let kept = within(values, low: center - radius, high: center + radius)
            guard !kept.isEmpty, kept.count < values.count else { break }
            values = kept
        }
        return mean(values)
    }

    static func medianSigmaMean(_ sorted: ArraySlice<Float>, k: Double, scratch: inout [Float]) -> Float {
        let count = sorted.count
        guard count >= 3 else { return mean(sorted) }
        for (index, value) in sorted.enumerated() { scratch[index] = value }
        for _ in 0..<5 {
            let values = scratch[..<count]
            let center = median(values)
            let radius = k * deviation(values)
            let kept = within(values, low: center - radius, high: center + radius)
            guard kept.count < count else { break }
            let start = kept.startIndex
            let end = kept.endIndex
            for index in 0..<start { scratch[index] = Float(center) }
            for index in end..<count { scratch[index] = Float(center) }
            scratch.withUnsafeMutableBufferPointer { $0[..<count].sort() }
        }
        return mean(scratch[..<count])
    }

    static func winsorizedMean(_ sorted: ArraySlice<Float>, k: Double, encodedStep: Double = 0) -> Float {
        var values = sorted
        for _ in 0..<5 where values.count >= 3 {
            let center = median(values)
            let scale = winsorizedScale(values, center: center, initialScale: deviation(values))
            let radius = max(k * scale, toneWidth(at: center, encodedStep: encodedStep))
            let kept = within(values, low: center - radius, high: center + radius)
            guard !kept.isEmpty, kept.count < values.count else { break }
            values = kept
        }
        return mean(values)
    }

    static func linearFitMean(_ sorted: ArraySlice<Float>, k: Double, scratch: inout [Float]) -> Float {
        var count = sorted.count
        guard count >= 4 else { return mean(sorted) }
        for (index, value) in sorted.enumerated() { scratch[index] = value }
        for _ in 0..<5 where count >= 4 {
            let n = Double(count)
            let middle = (n - 1) / 2
            var sum = 0.0
            var covariance = 0.0
            for index in 0..<count {
                let value = Double(scratch[index])
                sum += value
                covariance += (Double(index) - middle) * value
            }
            let center = sum / n
            let slope = covariance / (n * (n * n - 1) / 12)
            func residual(_ index: Int, _ value: Float) -> Double {
                abs(Double(value) - (center + slope * (Double(index) - middle)))
            }
            var error = 0.0
            for index in 0..<count { error += residual(index, scratch[index]) }
            let threshold = k * error / n
            // A tiny numerical floor prevents rejecting an otherwise exact line.
            guard threshold > max(abs(center), abs(slope) * n) * 1e-12 else { break }
            var remaining = 0
            for index in 0..<count where residual(index, scratch[index]) <= threshold { remaining += 1 }
            guard remaining > 0, remaining < count else { break }
            var write = 0
            for index in 0..<count where residual(index, scratch[index]) <= threshold {
                scratch[write] = scratch[index]
                write += 1
            }
            count = remaining
        }
        return mean(scratch[..<count])
    }

    static func esdMean(_ sorted: ArraySlice<Float>, critical: [Double]) -> Float {
        var candidates = sorted
        var accepted = sorted
        let maximumOutliers = sorted.count / 5
        guard maximumOutliers > 0 else { return mean(sorted) }
        var stats = statistics(candidates)
        // Rosner's test selects the last significant step, even if an earlier step was insignificant.
        for _ in 0..<maximumOutliers {
            let n = candidates.count
            guard stats.squared > 0 else { break }
            let low = stats.mean - Double(candidates[candidates.startIndex])
            let high = Double(candidates[candidates.endIndex - 1]) - stats.mean
            let distance = max(low, high)
            candidates = low > high ? candidates.dropFirst() : candidates.dropLast()
            if distance / sqrt(stats.squared / Double(n - 1)) > critical[n] { accepted = candidates }
            let squared = stats.squared - distance * distance * Double(n) / Double(n - 1)
            if squared <= stats.squared * 1e-8 {
                stats = statistics(candidates)
            } else {
                stats = (stats.mean + (low > high ? distance : -distance) / Double(n - 1), squared)
            }
        }
        return mean(accepted)
    }

    static func esdCriticalValues(upTo count: Int) -> [Double] {
        var critical = [Double](repeating: 0, count: count + 1)
        guard count >= 3 else { return critical }
        for size in 3...count {
            let n = Double(size)
            let degrees = n - 2
            // Invert the two-sided Student t tail for alpha / n before deriving Rosner's threshold.
            let probability = 0.05 / n
            var low = 0.0
            var high = 1.0
            for _ in 0..<45 {
                let mid = (low + high) / 2
                if regularizedBeta(mid, degrees / 2, 0.5) < probability {
                    low = mid
                } else {
                    high = mid
                }
            }
            critical[size] = (n - 1) * sqrt((1 - (low + high) / 2) / n)
        }
        return critical
    }

    private static func regularizedBeta(_ x: Double, _ a: Double, _ b: Double) -> Double {
        x > (a + 1) / (a + b + 2) ? 1 - betaTail(1 - x, b, a) : betaTail(x, a, b)
    }

    private static func betaTail(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let leading = exp(lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log1p(-x))
        // Modified Lentz evaluation of the incomplete beta continued fraction.
        let tiny = 1e-30
        func nonzero(_ x: Double) -> Double { abs(x) < tiny ? copysign(tiny, x) : x }
        var c = 1.0
        var d = 1 / nonzero(1 - (a + b) * x / (a + 1))
        var fraction = d
        for step in 1...200 {
            let m = Double(step)
            let even = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m))
            let odd = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1))
            d = 1 / nonzero(1 + even * d)
            c = nonzero(1 + even / c)
            fraction *= d * c
            d = 1 / nonzero(1 + odd * d)
            c = nonzero(1 + odd / c)
            let change = d * c
            fraction *= change
            if abs(change - 1) < 1e-13 { break }
        }
        return leading * fraction / a
    }

    private static func within(_ sorted: ArraySlice<Float>, low: Double, high: Double) -> ArraySlice<Float> {
        var values = sorted
        while let first = values.first, Double(first) < low { values = values.dropFirst() }
        while let last = values.last, Double(last) > high { values = values.dropLast() }
        return values
    }

    private static func median(_ sorted: ArraySlice<Float>) -> Double {
        let middle = sorted.startIndex + sorted.count / 2
        let upper = Double(sorted[middle])
        return sorted.count.isMultiple(of: 2) ? (upper + Double(sorted[middle - 1])) / 2 : upper
    }

    private static func mean(_ values: ArraySlice<Float>) -> Float {
        Float(values.reduce(0.0) { $0 + Double($1) } / Double(values.count))
    }

    private static func statistics(
        _ values: ArraySlice<Float>, clamping bounds: ClosedRange<Double>? = nil
    ) -> (mean: Double, squared: Double) {
        var mean = 0.0
        var squared = 0.0
        for (index, value) in values.enumerated() {
            let sample = bounds.map { min(max(Double(value), $0.lowerBound), $0.upperBound) } ?? Double(value)
            let difference = sample - mean
            mean += difference / Double(index + 1)
            squared += difference * (sample - mean)
        }
        return (mean, max(0, squared))
    }

    private static func deviation(_ values: ArraySlice<Float>, clamping bounds: ClosedRange<Double>? = nil) -> Double {
        sqrt(statistics(values, clamping: bounds).squared / Double(values.count - 1))
    }

    private static func winsorizedScale(
        _ values: ArraySlice<Float>, center: Double, initialScale: Double
    ) -> Double {
        var scale = initialScale
        var radius = Double.infinity
        var lower = 0
        var upper = values.count
        var middleSum = 0.0
        var middleSquared = 0.0
        for value in values {
            let difference = Double(value) - center
            middleSum += difference
            middleSquared += difference * difference
        }

        for _ in 0..<25 where scale > 0 {
            radius = min(radius, 1.5 * scale)
            while lower < upper {
                let difference = Double(values[values.startIndex + lower]) - center
                guard difference < -radius else { break }
                middleSum -= difference
                middleSquared -= difference * difference
                lower += 1
            }
            while upper > lower {
                let difference = Double(values[values.startIndex + upper - 1]) - center
                guard difference > radius else { break }
                middleSum -= difference
                middleSquared -= difference * difference
                upper -= 1
            }

            let lowCount = lower
            let highCount = values.count - upper
            let sum = middleSum + Double(highCount - lowCount) * radius
            let squared = middleSquared + Double(lowCount + highCount) * radius * radius
            let count = Double(values.count)
            let updated = 1.134 * sqrt(max(0, squared - sum * sum / count) / Double(values.count - 1))
            let converged = abs(updated - scale) <= 0.0005 * scale
            scale = updated
            if converged { break }
        }
        return scale
    }
}
