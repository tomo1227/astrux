import CoreImage
import Foundation
import ImageIO

nonisolated struct LinearStackImage: Sendable {
    let width: Int
    let height: Int
    let pixels: Data
    let orientation: CGImagePropertyOrientation

    init?(width: Int, height: Int, pixels: Data, orientation: CGImagePropertyOrientation = .up) {
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 8)
        guard !pixelOverflow, !byteOverflow, pixels.count == byteCount else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
        self.orientation = orientation
    }

    var ciImage: CIImage {
        CIImage(
            bitmapData: pixels,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: StackPixelCombiner.colorSpace
        ).oriented(orientation)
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
        guard let rotated = Self(width: width, height: height, pixels: pixels, orientation: next) else {
            preconditionFailure("Rotating a valid linear image must preserve its pixel data.")
        }
        return rotated
    }
}
