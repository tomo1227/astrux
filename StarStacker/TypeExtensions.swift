import UIKit

extension Data {
    nonisolated mutating func appendUInt16BE(_ value: UInt16) {
        var number = value.bigEndian
        Swift.withUnsafeBytes(of: &number) { bytes in
            append(contentsOf: bytes)
        }
    }

    nonisolated mutating func appendUInt32BE(_ value: UInt32) {
        var number = value.bigEndian
        Swift.withUnsafeBytes(of: &number) { bytes in
            append(contentsOf: bytes)
        }
    }
}

extension UIImage.Orientation {
    nonisolated var exifOrientation: UInt32 {
        switch self {
        case .up: return 1
        case .down: return 3
        case .left: return 8
        case .right: return 6
        case .upMirrored: return 2
        case .downMirrored: return 4
        case .leftMirrored: return 5
        case .rightMirrored: return 7
        @unknown default: return 1
        }
    }
}
