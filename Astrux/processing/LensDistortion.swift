import CoreGraphics

/// Radial distortion shared by every photo from the same lens: distorted = undistorted * (1 + k * r^2).
nonisolated struct LensDistortion: Sendable, Equatable {
    static let coefficientRange = -0.1...0.1

    let coefficient: Double
    let center: CGPoint
    /// Half of the longer image side, where r = 1.
    let radius: Double

    init(coefficient: Double, extent: CGRect) {
        self.coefficient = coefficient
        center = CGPoint(x: extent.midX, y: extent.midY)
        radius = max(extent.width, extent.height) / 2
    }

    func distort(_ point: CGPoint) -> CGPoint {
        let x = (point.x - center.x) / radius
        let y = (point.y - center.y) / radius
        let factor = 1 + coefficient * (x * x + y * y)
        return CGPoint(x: center.x + x * factor * radius, y: center.y + y * factor * radius)
    }

    func undistort(_ point: CGPoint) -> CGPoint {
        let x = (point.x - center.x) / radius
        let y = (point.y - center.y) / radius
        var factor = 1.0
        // The fixed point converges for the supported coefficients; the Metal kernel uses the same iteration.
        for _ in 0..<12 { factor = 1 + coefficient * (x * x + y * y) / (factor * factor) }
        return CGPoint(x: center.x + x / factor * radius, y: center.y + y / factor * radius)
    }
}
