import CoreGraphics
import Foundation

nonisolated enum GroundBrushMask {
    static func upscaleLegacy(_ mask: [UInt8], to resolution: Int) -> [UInt8] {
        let legacyResolution = 128
        guard mask.count == legacyResolution * legacyResolution, resolution > 0 else { return mask }
        return (0..<(resolution * resolution)).map { index in
            let x = (index % resolution) * legacyResolution / resolution
            let y = (index / resolution) * legacyResolution / resolution
            return mask[y * legacyResolution + x]
        }
    }

    static func paint(
        _ mask: inout [UInt8], resolution: Int, from start: CGPoint, to end: CGPoint,
        aspectRatio: CGFloat, radius: CGFloat, strength: Double, erase: Bool
    ) {
        precondition(resolution > 1 && mask.count == resolution * resolution && aspectRatio > 0 && radius > 0)
        let scale = CGFloat(resolution - 1)
        let a = CGPoint(x: start.x * scale, y: start.y * scale * aspectRatio)
        let b = CGPoint(x: end.x * scale, y: end.y * scale * aspectRatio)
        let r = radius * scale
        let minX = max(0, Int(floor(min(a.x, b.x) - r)))
        let maxX = min(resolution - 1, Int(ceil(max(a.x, b.x) + r)))
        let minY = max(0, Int(floor((min(a.y, b.y) - r) / aspectRatio)))
        let maxY = min(resolution - 1, Int(ceil((max(a.y, b.y) + r) / aspectRatio)))
        guard minX <= maxX, minY <= maxY else { return }

        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        for y in minY...maxY {
            for x in minX...maxX {
                let px = CGFloat(x) - a.x
                let py = CGFloat(y) * aspectRatio - a.y
                let t = lengthSquared > 0 ? min(1, max(0, (px * dx + py * dy) / lengthSquared)) : 0
                let distanceX = px - t * dx
                let distanceY = py - t * dy
                let distanceSquared = distanceX * distanceX + distanceY * distanceY
                guard distanceSquared < r * r else { continue }
                let intensity = pow(1 - distanceSquared / (r * r), 1.1) * strength
                let index = y * resolution + x
                let current = Double(mask[index]) / 255
                let updated = erase ? max(0, current - intensity) : min(1, current + intensity)
                mask[index] = UInt8(updated * 255)
            }
        }
    }
}
