import Foundation
import simd

/// Recognizes the change between two photos of the sky from one fixed camera.
///
/// Stars are effectively at infinity, so a camera that only turns relative to the sky relates its photos by
/// `K R K⁻¹`, with one focal length in `K` and a rotation `R`. That is four degrees of freedom instead of the
/// eight of a general projective transform, so false matches almost never have this form.
nonisolated enum CameraRotation {
    /// The largest accepted distance from the ideal form, relative to half of the longer image side.
    /// Lens distortion and centroid noise stay near 0.001.
    private static let tolerance = 0.01
    /// Two hours of sky rotation.
    private static let maximumAngle = Double.pi / 6
    /// Focal lengths relative to half of the longer image side, from beyond ultra-wide to long telephoto.
    private static let focalRange = 0.25...30.0

    /// - Parameters:
    ///   - transform: Maps points whose origin is the image center and whose unit is half of the longer side.
    ///   - corners: The image corners in the same coordinates.
    static func explains(_ transform: simd_double3x3, corners: [SIMD2<Double>]) -> Bool {
        let determinant = transform.determinant
        guard determinant.isFinite, determinant > 0 else { return false }
        let normalized = (1 / cbrt(determinant)) * transform
        let focal = focalLength(of: normalized)
        guard let rotation = nearestRotation(to: ray(normalized, focal: focal)) else { return false }
        let trace = rotation[0][0] + rotation[1][1] + rotation[2][2]
        guard acos(min(max((trace - 1) / 2, -1), 1)) <= maximumAngle else { return false }
        let ideal = diagonal(focal) * rotation * diagonal(1 / focal)
        return corners.allSatisfy { corner in
            let point = SIMD3(corner.x, corner.y, 1)
            let actual = normalized * point
            let expected = ideal * point
            guard actual.z > 0.1, expected.z > 0.1 else { return false }
            let error = SIMD2(actual.x, actual.y) / actual.z - SIMD2(expected.x, expected.y) / expected.z
            return max(abs(error.x), abs(error.y)) <= tolerance
        }
    }

    /// The transform seen by viewing directions. It is a rotation when the focal length is right.
    private static func ray(_ transform: simd_double3x3, focal: Double) -> simd_double3x3 {
        diagonal(1 / focal) * transform * diagonal(focal)
    }

    private static func diagonal(_ focal: Double) -> simd_double3x3 {
        simd_double3x3(diagonal: SIMD3(focal, focal, 1))
    }

    private static func focalLength(of transform: simd_double3x3) -> Double {
        func deviation(_ logarithm: Double) -> Double {
            let matrix = ray(transform, focal: exp(logarithm))
            let difference = matrix.transpose * matrix - matrix_identity_double3x3
            return (0..<3).reduce(0) { $0 + simd_length_squared(difference[$1]) }
        }
        let steps = 48
        let start = log(focalRange.lowerBound)
        let step = (log(focalRange.upperBound) - start) / Double(steps)
        let best = (0...steps).map { start + Double($0) * step }.min { deviation($0) < deviation($1) } ?? start
        var low = best - step
        var high = best + step
        for _ in 0..<24 {
            let third = (high - low) / 3
            if deviation(low + third) < deviation(high - third) { high -= third } else { low += third }
        }
        return exp((low + high) / 2)
    }

    /// Newton's iteration for the orthogonal factor of the polar decomposition.
    private static func nearestRotation(to matrix: simd_double3x3) -> simd_double3x3? {
        var rotation = matrix
        for _ in 0..<20 {
            guard abs(rotation.determinant) > 1e-9 else { return nil }
            let next = 0.5 * (rotation + rotation.inverse.transpose)
            let change = (0..<3).reduce(0) { $0 + simd_length_squared(next[$1] - rotation[$1]) }
            rotation = next
            if change < 1e-24 { break }
        }
        return rotation.determinant > 0 ? rotation : nil
    }
}
