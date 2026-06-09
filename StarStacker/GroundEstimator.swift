//
//  GroundEstimator.swift
//  StarStacker
//

import UIKit
import CoreImage

struct GroundEstimator {
    nonisolated static func estimateGroundBoundary(from image: UIImage, pointCount: Int, variant: Int) -> GroundEstimate? {
        guard let cgImage = makeCGImage(from: image) else { return nil }

        let mode = variant % 3

        let width = 320
        let ratio = Double(cgImage.height) / Double(max(cgImage.width, 1))
        let height = min(max(Int(Double(width) * ratio), 180), 480)

        var rgba = [UInt8](repeating: 0, count: width * height * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var luminance = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Double(rgba[i])
                let g = Double(rgba[i + 1])
                let b = Double(rgba[i + 2])
                luminance[y * width + x] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
        }

        let yStart = Int(Double(height) * 0.18)
        let yEnd = Int(Double(height) * 0.95)
        guard yStart + 2 < yEnd else { return nil }

        let rangeCount = yEnd - yStart
        guard rangeCount > 8 else { return nil }

        let prefixHeight = height + 1
        var columnPrefix = [Double](repeating: 0, count: width * prefixHeight)
        for x in 0..<width {
            let base = x * prefixHeight
            columnPrefix[base] = 0
            for y in 0..<height {
                columnPrefix[base + y + 1] = columnPrefix[base + y] + luminance[y * width + x]
            }
        }

        func columnAverage(x: Int, y0: Int, y1: Int) -> Double {
            let lo = max(0, min(y0, height - 1))
            let hi = max(lo + 1, min(y1, height))
            let base = x * prefixHeight
            let sum = columnPrefix[base + hi] - columnPrefix[base + lo]
            return sum / Double(hi - lo)
        }

        var scores = [Double](repeating: 0, count: width * rangeCount)
        for x in 0..<width {
            for r in 0..<rangeCount {
                let y = yStart + r

                let up = luminance[(y - 1) * width + x]
                let down = luminance[(y + 1) * width + x]
                let verticalEdge = abs(down - up)

                let leftValue = x > 0 ? luminance[y * width + (x - 1)] : luminance[y * width + x]
                let rightValue = x + 1 < width ? luminance[y * width + (x + 1)] : luminance[y * width + x]
                let horizontalPenalty = abs(rightValue - leftValue)

                let skyAvg = columnAverage(x: x, y0: y - 14, y1: y - 2)
                let groundAvg = columnAverage(x: x, y0: y + 2, y1: y + 15)
                let regionContrast = abs(skyAvg - groundAvg)

                let profileBias: Double
                switch mode {
                case 1:
                    profileBias = Double(yEnd - y) / Double(rangeCount) * 0.9
                case 2:
                    profileBias = Double(y - yStart) / Double(rangeCount) * 0.9
                default:
                    profileBias = 0
                }

                let score = verticalEdge * 1.15 + regionContrast * 0.85 - horizontalPenalty * 0.25 + profileBias
                scores[x * rangeCount + r] = score
            }
        }

        let expectedCenter: Double
        switch mode {
        case 1: expectedCenter = 0.56
        case 2: expectedCenter = 0.68
        default: expectedCenter = 0.62
        }
        let expectedY = expectedCenter * Double(height)

        let smoothPenalty: Double
        switch mode {
        case 1: smoothPenalty = 0.58
        case 2: smoothPenalty = 0.82
        default: smoothPenalty = 0.70
        }
        let priorWeight = 0.015
        let maxJump = 8

        var dpPrev = [Double](repeating: -Double.greatestFiniteMagnitude, count: rangeCount)
        var dpCurr = [Double](repeating: -Double.greatestFiniteMagnitude, count: rangeCount)
        var parent = [Int16](repeating: 0, count: width * rangeCount)

        for r in 0..<rangeCount {
            let y = Double(yStart + r)
            let priorPenalty = abs(y - expectedY) * priorWeight
            dpPrev[r] = scores[r] - priorPenalty
        }

        for x in 1..<width {
            for r in 0..<rangeCount {
                let y = Double(yStart + r)
                let priorPenalty = abs(y - expectedY) * priorWeight

                let start = max(0, r - maxJump)
                let end = min(rangeCount - 1, r + maxJump)

                var bestValue = -Double.greatestFiniteMagnitude
                var bestIndex = start

                for previous in start...end {
                    let continuity = abs(previous - r)
                    let candidate = dpPrev[previous] - Double(continuity) * smoothPenalty
                    if candidate > bestValue {
                        bestValue = candidate
                        bestIndex = previous
                    }
                }

                dpCurr[r] = bestValue + scores[x * rangeCount + r] - priorPenalty
                parent[x * rangeCount + r] = Int16(bestIndex)
            }

            swap(&dpPrev, &dpCurr)
            dpCurr = [Double](repeating: -Double.greatestFiniteMagnitude, count: rangeCount)
        }

        guard let endPair = dpPrev.enumerated().max(by: { $0.element < $1.element }) else {
            return fallbackRowBasedEstimate(cgImage: cgImage, pointCount: pointCount, variant: variant)
        }

        var bestR = endPair.offset
        var path = [Int](repeating: 0, count: width)
        path[width - 1] = bestR
        for x in stride(from: width - 1, to: 0, by: -1) {
            let p = Int(parent[x * rangeCount + bestR])
            bestR = min(max(p, 0), rangeCount - 1)
            path[x - 1] = bestR
        }

        let rawPathScores = path.enumerated().map { x, r in
            scores[x * rangeCount + r]
        }
        let meanConfidence = rawPathScores.reduce(0, +) / Double(width)
        let contrast = standardDeviation(luminance) / 255.0
        let baseThreshold = max(1.6, 3.0 - contrast * 1.6)
        let threshold: Double
        switch mode {
        case 1: threshold = baseThreshold * 0.90
        case 2: threshold = baseThreshold * 1.08
        default: threshold = baseThreshold
        }

        if meanConfidence < threshold {
            return fallbackRowBasedEstimate(cgImage: cgImage, pointCount: pointCount, variant: variant)
        }

        let detected = path.map { Double(yStart + $0) }
        let medianRadius = mode == 2 ? 2 : 3
        let averageRadius = mode == 1 ? 10 : (mode == 2 ? 6 : 8)

        let medianSmoothed = medianFilter(detected, radius: medianRadius)
        let smooth = movingAverage(medianSmoothed, radius: averageRadius)

        let normalized = smooth.map { min(max($0 / Double(height - 1), 0.04), 0.96) }

        var sampled = [Double]()
        sampled.reserveCapacity(pointCount)
        for i in 0..<pointCount {
            let t = Double(i) / Double(max(pointCount - 1, 1))
            let x = t * Double(width - 1)
            sampled.append(interpolate(values: normalized, at: x))
        }

        let spread = standardDeviation(normalized)
        let estimatedFeather = min(max(spread * 0.90, 0.03), 0.16)

        return GroundEstimate(points: sampled, feather: estimatedFeather)
    }

