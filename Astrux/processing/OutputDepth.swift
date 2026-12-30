import CoreGraphics
import CoreImage
import os

/// Color depth of finished images. Sixteen bits keep the smooth tones gained by stacking.
nonisolated enum OutputDepth: Sendable {
    case eight
    /// Used by default; eight bits remain available when a device is short of memory.
    case sixteen

    var bitsPerComponent: Int { self == .sixteen ? 16 : 8 }
    var bytesPerPixel: Int { bitsPerComponent / 2 }
    var format: CIFormat { self == .sixteen ? .RGBA16 : .RGBA8 }

    var bitmapInfo: CGBitmapInfo {
        let alpha = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return self == .sixteen ? alpha.union(.byteOrder16Little) : alpha
    }

    /// Chooses sixteen bits unless the finished image, its display or save copy, and `otherBytes` would not fit.
    static func best(
        pixelCount: Int, otherBytes: UInt64 = 0, availableBytes: UInt64? = ImageProcessingMemory.availableBytes
    ) -> Self {
        guard let availableBytes else { return .sixteen }
        let required =
            Double(pixelCount) * Double(2 * Self.sixteen.bytesPerPixel) + Double(otherBytes)
            + 256 * 1024 * 1024
        guard Double(availableBytes) < required else { return .sixteen }
        Logger(subsystem: "Astrux", category: "OutputDepth").notice(
            "Writing 8-bit output because memory is limited.")
        return .eight
    }

    func image(width: Int, height: Int, provider: CGDataProvider, colorSpace: CGColorSpace) -> CGImage? {
        CGImage(
            width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bytesPerPixel * 8,
            bytesPerRow: width * bytesPerPixel, space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
