import CoreGraphics
import simd

nonisolated struct StarRegistration {
    private typealias Point = SIMD2<Float>
    private typealias Match = (moving: Point, reference: Point, error: Float)

    struct Solution {
        let dx: Float
        let dy: Float
        let rotation: Float
        let scale: Float

        var matrix: CGAffineTransform {
            CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))
                .rotated(by: CGFloat(rotation))
                .concatenating(CGAffineTransform(translationX: CGFloat(dx), y: CGFloat(dy)))
        }
    }

    struct Correspondence: Sendable {
        let reference: CGPoint
        let moving: CGPoint
    }

    struct Estimate: Sendable {
        let matrix: CGAffineTransform
        let matches: [Correspondence]
        let rmsError: Float
    }

    private struct Triangle {
        let start: Point
        let edge: Point
        let tip: Point
        let length: Float
        let shortRatio: Float
        let middleRatio: Float
        let positiveWinding: Bool
    }

    /// Reference stars sorted by cell, so the stars of neighboring cells in a row are one contiguous range.
    private struct Grid {
        private let cellSize: Float
        private let origin: SIMD2<Int>
        private let columns: Int
        private let rows: Int
        private let starts: [Int]
        private let stars: [Int]

        init(_ points: [Point], cellSize: Float) {
            self.cellSize = cellSize
            let cells = points.map { Self.cell(for: $0, size: cellSize) }
            let low = cells.reduce(cells.first ?? .zero) { pointwiseMin($0, $1) }
            let high = cells.reduce(cells.first ?? .zero) { pointwiseMax($0, $1) }
            origin = low
            columns = high.x - low.x + 1
            rows = high.y - low.y + 1
            var starts = [Int](repeating: 0, count: columns * rows + 1)
            let slots = cells.map { [columns] cell in (cell.y - low.y) * columns + cell.x - low.x }
            for slot in slots { starts[slot + 1] += 1 }
            for slot in 1..<starts.count { starts[slot] += starts[slot - 1] }
            var next = starts
            var stars = [Int](repeating: 0, count: points.count)
            for (star, slot) in slots.enumerated() {
                stars[next[slot]] = star
                next[slot] += 1
            }
            self.starts = starts
            self.stars = stars
        }

        /// Visits every star within one cell of the point.
        func forEachStar(near point: Point, _ body: (Int) -> Void) {
            let cell = Self.cell(for: point, size: cellSize) &- origin
            let firstColumn = max(cell.x - 1, 0)
            let lastColumn = min(cell.x + 1, columns - 1)
            let firstRow = max(cell.y - 1, 0)
            let lastRow = min(cell.y + 1, rows - 1)
            guard firstColumn <= lastColumn, firstRow <= lastRow else { return }
            for row in firstRow...lastRow {
                for slot in starts[row * columns + firstColumn]..<starts[row * columns + lastColumn + 1] {
                    body(stars[slot])
                }
            }
        }

        private static func cell(for point: Point, size: Float) -> SIMD2<Int> {
            SIMD2(Int(floorf(point.x / size)), Int(floorf(point.y / size)))
        }
    }

    private let reference: [Point]
    private let patterns: [Triangle]
    private let grid: Grid
    private let tolerance: Float
    static let maximumStarCount = AlignmentStarCountPreset.maximumStarCount
    private static let allowedScale: ClosedRange<Float> = 0.92...1.08
    private static let maxRotation = Float.pi / 6

    init(reference: [StarPoint], tolerance: Float) {
        precondition(tolerance.isFinite && tolerance > 0)
        let points = Self.points(reference)
        self.reference = points
        self.tolerance = tolerance
        patterns = Self.triangles(points, tolerance: tolerance).sorted { $0.shortRatio < $1.shortRatio }
        grid = Grid(points, cellSize: tolerance)
    }

    func estimate(moving: [StarPoint]) -> Estimate? {
        let points = Self.points(moving)
        let minInliers = max(6, Int(ceil(Float(min(points.count, reference.count)) * 0.22)))
        guard points.count >= minInliers, reference.count >= minInliers else { return nil }

        var best: (solution: Solution, count: Int, error: Float)?
        for triangle in Self.triangles(points, tolerance: tolerance) {
            guard !Task.isCancelled else { return nil }
            let ratioTolerance = min(0.05, 4 * tolerance / triangle.length)
            let lower = triangle.shortRatio - ratioTolerance
            var low = 0
            var high = patterns.count
            while low < high {
                let mid = (low + high) / 2
                if patterns[mid].shortRatio < lower { low = mid + 1 } else { high = mid }
            }
            for pattern in patterns[low...] {
                if pattern.shortRatio > triangle.shortRatio + ratioTolerance { break }
                guard triangle.positiveWinding == pattern.positiveWinding,
                    abs(triangle.middleRatio - pattern.middleRatio) <= ratioTolerance
                else { continue }
                let scale = pattern.length / triangle.length
                guard Self.allowedScale.contains(scale) else { continue }
                let rotation = atan2f(Self.cross(triangle.edge, pattern.edge), simd_dot(triangle.edge, pattern.edge))
                guard abs(rotation) <= Self.maxRotation else { continue }
                let candidate = Self.solution(from: triangle.start, to: pattern.start, rotation: rotation, scale: scale)
                let tip = Self.rotate(triangle.tip, rotation: rotation) * scale + Point(candidate.dx, candidate.dy)
                guard simd_distance_squared(tip, pattern.tip) <= 4 * tolerance * tolerance else { continue }

                // Fewer matches than the best candidate cannot win; an equal number still can.
                let needed = max(minInliers, best?.count ?? 0)
                let matches = matchedStars(candidate, moving: points, atLeast: needed)
                guard matches.count >= needed else { continue }
                let quality = Self.meanError(matches)
                if let best, matches.count == best.count, quality >= best.error { continue }
                best = (candidate, matches.count, quality)
            }
        }

        guard let best else { return nil }
        var solution = best.solution
        for _ in 0..<3 {
            let matches = clippedMatches(matchedStars(solution, moving: points))
            guard matches.count >= minInliers, let refined = Self.fit(matches) else { return nil }
            solution = refined
        }
        let matches = clippedMatches(matchedStars(solution, moving: points))
        guard matches.count >= minInliers else { return nil }
        let meanError = Self.meanError(matches)
        guard meanError <= powf(tolerance * 0.6, 2),
            Self.allowedScale.contains(solution.scale), abs(solution.rotation) <= Self.maxRotation
        else { return nil }
        return Estimate(
            matrix: solution.matrix,
            matches: matches.map {
                Correspondence(
                    reference: CGPoint(x: CGFloat($0.reference.x), y: CGFloat($0.reference.y)),
                    moving: CGPoint(x: CGFloat($0.moving.x), y: CGFloat($0.moving.y))
                )
            },
            rmsError: sqrtf(meanError)
        )
    }

    private static func points(_ stars: [StarPoint]) -> [Point] {
        stars.prefix(maximumStarCount).compactMap { star in
            guard star.x.isFinite, star.y.isFinite else { return nil }
            return Point(star.x, star.y)
        }
    }

    private static func triangles(_ points: [Point], tolerance: Float) -> [Triangle] {
        var seen: Set<SIMD3<Int>> = []
        var triangles: [Triangle] = []
        for anchor in points.indices {
            let neighbors = points.indices.filter { $0 != anchor }.sorted {
                simd_distance_squared(points[$0], points[anchor]) < simd_distance_squared(points[$1], points[anchor])
            }.prefix(6)
            for (index, first) in neighbors.enumerated() {
                for second in neighbors.dropFirst(index + 1) {
                    let indices = [anchor, first, second].sorted()
                    guard seen.insert(SIMD3(indices[0], indices[1], indices[2])).inserted else { continue }
                    let a = points[anchor]
                    let b = points[first]
                    let c = points[second]
                    let sides = [
                        (a, b, c, simd_distance(a, b)),
                        (b, c, a, simd_distance(b, c)),
                        (c, a, b, simd_distance(c, a)),
                    ].sorted { $0.3 > $1.3 }
                    let (p, q, tip, length) = sides[0]
                    guard length >= 6 * tolerance, sides[2].3 >= 3 * tolerance,
                        abs(cross(q - p, tip - p)) >= 0.08 * length * length
                    else { continue }
                    let short = sides[2].3 / length
                    let middle = sides[1].3 / length
                    let start = simd_distance_squared(p, tip) <= simd_distance_squared(q, tip) ? p : q
                    let edge = start == p ? q - p : p - q
                    let positive = cross(edge, tip - start) > 0
                    triangles.append(
                        Triangle(
                            start: start, edge: edge, tip: tip, length: length,
                            shortRatio: short, middleRatio: middle, positiveWinding: positive
                        ))
                    // Nearly equal legs can swap order under centroid noise.
                    if (middle - short) * length <= 2 * tolerance {
                        triangles.append(
                            Triangle(
                                start: start == p ? q : p, edge: -edge, tip: tip, length: length,
                                shortRatio: short, middleRatio: middle, positiveWinding: !positive
                            ))
                    }
                }
            }
        }
        return triangles
    }

    /// Returns no matches as soon as fewer than `minimum` are certain.
    private func matchedStars(_ solution: Solution, moving: [Point], atLeast minimum: Int = 0) -> [Match] {
        let cosR = cosf(solution.rotation) * solution.scale
        let sinR = sinf(solution.rotation) * solution.scale
        let translation = Point(solution.dx, solution.dy)
        var matches = [Match?](repeating: nil, count: reference.count)
        var possible = moving.count
        for point in moving {
            let projected = Point(point.x * cosR - point.y * sinR, point.x * sinR + point.y * cosR) + translation
            var nearest: Int?
            var error = tolerance * tolerance
            grid.forEachStar(near: projected) { index in
                let distance = simd_distance_squared(projected, reference[index])
                if distance < error {
                    nearest = index
                    error = distance
                }
            }
            guard let nearest, matches[nearest] == nil else {
                // This star adds no reference star, though it may replace a worse match.
                possible -= 1
                guard possible >= minimum else { return [] }
                if let nearest, error < (matches[nearest]?.error ?? .infinity) {
                    matches[nearest] = (point, reference[nearest], error)
                }
                continue
            }
            matches[nearest] = (point, reference[nearest], error)
        }
        return matches.compactMap { $0 }
    }

    private func clippedMatches(_ matches: [Match]) -> [Match] {
        guard matches.count > 6 else { return matches }
        let residuals = matches.map { sqrtf($0.error) }
        let median = StackPixelCombiner.quantile(residuals.sorted(), percentile: 0.5)
        let mad = StackPixelCombiner.quantile(residuals.map { abs($0 - median) }.sorted(), percentile: 0.5)
        let limit = max(tolerance * 0.25, median + 3 * 1.4826 * mad)
        return matches.filter { $0.error <= limit * limit }
    }

    private static func fit(_ matches: [Match]) -> Solution? {
        let count = Float(matches.count)
        let moving = matches.reduce(Point.zero) { $0 + $1.moving } / count
        let reference = matches.reduce(Point.zero) { $0 + $1.reference } / count
        var dot: Float = 0
        var crossSum: Float = 0
        var spread: Float = 0
        for match in matches {
            let a = match.moving - moving
            let b = match.reference - reference
            dot += simd_dot(a, b)
            crossSum += cross(a, b)
            spread += simd_length_squared(a)
        }
        guard spread > 0 else { return nil }
        return solution(
            from: moving, to: reference, rotation: atan2f(crossSum, dot), scale: hypotf(dot, crossSum) / spread)
    }

    private static func solution(from: Point, to: Point, rotation: Float, scale: Float) -> Solution {
        let delta = to - rotate(from, rotation: rotation) * scale
        return Solution(dx: delta.x, dy: delta.y, rotation: rotation, scale: scale)
    }

    private static func rotate(_ point: Point, rotation: Float) -> Point {
        let c = cosf(rotation)
        let s = sinf(rotation)
        return Point(point.x * c - point.y * s, point.x * s + point.y * c)
    }

    private static func cross(_ a: Point, _ b: Point) -> Float { a.x * b.y - a.y * b.x }

    private static func meanError(_ matches: [Match]) -> Float {
        matches.reduce(Float.zero) { $0 + $1.error } / Float(matches.count)
    }
}