    private static func fallbackRowBasedEstimate(cgImage: CGImage, pointCount: Int, variant: Int) -> GroundEstimate? {
        let mode = variant % 3
        let width = 256
        let height = 256
        var rgba = [UInt8](repeating: 0, count: width * height * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rowEnergy = [Double](repeating: 0, count: height - 1)
        for y in 0..<(height - 1) {
            var sum = 0.0
            for x in 0..<width {
                let i0 = (y * width + x) * 4
                let i1 = ((y + 1) * width + x) * 4
                let lum0 = 0.2126 * Double(rgba[i0]) + 0.7152 * Double(rgba[i0 + 1]) + 0.0722 * Double(rgba[i0 + 2])
                let lum1 = 0.2126 * Double(rgba[i1]) + 0.7152 * Double(rgba[i1 + 1]) + 0.0722 * Double(rgba[i1 + 2])
                sum += abs(lum1 - lum0)
            }
            rowEnergy[y] = sum / Double(width)
        }

        let searchStart = Int(Double(height) * 0.20)
        let searchEnd = Int(Double(height) * 0.92)

        let localMax = rowEnergy[searchStart..<searchEnd].max() ?? 0
        guard localMax > 0 else { return nil }

        let thresholdFactor: Double
        switch mode {
        case 1: thresholdFactor = 0.52
        case 2: thresholdFactor = 0.68
        default: thresholdFactor = 0.60
        }
        let threshold = localMax * thresholdFactor
        var weightedY = 0.0
        var weightSum = 0.0
        for y in searchStart..<searchEnd where rowEnergy[y] >= threshold {
            weightedY += Double(y) * rowEnergy[y]
            weightSum += rowEnergy[y]
        }

        let bestY = weightSum > 0 ? (weightedY / weightSum) : Double(searchStart + searchEnd) / 2
        let normalizedY = min(max(bestY / Double(height - 1), 0.04), 0.96)
        let points = Array(repeating: normalizedY, count: pointCount)

        let feather: Double = mode == 2 ? 0.06 : (mode == 1 ? 0.10 : 0.08)
        return GroundEstimate(points: points, feather: feather)
    }

    private static func makeCGImage(from image: UIImage) -> CGImage? {
        if let cgImage = image.cgImage {
            return cgImage
        }

        guard let ciImage = image.ciImage else { return nil }
        let context = CIContext()
        return context.createCGImage(ciImage, from: ciImage.extent)
    }

    private static func medianFilter(_ values: [Double], radius: Int) -> [Double] {
        guard !values.isEmpty else { return values }
        return values.indices.map { i in
            let start = max(0, i - radius)
            let end = min(values.count - 1, i + radius)
            let slice = Array(values[start...end]).sorted()
            return slice[slice.count / 2]
        }
    }

    private static func movingAverage(_ values: [Double], radius: Int) -> [Double] {
        guard !values.isEmpty else { return values }
        return values.indices.map { i in
            let start = max(0, i - radius)
            let end = min(values.count - 1, i + radius)
            let range = values[start...end]
            return range.reduce(0, +) / Double(range.count)
        }
    }

    private static func standardDeviation(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { partial, value in
            let d = value - mean
            return partial + d * d
        } / Double(values.count)
        return sqrt(variance)
    }

    private static func interpolate(values: [Double], at x: Double) -> Double {
        guard !values.isEmpty else { return 0.62 }
        let left = Int(floor(x))
        let right = Int(ceil(x))
        if left == right { return values[left] }
        let t = x - Double(left)
        return values[left] * (1 - t) + values[right] * t
    }
}
