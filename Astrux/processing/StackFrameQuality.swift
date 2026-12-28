import CoreImage

nonisolated struct StackFrameQuality {
    let fwhm: Float
    let hfd: Float
    let roundness: Float
    let snr: Float
    let concentration: Float
    let count: Int
    let alignmentP90: Float?

    init(
        fwhm: Float, hfd: Float, roundness: Float, snr: Float, concentration: Float, count: Int,
        alignmentP90: Float? = nil
    ) {
        self.fwhm = fwhm
        self.hfd = hfd
        self.roundness = roundness
        self.snr = snr
        self.concentration = concentration
        self.count = count
        self.alignmentP90 = alignmentP90
    }

    static func measure(
        _ image: CIImage, at stars: [CGPoint], context: CIContext, alignmentP90: Float? = nil
    ) -> Self? {
        let measurements = stars.prefix(64).compactMap { profile(in: image, at: $0, context: context) }
        guard measurements.count >= 3 else { return nil }
        func median(_ key: KeyPath<Profile, Float>) -> Float {
            StackPixelCombiner.quantile(measurements.map { $0[keyPath: key] }.sorted(), percentile: 0.5)
        }
        return Self(
            fwhm: median(\.fwhm), hfd: median(\.hfd), roundness: median(\.roundness),
            snr: median(\.snr), concentration: median(\.concentration), count: measurements.count,
            alignmentP90: alignmentP90)
    }

    private struct Profile {
        let fwhm: Float
        let hfd: Float
        let roundness: Float
        let snr: Float
        let concentration: Float
    }

    private static func profile(in image: CIImage, at point: CGPoint, context: CIContext) -> Profile? {
        let side = 21
        let bounds = CGRect(x: floor(point.x) - 10, y: floor(point.y) - 10, width: 21, height: 21)
        guard !Task.isCancelled, image.extent.contains(bounds) else { return nil }
        var pixels = [Float](repeating: 0, count: side * side * 4)
        context.render(
            image, toBitmap: &pixels, rowBytes: side * 16, bounds: bounds,
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let luma = StackPixelCombiner.luma
        let luminance = (0..<(side * side)).map { i -> Float in
            let offset = i * 4
            let rg = pixels[offset] * luma.x + pixels[offset + 1] * luma.y
            return rg + pixels[offset + 2] * luma.z
        }
        let border = luminance.indices.filter {
            let x = $0 % side - 10
            let y = $0 / side - 10
            return x * x + y * y >= 81
        }.map { luminance[$0] }
        let background = StackPixelCombiner.quantile(border.sorted(), percentile: 0.5)
        let mad = StackPixelCombiner.quantile(border.map { abs($0 - background) }.sorted(), percentile: 0.5)
        let noise = max(0.00001, 1.4826 * mad)
        let samples = luminance.indices.compactMap { i -> (x: Float, y: Float, flux: Float)? in
            let x = Float(i % side - 10)
            let y = Float(i / side - 10)
            let flux = luminance[i] - background
            guard x * x + y * y <= 64, flux > 2 * noise else { return nil }
            return (x, y, flux)
        }
        let flux = samples.reduce(Float.zero) { $0 + $1.flux }
        let peak = samples.map(\.flux).max() ?? 0
        guard samples.count >= 4, peak > 8 * noise, peak + background < 0.99 else { return nil }
        let centerX = samples.reduce(Float.zero) { $0 + $1.x * $1.flux } / flux
        let centerY = samples.reduce(Float.zero) { $0 + $1.y * $1.flux } / flux
        guard hypot(centerX, centerY) < 2 else { return nil }
        return shape(samples.map { ($0.x - centerX, $0.y - centerY, $0.flux) }, flux: flux, peak: peak, noise: noise)
    }

    private static func shape(
        _ samples: [(x: Float, y: Float, flux: Float)], flux: Float, peak: Float, noise: Float
    ) -> Profile? {
        var xx: Float = 0
        var yy: Float = 0
        var xy: Float = 0
        var radii: [(radius: Float, flux: Float)] = []
        for (x, y, weight) in samples {
            xx += x * x * weight
            yy += y * y * weight
            xy += x * y * weight
            radii.append((hypot(x, y), weight))
        }
        let spread = hypot(xx - yy, 2 * xy)
        let major = (xx + yy + spread) / (2 * flux)
        let minor = (xx + yy - spread) / (2 * flux)
        guard minor > 0, major.isFinite else { return nil }
        radii.sort { $0.radius < $1.radius }
        var cumulative: Float = 0
        let half = radii.first { sample in
            cumulative += sample.flux
            return cumulative >= flux / 2
        }
        let fwhm = 2.35482 * sqrt((major + minor) / 2)
        return Profile(
            fwhm: fwhm, hfd: max(0.5, 2 * (half?.radius ?? 0)), roundness: sqrt(minor / major),
            snr: peak / noise, concentration: flux / (fwhm * fwhm * noise))
    }

    func weight(_ method: StarProtection.Weighting) -> Float {
        switch method {
        case .none: 1
        case .weightedFWHM: sqrt(Float(count)) / fwhm
        // The concentration is proportional to signal / noise, and the best weight to its square.
        case .psfSignal: concentration * concentration
        }
    }

    private func value(_ metric: StarProtection.Metric) -> Float {
        switch metric {
        case .fwhm: 1 / fwhm
        case .weightedFWHM: weight(.weightedFWHM)
        case .roundness: roundness
        case .eccentricity: 1 - sqrt(max(0, 1 - roundness * roundness))
        case .hfd: 1 / hfd
        case .quality: Float(count) / hfd
        case .alignment:
            alignmentP90.map { $0.isFinite ? 1 / max($0, 0.1) : 0 } ?? 0
        case .rank, .custom: 0
        }
    }

    static func select(_ frames: [Self], using options: StarProtection) -> [Int] {
        let keep = max(2, Int(ceil(Double(frames.count) * Double(options.keepPercent) / 100)))
        guard keep < frames.count, !options.metrics.isEmpty else { return Array(frames.indices) }
        let order = StarProtection.Metric.allCases.filter { options.metrics.contains($0) }
        let scores = order.map { metric -> [Float] in
            switch metric {
            case .rank, .custom:
                let snr = normalized(frames.map(\.snr))
                let fwhm = normalized(frames.map { 1 / $0.fwhm })
                let count = normalized(frames.map { Float($0.count) })
                let weights =
                    metric == .rank
                    ? [40, 40, 20] : [options.snrWeight, options.fwhmWeight, options.countWeight]
                let total = Float(max(1, weights.reduce(0, +)))
                return frames.indices.map { i in
                    (Float(weights[0]) * snr[i] + Float(weights[1]) * fwhm[i] + Float(weights[2]) * count[i]) / total
                }
            default:
                return normalized(frames.map { $0.value(metric) })
            }
        }
        let total = frames.indices.map { i in scores.reduce(Float.zero) { $0 + $1[i] } }
        return total.indices.sorted { total[$0] == total[$1] ? $0 < $1 : total[$0] > total[$1] }
            .prefix(keep).sorted()
    }

    private static func normalized(_ values: [Float]) -> [Float] {
        guard let minimum = values.min(), let maximum = values.max(), maximum > minimum else {
            return values.map { _ in 0 }
        }
        return values.map { ($0 - minimum) / (maximum - minimum) }
    }
}
