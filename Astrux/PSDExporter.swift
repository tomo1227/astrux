//
//  PSDExporter.swift
//  Astrux
//

import CoreGraphics
import Foundation

struct PSDExporter {
    nonisolated static func makeFlattenedPSDData(from cgImage: CGImage) -> Data? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        // Deep images keep sixteen bits per channel, which PSD stores in big-endian order.
        let bytesPerComponent = cgImage.bitsPerComponent > 8 ? 2 : 1
        let rowBytes = width * 4 * bytesPerComponent
        var rgba = Data(count: rowBytes * height)
        let didDraw = rgba.withUnsafeMutableBytes { bytes in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8 * bytesPerComponent,
                    bytesPerRow: rowBytes, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        | (bytesPerComponent == 2 ? CGBitmapInfo.byteOrder16Big.rawValue : 0))
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard didDraw else { return nil }

        var data = Data()

        data.append("8BPS".data(using: .ascii) ?? Data())
        data.appendUInt16BE(1)
        data.append(Data(repeating: 0, count: 6))
        data.appendUInt16BE(3)
        data.appendUInt32BE(UInt32(height))
        data.appendUInt32BE(UInt32(width))
        data.appendUInt16BE(UInt16(8 * bytesPerComponent))
        data.appendUInt16BE(3)

        data.appendUInt32BE(0)
        data.appendUInt32BE(0)
        data.appendUInt32BE(0)

        data.appendUInt16BE(0)

        // Color planes follow one another: red, green, then blue.
        let pixelCount = width * height
        var planes = Data(count: pixelCount * 3 * bytesPerComponent)
        planes.withUnsafeMutableBytes { target in
            rgba.withUnsafeBytes { source in
                for channel in 0..<3 {
                    for pixel in 0..<pixelCount {
                        for byte in 0..<bytesPerComponent {
                            target[(channel * pixelCount + pixel) * bytesPerComponent + byte] =
                                source[(pixel * 4 + channel) * bytesPerComponent + byte]
                        }
                    }
                }
            }
        }
        data.append(planes)

        return data
    }
}
