import SwiftUI

#if os(macOS)
import CoreImage
import ImageIO

nonisolated struct StackImage: Sendable {
    let cgImage: CGImage
    let orientation: CGImagePropertyOrientation

    init(cgImage: CGImage, orientation: CGImagePropertyOrientation = .up) {
        self.cgImage = cgImage
        self.orientation = orientation
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawOrientation = properties?[kCGImagePropertyOrientation] as? UInt32
        self.init(
            cgImage: cgImage, orientation: rawOrientation.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up)
    }

    var size: CGSize {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            CGSize(width: cgImage.height, height: cgImage.width)
        default:
            CGSize(width: cgImage.width, height: cgImage.height)
        }
    }

    var normalizedCIImage: CIImage {
        CIImage(cgImage: cgImage).oriented(orientation)
    }

    func rotated(clockwise: Bool) -> Self {
        let next: CGImagePropertyOrientation =
            switch orientation {
            case .up: clockwise ? .right : .left
            case .right: clockwise ? .down : .up
            case .down: clockwise ? .left : .right
            case .left: clockwise ? .up : .down
            case .upMirrored: clockwise ? .rightMirrored : .leftMirrored
            case .rightMirrored: clockwise ? .downMirrored : .upMirrored
            case .downMirrored: clockwise ? .leftMirrored : .rightMirrored
            case .leftMirrored: clockwise ? .upMirrored : .downMirrored
            @unknown default: clockwise ? .right : .left
            }
        return Self(cgImage: cgImage, orientation: next)
    }

    var displayOrientation: Image.Orientation {
        switch orientation {
        case .up: .up
        case .right: .right
        case .down: .down
        case .left: .left
        case .upMirrored: .upMirrored
        case .rightMirrored: .rightMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        @unknown default: .up
        }
    }
}
#else
import UIKit

typealias StackImage = UIImage
#endif

extension Image {
    init(stackImage: StackImage) {
        #if os(macOS)
        self.init(decorative: stackImage.cgImage, scale: 1, orientation: stackImage.displayOrientation)
        #else
        self.init(uiImage: stackImage)
        #endif
    }
}
