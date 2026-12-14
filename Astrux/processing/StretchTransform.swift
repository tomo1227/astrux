import Accelerate
import Foundation

nonisolated enum StretchTransform {
    enum Method: String, CaseIterable, Codable, Sendable {
        case autoMTF = "自動MTF"
        case manualMTF = "手動MTF"
        case asinh = "Asinh"
        case histogram = "ヒストグラム"
        case clahe = "局所コントラスト（CLAHE）"
    }

    struct Parameters: Codable, Equatable, Sendable {
        var method: Method = .autoMTF
        var midtones: Double = 0.5
        var blackPoint: Double = 0.0
        var whitePoint: Double = 1.0
        var stretchFactor: Double = 10
        var gamma: Double = 1.0
        var claheTileCount: Int = 8
        var claheClipLimit: Double = 3.0
        var claheStrength: Double = 0.7
        var autoTargetMedian: Double = 0.25

        var resolvedMethod: Method { method == .autoMTF ? .manualMTF : method }

        static func estimated(
            from samples: [Float], targetMedian: Double = 0.25
        ) -> Parameters {
            var parameters = Parameters()
            parameters.method = .autoMTF
            parameters.autoTargetMedian = targetMedian
            let estimated = autoStretchParameters(
                samples: samples, targetMedian: Float(targetMedian))
            parameters.blackPoint = Double(estimated.blackPoint)
            parameters.midtones = Double(estimated.midtones)
            parameters.whitePoint = Double(estimated.whitePoint)
            return parameters
        }
    }

    enum Failure: Error, Equatable {
        case invalidParameters
    }

    // MARK: - MTF (Siril mtf.c)

    /// Midtones Transfer Function. `x <= blackPoint` maps to 0, `x >= whitePoint` maps to 1,
    /// and the interval between them is reshaped so that the input equal to `midtones`
    /// maps to 0.5. `MTF(0.5, 0.5, 0, 1)` is the identity.
    static func mtf(
        _ x: Float, midtones: Float, blackPoint: Float, whitePoint: Float
    ) -> Float {
        if x <= blackPoint { return 0 }
        if x >= whitePoint { return 1 }
        let range = whitePoint - blackPoint
        guard range > 0, midtones > 0, midtones < 1 else { return x }
        let xp = (x - blackPoint) / range
        let numerator = (midtones - 1) * xp
        let denominator = (2 * midtones - 1) * xp - midtones
        guard denominator != 0 else { return 1 }
        let value = numerator / denominator
        return min(1, max(0, value))
    }

    // MARK: - Asinh stretch (Siril asinh.c)

    /// Inverse hyperbolic sine stretch of a single channel value already normalized to 0...1.
    /// `f(x) = asinh(stretchFactor * x) / asinh(stretchFactor)` so that `f(1) == 1`.
    static func asinhStretch(_ x: Float, stretchFactor: Float, blackPoint: Float) -> Float {
        guard x.isFinite else { return 0 }
        let prime = max(0, (x - blackPoint) / max(1e-12, 1 - blackPoint))
        guard stretchFactor > 0 else { return prime }
        let scale = asinh(stretchFactor)
        guard scale > 0 else { return prime }
        return min(1, max(0, asinh(stretchFactor * prime) / scale))
    }

    /// Asinh stretch preserving RGB color balance: the tone curve is derived from the
    /// luminance and applied uniformly to all channels, with Siril's RESCALE protection
    /// against clipped star colors.
    static func asinhStretchRGB(
        _ red: Float, _ green: Float, _ blue: Float, stretchFactor: Float,
        blackPoint: Float, luma: SIMD3<Float>
    ) -> (Float, Float, Float) {
        guard stretchFactor > 0 else {
            let offset = max(1e-12, 1 - blackPoint)
            return (
                clamp01((red - blackPoint) / offset),
                clamp01((green - blackPoint) / offset),
                clamp01((blue - blackPoint) / offset)
            )
        }
        let scale = asinh(stretchFactor)
        guard scale > 0 else { return (clamp01(red), clamp01(green), clamp01(blue)) }
        let offset = max(1e-12, 1 - blackPoint)
        // The tone curve is driven by the luminance so that all channels share one scale
        // factor and the color ratio between them is preserved.
        let luminance = red * luma.x + green * luma.y + blue * luma.z
        let x = clamp01((luminance - blackPoint) / offset)
        let k: Float
        if x == 0 {
            k = 0
        } else {
            k = asinh(stretchFactor * x) / (x * scale)
        }
        var prime = SIMD3<Float>(
            max(0, (red - blackPoint) / offset),
            max(0, (green - blackPoint) / offset),
            max(0, (blue - blackPoint) / offset)
        )
        prime = prime * k
        // RESCALE: if any channel would exceed 1 the star would lose its color when
        // clamped, so divide all channels by the maximum to preserve the hue.
        let maximum = max(prime.x, prime.y, prime.z)
        if maximum > 1 {
            prime = prime / maximum
        }
        return (clamp01(prime.x), clamp01(prime.y), clamp01(prime.z))
    }

    // MARK: - Histogram stretch (linear + gamma)

    /// Remaps the input range `blackPoint...whitePoint` linearly to 0...1 and applies a
    /// gamma correction afterwards (`gamma < 1` lifts shadows, `gamma > 1` deepens them).
    static func histogramStretch(
        _ x: Float, blackPoint: Float, whitePoint: Float, gamma: Float
    ) -> Float {
        guard x.isFinite else { return 0 }
        let range = whitePoint - blackPoint
        guard range > 0 else { return x >= whitePoint ? 1 : 0 }
        let normalized = clamp01((x - blackPoint) / range)
        guard normalized > 0, gamma > 0, gamma != 1 else { return normalized }
        return clamp01(pow(normalized, 1 / gamma))
    }

    // MARK: - CLAHE (luminance only, setiastrosuitepro clahe.py)

    private static let histogramBins = 256

    /// Contrast Limited Adaptive Histogram Equalization applied to the luminance of
    /// `pixels` (RGBA premultiplied floats, `side * side` pixels). The delta between the
    /// equalized and the original luminance is scaled by `strength` and added back to the
    /// RGB channels, so colors stay unchanged. Tiles are blended bilinearly to avoid seams.
    static func applyCLAHE(
        _ pixels: inout [Float], side: Int, tileCount: Int, clipLimit: Float, strength: Float,
        luma: SIMD3<Float>
    ) {
        guard side > 0, pixels.count >= side * side * 4 else { return }
        let tiles = max(1, min(16, tileCount))
        let count = side * side
        var luminance = [Float](repeating: 0, count: count)
        for i in 0..<count {
            luminance[i] = luminanceValue(pixels, index: i, luma: luma)
        }
        let tileMaps = tileLookupTables(
            luminance: luminance, side: side, tileCount: tiles, clipLimit: clipLimit)
        for i in 0..<count {
            let x = i % side
            let y = i / side
            let equalized = sampleLookupTables(
                tileMaps: tileMaps, x: x, y: y, side: side, tileCount: tiles, value: luminance[i])
            let original = luminance[i]
            let delta = (equalized - original) * max(0, min(1, strength)) * pixels[i * 4 + 3]
            guard delta.isFinite else { continue }
            for channel in 0..<3 { pixels[i * 4 + channel] += delta }
        }
    }

    private static func luminanceValue(_ pixels: [Float], index: Int, luma: SIMD3<Float>) -> Float {
        let p = index * 4
        let alpha = pixels[p + 3]
        guard alpha > 0 else { return 0 }
        let rg = pixels[p] * luma.x + pixels[p + 1] * luma.y
        let b = pixels[p + 2] * luma.z
        return clamp01((rg + b) / alpha)
    }

    /// Builds one 256-entry lookup table per tile from the clipped histogram CDF.
    private static func tileLookupTables(
        luminance: [Float], side: Int, tileCount: Int, clipLimit: Float
    ) -> [[Float]] {
        let tileWidth = max(1, Int((Float(side) / Float(tileCount)).rounded(.up)))
        let tileHeight = tileWidth
        var maps = [[Float]](
            repeating: [Float](repeating: 0, count: histogramBins), count: tileCount * tileCount)
        for tileY in 0..<tileCount {
            for tileX in 0..<tileCount {
                let xStart = tileX * tileWidth
                let yStart = tileY * tileHeight
                let xEnd = min(side, xStart + tileWidth)
                let yEnd = min(side, yStart + tileHeight)
                var histogram = [Int](repeating: 0, count: histogramBins)
                var total = 0
                for y in yStart..<yEnd {
                    for x in xStart..<xEnd {
                        let value = luminance[y * side + x]
                        let bin = histogramBin(value)
                        histogram[bin] += 1
                        total += 1
                    }
                }
                let index = tileY * tileCount + tileX
                maps[index] = equalizationTable(
                    histogram: histogram, total: total, clipLimit: clipLimit)
            }
        }
        return maps
    }

    /// CDF scaled to 0...1 with the clip cap applied as a whole pixel count and the
    /// clipped excess redistributed evenly (batch + residual stride, per setiastro).
    private static func equalizationTable(
        histogram: [Int], total: Int, clipLimit: Float
    ) -> [Float] {
        guard total > 0 else {
            return (0..<histogramBins).map { Float($0) / Float(histogramBins - 1) }
        }
        var clipped = histogram
        var cap = Int(clipLimit * Float(total) / Float(histogramBins))
        cap = max(cap, 1)
        var excess = 0
        for bin in 0..<histogramBins where clipped[bin] > cap {
            excess += clipped[bin] - cap
            clipped[bin] = cap
        }
        if excess > 0 {
            let batch = excess / histogramBins
            if batch > 0 {
                for bin in 0..<histogramBins { clipped[bin] += batch }
            }
            var residual = excess - batch * histogramBins
            if residual > 0 {
                let step = max(histogramBins / max(residual, 1), 1)
                var bin = 0
                while residual > 0, bin < histogramBins {
                    clipped[bin] += 1
                    bin += step
                    residual -= 1
                }
            }
        }
        var table = [Float](repeating: 0, count: histogramBins)
        var cumulative = 0
        for bin in 0..<histogramBins {
            cumulative += clipped[bin]
            table[bin] = Float(cumulative) / Float(total)
        }
        return table
    }

    /// Bilinear blend of the four surrounding tile lookup tables.
    private static func sampleLookupTables(
        tileMaps: [[Float]], x: Int, y: Int, side: Int, tileCount: Int, value: Float
    ) -> Float {
        let tileWidth = max(1, Int((Float(side) / Float(tileCount)).rounded(.up)))
        let tileHeight = tileWidth
        let centerX = x / tileWidth
        let centerY = y / tileHeight
        let bin = histogramBin(value)
        let fractionX = Float(x - centerX * tileWidth) / Float(tileWidth)
        let fractionY = Float(y - centerY * tileHeight) / Float(tileHeight)
        func table(_ tileX: Int, _ tileY: Int) -> [Float] {
            let clampedX = min(tileCount - 1, max(0, tileX))
            let clampedY = min(tileCount - 1, max(0, tileY))
            return tileMaps[clampedY * tileCount + clampedX]
        }
        let topLeft = table(centerX, centerY)[bin]
        let topRight = table(centerX + 1, centerY)[bin]
        let bottomLeft = table(centerX, centerY + 1)[bin]
        let bottomRight = table(centerX + 1, centerY + 1)[bin]
        let top = topLeft + (topRight - topLeft) * fractionX
        let bottom = bottomLeft + (bottomRight - bottomLeft) * fractionX
        return clamp01(top + (bottom - top) * fractionY)
    }

    // MARK: - Auto stretch estimation (DSS mtfstretch.cpp)

    struct AutoStretchParameters: Equatable, Sendable {
        var blackPoint: Float = 0
        var midtones: Float = 0.5
        var whitePoint: Float = 1
    }

    /// Estimates MTF parameters from luminance samples (DSS mtfstretch.cpp):
    /// the shadow clipping uses the median and the median absolute deviation, and the
    /// midtones value is solved so that the stretched median lands on `targetMedian`.
    static func autoStretchParameters(
        samples: [Float], targetMedian: Float = 0.25
    ) -> AutoStretchParameters {
        let values = samples.filter { $0.isFinite && $0 >= 0 && $0 <= 1 }
        guard values.count >= 8 else { return AutoStretchParameters() }
        var sorted = values
        sorted.sort()
        let median = StackPixelCombiner.quantile(sorted, percentile: 0.5)
        let medianAbsoluteDeviation = medianDeviation(sorted, median: median)
        // Shadow clipping: median minus a few sigma of noise (sigma ≈ 1.4826 * MAD).
        let blackPoint = max(0, median - 2.5 * 1.4826 * medianAbsoluteDeviation)
        let normalized = (median - blackPoint) / max(1e-6, 1 - blackPoint)
        guard normalized > 0, normalized < 1 else {
            return AutoStretchParameters(blackPoint: blackPoint)
        }
        // Solve MTF(midtones) of the normalized median = target median. Inverting
        // V = ((m - 1) * n) / ((2m - 1) * n - m) for m gives m = n * (1 - t) / (n * (1 - 2t) + t).
        let denominator = normalized * (1 - 2 * targetMedian) + targetMedian
        var midtones: Float
        if abs(denominator) < 1e-9 {
            midtones = 0.5
        } else {
            midtones = normalized * (1 - targetMedian) / denominator
        }
        if !midtones.isFinite || midtones <= 0.0001 || midtones >= 0.9999 {
            midtones = 0.5
        }
        return AutoStretchParameters(
            blackPoint: blackPoint, midtones: min(0.9999, max(0.0001, midtones)), whitePoint: 1)
    }

    /// Median absolute deviation via a second sort of the absolute deviations.
    private static func medianDeviation(_ sorted: [Float], median: Float) -> Float {
        var deviations = sorted.map { abs($0 - median) }
        deviations.sort()
        return StackPixelCombiner.quantile(deviations, percentile: 0.5)
    }

    /// Subsamples at most 250,000 luminance samples from an RGBA float buffer.
    static func luminanceSamples(
        _ pixels: [Float], width: Int, height: Int, luma: SIMD3<Float>
    ) -> [Float] {
        let count = width * height
        guard count > 0, pixels.count >= count * 4 else { return [] }
        let maximumSamples = 250_000
        let stride = max(1, count / maximumSamples)
        var samples: [Float] = []
        samples.reserveCapacity(count / stride + 1)
        var index = 0
        while index < count {
            let p = index * 4
            let alpha = pixels[p + 3]
            if alpha > 0 {
                let rg = pixels[p] * luma.x + pixels[p + 1] * luma.y
                let b = pixels[p + 2] * luma.z
                let value = clamp01((rg + b) / alpha)
                if value.isFinite { samples.append(value) }
            }
            index += stride
        }
        return samples
    }

    static func histogramBin(_ value: Float) -> Int {
        min(histogramBins - 1, max(0, Int(value * Float(histogramBins - 1) + 0.5)))
    }

    static func clamp01(_ value: Float) -> Float {
        min(1, max(0, value))
    }
}
