//
//  PSDExporter.swift
//  StarStacker
//

import UIKit

struct PSDExporter {
    nonisolated static func makeFlattenedPSDData(from image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return nil }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var data = Data()

        data.append("8BPS".data(using: .ascii) ?? Data())
        data.appendUInt16BE(1)
        data.append(Data(repeating: 0, count: 6))
        data.appendUInt16BE(3)
        data.appendUInt32BE(UInt32(height))
        data.appendUInt32BE(UInt32(width))
        data.appendUInt16BE(8)
        data.appendUInt16BE(3)

        data.appendUInt32BE(0)
        data.appendUInt32BE(0)
        data.appendUInt32BE(0)

        data.appendUInt16BE(0)

        for channel in 0..<3 {
            for index in stride(from: channel, to: rgba.count, by: 4) {
                data.append(rgba[index])
            }
        }

        return data
    }
}
