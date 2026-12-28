import CoreImage
import Foundation
import ImageIO
import os

nonisolated struct LinearStackImage: Sendable {
    /// Half precision has 11 significant bits, which is coarser than the noise left by a deep, bright stack.
    enum Precision: Int, Sendable {
        case half = 2
        case full = 4

        var bytesPerPixel: Int { 4 * rawValue }
        var format: CIFormat { self == .full ? .RGBAf : .RGBAh }

        /// Chooses full precision unless the pixels and `otherBytes` would not fit in memory.
        static func best(
            pixelCount: Int, otherBytes: UInt64 = 0, availableBytes: UInt64? = Self.availableBytes
        ) -> Self {
            guard let availableBytes else { return .full }
            let required =
                Double(pixelCount) * Double(Self.full.bytesPerPixel) + Double(otherBytes) + 256 * 1024 * 1024
            guard Double(availableBytes) < required else { return .full }
            Logger(subsystem: "Astrux", category: "LinearStackImage").notice(
                "Keeping half-precision linear pixels because memory is limited.")
            return .half
        }

        static var availableBytes: UInt64? {
            #if os(macOS)
            ImageProcessingMemory.macAvailableBytes
            #else
            ImageProcessingMemory.availableBytes
            #endif
        }

        func read(_ base: UnsafeRawPointer, component: Int) -> Float {
            let offset = component * rawValue
            guard self == .half else { return base.loadUnaligned(fromByteOffset: offset, as: Float.self) }
            return Float(Swift.Float16(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
        }

        func write(_ value: Float, _ base: UnsafeMutableRawPointer, component: Int) {
            let offset = component * rawValue
            if self == .half {
                base.storeBytes(of: Swift.Float16(value).bitPattern, toByteOffset: offset, as: UInt16.self)
            } else {
                base.storeBytes(of: value, toByteOffset: offset, as: Float.self)
            }
        }
    }

    let width: Int
    let height: Int
    let precision: Precision
    let pixels: Data
    let orientation: CGImagePropertyOrientation

    init?(width: Int, height: Int, pixels: Data, orientation: CGImagePropertyOrientation = .up) {
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        // The size alone tells the precision, so files saved by earlier versions stay readable.
        guard !pixelOverflow, pixels.count.isMultiple(of: pixelCount),
            let precision = Precision(rawValue: pixels.count / pixelCount / 4),
            pixels.count / pixelCount == precision.bytesPerPixel
        else { return nil }
        self.width = width
        self.height = height
        self.precision = precision
        self.pixels = pixels
        self.orientation = orientation
    }

    var ciImage: CIImage {
        CIImage(
            bitmapData: pixels,
            bytesPerRow: width * precision.bytesPerPixel,
            size: CGSize(width: width, height: height),
            format: precision.format,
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
