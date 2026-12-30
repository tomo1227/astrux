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
    /// When set, `homography` relates undistorted coordinates instead of image coordinates.
    private(set) var distortion: LensDistortion?

    func project(_ point: CGPoint) -> CGPoint {
        guard let distortion else { return mapping.project(point) }
        return distortion.distort(mapping.project(distortion.undistort(point)))
    }

    var homography: simd_double3x3 { mapping.homography }

    func warp(_ image: CIImage, to extent: CGRect) -> CIImage? {
        // Core Image otherwise samples gamma-encoded pixels before converting them to linear light.
        let image = image.insertingIntermediate(cache: false)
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
        _ correspondences: [Match], coarse: CGAffineTransform, extent: CGRect, searchRadius: CGFloat,
        solver: AlignmentLeastSquaresSolver = .qr
    ) -> Self? {
        refine(
            correspondences, coarse: coarse, extent: extent, constraint: .nearCoarse(2 * searchRadius),
            solver: solver)
    }

    static func refineGlobally(
        _ correspondences: [Match], coarse: CGAffineTransform, extent: CGRect,
        solver: AlignmentLeastSquaresSolver = .qr
    ) -> Self? {
        refine(correspondences, coarse: coarse, extent: extent, constraint: .global, solver: solver)
    }

    private static let inlierRadius = 2.0

    private enum Constraint {
        case nearCoarse(CGFloat)
        case global
    }

    private static func refine(
        _ correspondences: [Match], coarse: CGAffineTransform, extent: CGRect, constraint: Constraint,
        solver: AlignmentLeastSquaresSolver
    ) -> Self? {
        let matches = correspondences.sorted { $0.reference.x < $1.reference.x }
        guard matches.count >= 6, spatiallyDistributed(matches, extent: extent) else { return nil }

        var best: Self?
        for model in Model.allCases {
            let minCount = model == .similarity ? 6 : model == .affine ? 8 : 12
            let minimumSupport = max(minCount, (matches.count + 1) / 2)
            guard matches.count >= minimumSupport,
                let (mapping, inliers) = consensus(
                    model, matches: matches, coarse: coarse, extent: extent, constraint: constraint,
                    minimumSupport: minimumSupport, solver: solver
                ),
                inliers.count >= minimumSupport
            else { continue }
            var errors: [Double] = []
            for fold in 0..<3 {
                let training = inliers.indices.compactMap { $0 % 3 == fold ? nil : inliers[$0] }
                guard let (fit, _) = fit(model, matches: training, coarse: coarse, extent: extent, solver: solver)
                else { break }
                for i in stride(from: fold, to: inliers.count, by: 3) {
                    errors.append(fit.error(inliers[i]))
                }
            }
            guard errors.count == inliers.count else { continue }
            let sorted = errors.sorted()
            let p90 = sorted[Int(ceil(0.9 * Double(sorted.count))) - 1]
            // Unrelated stars can agree by chance, most easily when there are few of them. Held-out stars then miss
            // by about as much as the inlier radius allows.
            let errorLimit = inliers.count < 24 ? inlierRadius / 2 : inlierRadius
            guard p90.isFinite, p90 <= errorLimit else { continue }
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

    /// Estimates one coefficient for the whole sequence. Both photos in each pair are distorted by the same lens.
    static func estimateDistortion(_ alignments: [StarAlignment], extent: CGRect) -> LensDistortion? {
        func movement(_ alignment: StarAlignment) -> Double {
            alignment.matches.reduce(0.0) { $0 + hypot($1.reference.x - $1.moving.x, $1.reference.y - $1.moving.y) }
                / Double(alignment.matches.count)
        }
        // Photos that moved the most across the lens constrain the coefficient best.
        let usable = alignments.filter { $0.matches.count >= 24 }
            .sorted { movement($0) > movement($1) }.prefix(12).map(\.matches)
        guard !usable.isEmpty else { return nil }

        func residuals(_ coefficient: Double) -> (training: Double, validation: Double) {
            let distortion = LensDistortion(coefficient: coefficient, extent: extent)
            var training = 0.0
            var validation = 0.0
            for matches in usable {
                let points = matches.map {
                    Match(reference: distortion.undistort($0.reference), moving: distortion.undistort($0.moving))
                }
                let halves = [0, 1].map { half in points.indices.filter { $0 % 2 == half }.map { points[$0] } }
                guard
                    let mapping = solve(
                        .projective, matches: halves[0], coarse: .identity, extent: extent, solver: .qr)
                else { return (.infinity, .infinity) }
                training += halves[0].reduce(0.0) { $0 + pow(mapping.error($1), 2) }
                validation += halves[1].reduce(0.0) { $0 + pow(mapping.error($1), 2) }
            }
            return (training, validation)
        }

        let range = LensDistortion.coefficientRange
        let step = (range.upperBound - range.lowerBound) / 20
        let start =
            (0...20).map { range.lowerBound + Double($0) * step }
            .min { residuals($0).training < residuals($1).training } ?? 0
        guard abs(start) < range.upperBound - step / 2 else { return nil }
        var low = start - step
        var high = start + step
        for _ in 0..<24 {
            let third = (high - low) / 3
            if residuals(low + third).training < residuals(high - third).training {
                high -= third
            } else {
                low += third
            }
        }
        let coefficient = (low + high) / 2
        let before = residuals(0).validation
        let after = residuals(coefficient).validation
        // Matches held out of the fit must improve, otherwise the lens does not need this correction.
        guard after.isFinite, after < 0.9 * before else { return nil }
        return LensDistortion(coefficient: coefficient, extent: extent)
    }

    /// Refits the geometry in undistorted coordinates, keeping this alignment when that does not reduce the error.
    func corrected(for distortion: LensDistortion, extent: CGRect, solver: AlignmentLeastSquaresSolver) -> Self {
        let points = matches.map {
            Match(reference: distortion.undistort($0.reference), moving: distortion.undistort($0.moving))
        }
        guard points.count >= 12,
            let (fit, _) = Self.fit(.projective, matches: points, coarse: .identity, extent: extent, solver: solver)
        else { return self }
        var result = Self(
            model: .projective, matches: matches, rmsError: rmsError, validationP90: validationP90, mapping: fit)
        result.distortion = distortion
        let errors = matches.map { match -> Double in
            let point = result.project(match.moving)
            return hypot(point.x - match.reference.x, point.y - match.reference.y)
        }.sorted()
        let rms = Float(sqrt(errors.reduce(0.0) { $0 + $1 * $1 } / Double(errors.count)))
        guard rms < rmsError else { return self }
        result = Self(
            model: .projective, matches: matches, rmsError: rms,
            validationP90: errors[Int(ceil(0.9 * Double(errors.count))) - 1], mapping: fit)
        result.distortion = distortion
        return result
    }

    private static func consensus(
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect, constraint: Constraint,
        minimumSupport: Int, solver: AlignmentLeastSquaresSolver
    ) -> (Mapping, [Match])? {
        let sampleCount = model.parameterCount / 2 + 1
        var iterationLimit = 256
        var best: (count: Int, error: Double, mapping: Mapping, inliers: [Match])?
        func acceptable(_ mapping: Mapping) -> Bool {
            switch constraint {
            case .nearCoarse(let distance):
                mapping.isClose(to: coarse, within: extent, distance: distance)
            case .global:
                mapping.isPhysicallyPlausible(within: extent)
            }
        }
        func supported(_ inliers: [Match]) -> Bool {
            guard inliers.count >= minimumSupport, spatiallyDistributed(inliers, extent: extent) else { return false }
            if case .global = constraint {
                return spansRegions(inliers.map(\.reference), extent: extent)
                    && spansRegions(inliers.map(\.moving), extent: extent)
            }
            return true
        }
        func consider(_ candidate: Mapping) {
            guard acceptable(candidate) else { return }
            var inliers: [Match] = []
            var sum = 0.0
            for match in matches {
                let error = candidate.error(match)
                if error <= inlierRadius {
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
            guard supported(inliers) else { return }
            guard
                let (refined, refinedInliers) = fit(
                    model, matches: inliers, coarse: coarse, extent: extent, solver: solver)
            else { return }
            guard supported(refinedInliers), acceptable(refined)
            else {
                return
            }

            best = (inliers.count, sum, refined, refinedInliers)
            iterationLimit = ransacIterationLimit(
                inlierCount: refinedInliers.count, matchCount: matches.count, sampleCount: sampleCount)
        }
        if let (initial, _) = fit(model, matches: matches, coarse: coarse, extent: extent, solver: solver) {
            consider(initial)
        }
        // Fixed seed keeps repeated stacks and previews reproducible.
        var state: UInt64 = 0x96c3_8520_9ffa_341b
        var iteration = 0
        while iteration < iterationLimit {
            guard !Task.isCancelled else { return nil }
            iteration += 1
            var indices: [Int] = []
            while indices.count < sampleCount {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                let i = Int((state >> 32) % UInt64(matches.count))
                if !indices.contains(i) { indices.append(i) }
            }
            let sample = indices.map { matches[$0] }
            if model == .projective && !projectiveSampleIsWellConditioned(sample, extent: extent) { continue }
            if let candidate = solve(
                model, matches: sample, coarse: coarse, extent: extent, solver: solver)
            {
                consider(candidate)
            }
        }
        guard let best else {
            return nil
        }
        return (best.mapping, best.inliers)
    }

    private static func spansRegions(_ points: [CGPoint], extent: CGRect) -> Bool {
        var counts = [Int](repeating: 0, count: 4)
        for point in points {
            let x = point.x < extent.midX ? 0 : 1
            let y = point.y < extent.midY ? 0 : 1
            counts[x + 2 * y] += 1
        }
        return counts.filter { $0 >= 6 }.count >= 2
    }

    static func ransacIterationLimit(inlierCount: Int, matchCount: Int, sampleCount: Int) -> Int {
        precondition(matchCount > 0 && (0...matchCount).contains(inlierCount) && sampleCount > 0)
        let minimum = 16
        let maximum = 256
        let inlierRatio = Double(inlierCount) / Double(matchCount)
        let successPerTrial = pow(inlierRatio, Double(sampleCount))
        if successPerTrial == 0 { return maximum }
        if successPerTrial == 1 { return minimum }
        let required = ceil(log(0.01) / log1p(-successPerTrial))
        return Int(min(Double(maximum), max(Double(minimum), required)))
    }

    private static func spatiallyDistributed(_ matches: [Match], extent: CGRect) -> Bool {
        spatialVariance(matches.map(\.reference), extent: extent).minimum >= 0.0025
            && spatialVariance(matches.map(\.moving), extent: extent).minimum >= 0.0025
    }

    static func projectiveSampleIsWellConditioned(_ matches: [Match], extent: CGRect) -> Bool {
        guard matches.count == 5 else { return false }
        for excluded in matches.indices {
            let remaining = matches.indices.filter { $0 != excluded }
            for points in [
                remaining.map { matches[$0].reference },
                remaining.map { matches[$0].moving },
            ] {
                let variance = spatialVariance(points, extent: extent)
                // Require a minimum 1% spread across the narrower axis.
                guard variance.maximum > 0, variance.minimum >= 0.0001 * variance.maximum else { return false }
            }
        }
        return true
    }

    private static func spatialVariance(_ points: [CGPoint], extent: CGRect) -> (minimum: Double, maximum: Double) {
        let count = Double(points.count)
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
        let difference = hypot(xx - yy, 2 * xy)
        return ((xx + yy - difference) / (2 * count), (xx + yy + difference) / (2 * count))
    }

    private static func fit(
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect,
        solver: AlignmentLeastSquaresSolver
    ) -> (Mapping, [Match])? {
        var inliers = matches
        for pass in 0...2 {
            guard let fit = solve(model, matches: inliers, coarse: coarse, extent: extent, solver: solver) else {
                return nil
            }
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
        _ model: Model, matches: [Match], coarse: CGAffineTransform, extent: CGRect,
        solver: AlignmentLeastSquaresSolver
    ) -> Mapping? {
        let n = model.parameterCount
        guard matches.count >= n / 2 + 1 else { return nil }
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let scale = max(extent.width, extent.height) / 2
        var rows: [[Double]] = []
        var targets: [Double] = []
        func add(_ row: [Double], target: Double) {
            rows.append(row)
            targets.append(target)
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
        if model == .projective && !projectiveSystemIsWellConditioned(rows) { return nil }
        guard let p = solveLeastSquares(rows, targets: targets, using: solver) else { return nil }
        let coefficients: [Double] =
            switch model {
            case .similarity: [1 + p[0], -p[1], p[2], p[1], 1 + p[0], p[3], 0, 0]
            case .affine: [1 + p[0], p[1], p[2], p[3], 1 + p[4], p[5], 0, 0]
            case .projective: [1 + p[0], p[1], p[2], p[3], 1 + p[4], p[5], p[6], p[7]]
            }
        guard coefficients.allSatisfy(\.isFinite) else { return nil }
        return Mapping(coarse: coarse, center: center, scale: scale, coefficients: coefficients)
    }

    static func projectiveSystemIsWellConditioned(_ rows: [[Double]]) -> Bool {
        guard rows.count >= 8, rows.allSatisfy({ $0.count == 8 }) else { return false }
        var columns = (0..<8).map { column in rows.map { $0[column] } }
        let largestNorm = columns.map { $0.reduce(0.0) { $0 + $1 * $1 } }.max() ?? 0
        guard largestNorm.isFinite, largestNorm > 0 else { return false }
        for index in columns.indices {
            var pivot = index
            var pivotNorm = 0.0
            for candidate in index..<columns.count {
                let norm = columns[candidate].reduce(0.0) { $0 + $1 * $1 }
                if norm > pivotNorm {
                    pivot = candidate
                    pivotNorm = norm
                }
            }
            // Norms are squared; reject pivots below 1e-4 of the largest column norm.
            guard pivotNorm.isFinite, pivotNorm >= largestNorm * 1e-8 else { return false }
            columns.swapAt(index, pivot)
            let norm = sqrt(pivotNorm)
            for row in rows.indices { columns[index][row] /= norm }
            for column in (index + 1)..<columns.count {
                let projection = zip(columns[index], columns[column]).reduce(0.0) { $0 + $1.0 * $1.1 }
                for row in rows.indices { columns[column][row] -= projection * columns[index][row] }
            }
        }
        return true
    }

    private static func solveLeastSquares(
        _ rows: [[Double]], targets: [Double], using solver: AlignmentLeastSquaresSolver
    ) -> [Double]? {
        guard let columnCount = rows.first?.count, rows.count >= columnCount, targets.count == rows.count,
            rows.allSatisfy({ $0.count == columnCount })
        else { return nil }

        switch solver {
        case .qr:
            return solveQRLeastSquares(rows, targets: targets, columnCount: columnCount)
        case .svd:
            return solveSVDLeastSquares(rows, targets: targets, columnCount: columnCount)
        case .normalEquations:
            return solveNormalEquationsLeastSquares(rows, targets: targets, columnCount: columnCount)
        }
    }

    private static func solveQRLeastSquares(
        _ rows: [[Double]], targets: [Double], columnCount: Int
    ) -> [Double]? {
        var matrix = rows
        var rhs = targets
        let rowCount = matrix.count
        for column in 0..<columnCount {
            let norm = sqrt((column..<rowCount).reduce(0.0) { $0 + matrix[$1][column] * matrix[$1][column] })
            guard norm > 1e-12 else { return nil }
            let alpha = matrix[column][column] >= 0 ? -norm : norm
            var reflector = (column..<rowCount).map { matrix[$0][column] }
            reflector[0] -= alpha
            let reflectorNormSquared = reflector.reduce(0.0) { $0 + $1 * $1 }
            guard reflectorNormSquared > 1e-24 else { return nil }
            let factor = 2 / reflectorNormSquared
            for j in column..<columnCount {
                let projection =
                    reflector.indices.reduce(0.0) {
                        $0 + reflector[$1] * matrix[column + $1][j]
                    } * factor
                for i in reflector.indices {
                    matrix[column + i][j] -= projection * reflector[i]
                }
            }
            let rhsProjection =
                reflector.indices.reduce(0.0) {
                    $0 + reflector[$1] * rhs[column + $1]
                } * factor
            for i in reflector.indices {
                rhs[column + i] -= rhsProjection * reflector[i]
            }
            matrix[column][column] = alpha
        }

        var solution = Array(repeating: 0.0, count: columnCount)
        for i in (0..<columnCount).reversed() {
            let remainder = ((i + 1)..<columnCount).reduce(0.0) {
                $0 + matrix[i][$1] * solution[$1]
            }
            let divisor = matrix[i][i]
            guard abs(divisor) > 1e-12 else { return nil }
            solution[i] = (rhs[i] - remainder) / divisor
        }
        return solution.allSatisfy(\.isFinite) ? solution : nil
    }

    private static func solveSVDLeastSquares(
        _ rows: [[Double]], targets: [Double], columnCount: Int
    ) -> [Double]? {
        let rowCount = rows.count
        var columns = (0..<columnCount).map { column in rows.map { $0[column] } }
        var rightVectors = Array(
            repeating: Array(repeating: 0.0, count: columnCount), count: columnCount)
        for i in 0..<columnCount { rightVectors[i][i] = 1 }

        for _ in 0..<100 {
            var changed = false
            for p in 0..<columnCount {
                for q in (p + 1)..<columnCount {
                    let alpha = columns[p].reduce(0.0) { $0 + $1 * $1 }
                    let beta = columns[q].reduce(0.0) { $0 + $1 * $1 }
                    let gamma = zip(columns[p], columns[q]).reduce(0.0) { $0 + $1.0 * $1.1 }
                    guard alpha > 0, beta > 0,
                        abs(gamma) > 1e-12 * sqrt(alpha * beta)
                    else { continue }
                    let zeta = (beta - alpha) / (2 * gamma)
                    let tangent =
                        (zeta >= 0 ? 1.0 : -1.0) / (abs(zeta) + sqrt(1 + zeta * zeta))
                    let cosine = 1 / sqrt(1 + tangent * tangent)
                    let sine = cosine * tangent
                    for row in 0..<rowCount {
                        let left = columns[p][row]
                        let right = columns[q][row]
                        columns[p][row] = cosine * left - sine * right
                        columns[q][row] = sine * left + cosine * right
                    }
                    for row in 0..<columnCount {
                        let left = rightVectors[row][p]
                        let right = rightVectors[row][q]
                        rightVectors[row][p] = cosine * left - sine * right
                        rightVectors[row][q] = sine * left + cosine * right
                    }
                    changed = true
                }
            }
            if !changed { break }
        }

        let singularValues = columns.map { column in sqrt(column.reduce(0.0) { $0 + $1 * $1 }) }
        guard let maximumSingularValue = singularValues.max(), maximumSingularValue > 0 else { return nil }
        var solution = Array(repeating: 0.0, count: columnCount)
        for singularIndex in 0..<columnCount {
            let singularValue = singularValues[singularIndex]
            guard singularValue > maximumSingularValue * Double(max(rowCount, columnCount)) * 1e-12
            else { continue }
            let projection =
                zip(columns[singularIndex], targets).reduce(0.0) { $0 + $1.0 * $1.1 }
                / (singularValue * singularValue)
            for parameter in 0..<columnCount {
                solution[parameter] += rightVectors[parameter][singularIndex] * projection
            }
        }
        return solution.allSatisfy(\.isFinite) ? solution : nil
    }

    private static func solveNormalEquationsLeastSquares(
        _ rows: [[Double]], targets: [Double], columnCount: Int
    ) -> [Double]? {
        var system = Array(
            repeating: Array(repeating: 0.0, count: columnCount + 1), count: columnCount)
        for (row, target) in zip(rows, targets) {
            for i in row.indices {
                for j in row.indices { system[i][j] += row[i] * row[j] }
                system[i][columnCount] += row[i] * target
            }
        }
        for i in 0..<columnCount {
            var pivot = i
            for j in (i + 1)..<columnCount where abs(system[j][i]) > abs(system[pivot][i]) {
                pivot = j
            }
            system.swapAt(i, pivot)
            let divisor = system[i][i]
            guard abs(divisor) > 1e-8 else { return nil }
            for k in i...columnCount { system[i][k] /= divisor }
            for j in 0..<columnCount where i != j {
                let factor = system[j][i]
                for k in i...columnCount { system[j][k] -= factor * system[i][k] }
            }
        }
        let solution = system.map { $0[columnCount] }
        return solution.allSatisfy(\.isFinite) ? solution : nil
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

        var homography: simd_double3x3 {
            let p = coefficients
            let t = coarse
            let c = center
            let s = scale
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

        func isPhysicallyPlausible(within extent: CGRect) -> Bool {
            isMildDeformation(within: extent) || isCameraRotation(within: extent)
        }

        /// Wide-angle corners stretch by more than any fixed limit after a while, yet still follow a pure rotation.
        private func isCameraRotation(within extent: CGRect) -> Bool {
            let half = max(extent.width, extent.height) / 2
            func normalization(_ scale: Double) -> simd_double3x3 {
                simd_double3x3(
                    columns: (
                        SIMD3(scale, 0, 0), SIMD3(0, scale, 0),
                        SIMD3(-scale * extent.midX, -scale * extent.midY, 1)
                    ))
            }
            let toUnits = normalization(1 / half)
            let x = extent.width / 2 / half
            let y = extent.height / 2 / half
            return CameraRotation.explains(
                toUnits * homography * toUnits.inverse,
                corners: [SIMD2(-x, -y), SIMD2(x, -y), SIMD2(-x, y), SIMD2(x, y)])
        }

        private func isMildDeformation(within extent: CGRect) -> Bool {
            let points = [
                CGPoint(x: extent.minX, y: extent.minY), CGPoint(x: extent.maxX, y: extent.minY),
                CGPoint(x: extent.minX, y: extent.maxY), CGPoint(x: extent.maxX, y: extent.maxY),
                CGPoint(x: extent.midX, y: extent.midY),
            ]
            return points.allSatisfy { point in
                let seed = point.applying(coarse)
                let w =
                    1 + coefficients[6] * (seed.x - center.x) / scale
                    + coefficients[7] * (seed.y - center.y) / scale
                guard (0.8...1.2).contains(w) else { return false }
                let origin = project(point)
                let x = project(CGPoint(x: point.x + 1, y: point.y))
                let y = project(CGPoint(x: point.x, y: point.y + 1))
                let a = x.x - origin.x
                let b = x.y - origin.y
                let c = y.x - origin.x
                let d = y.y - origin.y
                let determinant = a * d - b * c
                let norm = a * a + b * b + c * c + d * d
                let discriminant = sqrt(max(0, norm * norm - 4 * determinant * determinant))
                let minimumScale = sqrt(max(0, (norm - discriminant) / 2))
                let maximumScale = sqrt(max(0, (norm + discriminant) / 2))
                let rotation = atan2(b - c, a + d)
                return determinant > 0 && minimumScale >= 0.8 && maximumScale <= 1.25
                    && abs(rotation) <= .pi / 6
            }
        }
    }
}
