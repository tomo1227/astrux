import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import simd

nonisolated struct StarAlignment: Sendable {
    typealias Match = StarRegistration.Correspondence

    enum Model: CaseIterable, Sendable {
        case similarity, affine, projective

        var parameterCount: Int {
            switch self {
            case .similarity: 4
            case .affine: 6
            case .projective: 8
            }
        }
    }

    let model: Model
    let matches: [Match]
    let rmsError: Float
    let validationP90: Double
    private let mapping: Mapping

    func project(_ point: CGPoint) -> CGPoint { mapping.project(point) }

    var homography: simd_double3x3 {
        let p = mapping.coefficients
        let t = mapping.coarse
        let c = mapping.center
        let s = mapping.scale
        let normalize = simd_double3x3(
            columns: (
                SIMD3(t.a / s, t.b / s, 0), SIMD3(t.c / s, t.d / s, 0),
                SIMD3((t.tx - c.x) / s, (t.ty - c.y) / s, 1)
            ))
        let model = simd_double3x3(
            columns: (
                SIMD3(p[0], p[3], p[6]), SIMD3(p[1], p[4], p[7]), SIMD3(p[2], p[5], 1)
            ))
        let denormalize = simd_double3x3(
            columns: (
                SIMD3(s, 0, 0), SIMD3(0, s, 0), SIMD3(c.x, c.y, 1)
            ))
        return denormalize * model * normalize
    }

    func warp(_ image: CIImage, to extent: CGRect) -> CIImage? {
        if model != .projective {
            let origin = project(.zero)
            let x = project(CGPoint(x: 1, y: 0))
            let y = project(CGPoint(x: 0, y: 1))
            let transform = CGAffineTransform(
                a: x.x - origin.x, b: x.y - origin.y, c: y.x - origin.x, d: y.y - origin.y,
                tx: origin.x, ty: origin.y
            )
            return image.transformed(by: transform, highQualityDownsample: true).cropped(to: extent)
        }
        let bounds = image.extent
        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = image
        filter.topLeft = project(CGPoint(x: bounds.minX, y: bounds.maxY))
        filter.topRight = project(CGPoint(x: bounds.maxX, y: bounds.maxY))
        filter.bottomLeft = project(CGPoint(x: bounds.minX, y: bounds.minY))
        filter.bottomRight = project(CGPoint(x: bounds.maxX, y: bounds.minY))
        return filter.outputImage?.cropped(to: extent)
    }

    static func refine(
        _ correspondences: [Match], coarse: CGAffineTransform, extent: CGRect, searchRadius: CGFloat
    ) -> Self? {
        let matches = correspondences.sorted { $0.reference.x < $1.reference.x }
        guard matches.count >= 6, spatiallyDistributed(matches, extent: extent) else { return nil }

        var best: Self?
        for model in Model.allCases {
            let minCount = model == .similarity ? 6 : model == .affine ? 8 : 12
            let minimumSupport = max(minCount, (matches.count + 1) / 2)
            guard matches.count >= minimumSupport,
                let (mapping, inliers) = consensus(
                    model, matches: matches, coarse: coarse, extent: extent, maxCorrection: 2 * searchRadius,
                    minimumSupport: minimumSupport
                ),
                inliers.count >= minimumSupport
            else { continue }
            var errors: [Double] = []
            for fold in 0..<3 {
                let training = inliers.indices.compactMap { $0 % 3 == fold ? nil : inliers[$0] }
                guard let (fit, _) = fit(model, matches: training, coarse: coarse, extent: extent) else { break }
                for i in stride(from: fold, to: inliers.count, by: 3) {
                    errors.append(fit.error(inliers[i]))
                }
            }
            guard errors.count == inliers.count else { continue }
            let sorted = errors.sorted()
            let p90 = sorted[Int(ceil(0.9 * Double(sorted.count))) - 1]
            guard p90.isFinite else { continue }
            if let best, inliers.count < best.matches.count + 3 {
                guard inliers.count >= best.matches.count,
                    p90 <= min(0.8 * best.validationP90, best.validationP90 - 0.15)
                else { continue }
            }
            let squared = inliers.reduce(0.0) { $0 + pow(mapping.error($1), 2) }
            best = Self(
                model: model, matches: inliers, rmsError: Float(sqrt(squared / Double(inliers.count))),
                validationP90: p90, mapping: mapping
            )
        }
        return best
    }

    private static func consensus(
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect, maxCorrection: CGFloat,
        minimumSupport: Int
    ) -> (Mapping, [Match])? {
        let radius = 2.0
        var best: (count: Int, error: Double, mapping: Mapping, inliers: [Match])?
        func consider(_ candidate: Mapping) {
            guard candidate.isClose(to: coarse, within: extent, distance: maxCorrection) else { return }
            var inliers: [Match] = []
            var sum = 0.0
            for match in matches {
                let error = candidate.error(match)
                if error <= radius {
                    inliers.append(match)
                    sum += error * error
                }
            }
            if let best,
                best.count > inliers.count
                    || (best.count == inliers.count && best.error <= sum)
            {
                return
            }
            guard inliers.count >= minimumSupport, spatiallyDistributed(inliers, extent: extent) else { return }
            guard let (refined, refinedInliers) = fit(model, matches: inliers, coarse: coarse, extent: extent) else {
                return
            }
            guard refinedInliers.count >= minimumSupport, spatiallyDistributed(refinedInliers, extent: extent),
                refined.isClose(to: coarse, within: extent, distance: maxCorrection)
            else {
                return
            }
            best = (inliers.count, sum, refined, refinedInliers)
        }
        if let (initial, _) = fit(model, matches: matches, coarse: coarse, extent: extent) {
            consider(initial)
        }
        // Fixed seed keeps repeated stacks and previews reproducible.
        var state: UInt64 = 0x96c3_8520_9ffa_341b
        let sampleCount = model.parameterCount / 2 + 1
        for _ in 0..<256 {
            guard !Task.isCancelled else { return nil }
            if best?.count == matches.count { break }
            var indices: [Int] = []
            while indices.count < sampleCount {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                let i = Int((state >> 32) % UInt64(matches.count))
                if !indices.contains(i) { indices.append(i) }
            }
            if let candidate = solve(model, matches: indices.map { matches[$0] }, coarse: coarse, extent: extent) {
                consider(candidate)
            }
        }
        guard let best else {
            return nil
        }
        return (best.mapping, best.inliers)
    }

    private static func spatiallyDistributed(_ matches: [Match], extent: CGRect) -> Bool {
        let count = Double(matches.count)
        let points = matches.map { $0.reference }
        let mx = points.reduce(0.0) { $0 + $1.x } / count
        let my = points.reduce(0.0) { $0 + $1.y } / count
        var xx = 0.0
        var yy = 0.0
        var xy = 0.0
        for point in points {
            let x = (point.x - mx) / extent.width
            let y = (point.y - my) / extent.height
            xx += x * x
            yy += y * y
            xy += x * y
        }
        // Reject compact or nearly collinear sets even when the fitted residual is small.
        return (xx + yy - hypot(xx - yy, 2 * xy)) / (2 * count) >= 0.0025
    }

    private static func fit(
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect
    ) -> (Mapping, [Match])? {
        var inliers = matches
        for pass in 0...2 {
            guard let fit = solve(model, matches: inliers, coarse: coarse, extent: extent) else { return nil }
            if pass == 2 { return (fit, inliers) }
            let errors = inliers.map(fit.error)
            let median = median(errors)
            let mad = Self.median(errors.map { abs($0 - median) })
            let limit = max(0.5, median + 3 * 1.4826 * mad)
            let kept = zip(inliers, errors).compactMap { $0.1 <= limit ? $0.0 : nil }
            if kept.count == inliers.count { return (fit, inliers) }
            inliers = kept
        }
        return nil
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
    }

    private static func solve(
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect
    ) -> Mapping? {
        let n = model.parameterCount
        guard matches.count >= n / 2 + 1 else { return nil }
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let scale = max(extent.width, extent.height) / 2
        var system = Array(repeating: Array(repeating: 0.0, count: n + 1), count: n)
        func add(_ row: [Double], target: Double) {
            for i in row.indices {
                for j in row.indices { system[i][j] += row[i] * row[j] }
                system[i][n] += row[i] * target
            }
        }
        for match in matches {
            let seed = match.moving.applying(coarse)
            let x = (seed.x - center.x) / scale
            let y = (seed.y - center.y) / scale
            let u = (match.reference.x - center.x) / scale
            let v = (match.reference.y - center.y) / scale
            switch model {
            case .similarity:
                add([x, -y, 1, 0], target: u - x)
                add([y, x, 0, 1], target: v - y)
            case .affine:
                add([x, y, 1, 0, 0, 0], target: u - x)
                add([0, 0, 0, x, y, 1], target: v - y)
            case .projective:
                add([x, y, 1, 0, 0, 0, -u * x, -u * y], target: u - x)
                add([0, 0, 0, x, y, 1, -v * x, -v * y], target: v - y)
            }
        }
        // Solve the small, normalized least-squares system with partial pivoting.
        for i in 0..<n {
            var pivot = i
            for j in (i + 1)..<n where abs(system[j][i]) > abs(system[pivot][i]) { pivot = j }
            system.swapAt(i, pivot)
            let divisor = system[i][i]
            guard abs(divisor) > 1e-8 else { return nil }
            for k in i...n { system[i][k] /= divisor }
            for j in 0..<n where i != j {
                let factor = system[j][i]
                for k in i...n { system[j][k] -= factor * system[i][k] }
            }
        }
        let p = system.map { $0[n] }
        let coefficients: [Double] =
            switch model {
            case .similarity: [1 + p[0], -p[1], p[2], p[1], 1 + p[0], p[3], 0, 0]
            case .affine: [1 + p[0], p[1], p[2], p[3], 1 + p[4], p[5], 0, 0]
            case .projective: [1 + p[0], p[1], p[2], p[3], 1 + p[4], p[5], p[6], p[7]]
            }
        guard coefficients.allSatisfy(\.isFinite) else { return nil }
        return Mapping(coarse: coarse, center: center, scale: scale, coefficients: coefficients)
    }

    private struct Mapping: Sendable {
        let coarse: CGAffineTransform
        let center: CGPoint
        let scale: Double
        let coefficients: [Double]

        func project(_ point: CGPoint) -> CGPoint {
            let seed = point.applying(coarse)
            let x = (seed.x - center.x) / scale
            let y = (seed.y - center.y) / scale
            let p = coefficients
            let w = 1 + p[6] * x + p[7] * y
            return CGPoint(
                x: center.x + scale * (p[0] * x + p[1] * y + p[2]) / w,
                y: center.y + scale * (p[3] * x + p[4] * y + p[5]) / w
            )
        }

        func error(_ match: Match) -> Double {
            let corrected = project(match.moving)
            return hypot(corrected.x - match.reference.x, corrected.y - match.reference.y)
        }

        func isClose(to coarse: CGAffineTransform, within extent: CGRect, distance: CGFloat) -> Bool {
            [extent.minX, extent.maxX].allSatisfy { x in
                [extent.minY, extent.maxY].allSatisfy { y in
                    let corner = CGPoint(x: x, y: y)
                    let seed = corner.applying(coarse)
                    let w =
                        1 + coefficients[6] * (seed.x - center.x) / scale
                        + coefficients[7] * (seed.y - center.y) / scale
                    let corrected = project(corner)
                    return (0.8...1.2).contains(w) && hypot(corrected.x - seed.x, corrected.y - seed.y) <= distance
                }
            }
        }
    }
}
