import UIKit
import CoreGraphics

protocol StarDetectionImageAdapter: Sendable {
    func makeInput(from image: UIImage, maxDimension: Int) -> StarDetectProcessor.DetectionInput?
}

struct CoreGraphicsStarDetectionImageAdapter: StarDetectionImageAdapter {
    func makeInput(from image: UIImage, maxDimension: Int) -> StarDetectProcessor.DetectionInput? {
        guard let cgImage = image.cgImage else {
            return nil
        }

        let clampedMaxDimension = max(512, min(maxDimension, 4096))
        guard let (grayImage, downScale) = makeGrayImage(from: cgImage, detectMaxSide: UInt32(clampedMaxDimension)) else {
            return nil
        }

        guard let detectionImage = StarDetectProcessor.GrayscaleImage(
            width: grayImage.width,
            height: grayImage.height,
            data: grayImage.data
        ) else {
            return nil
        }

        return StarDetectProcessor.DetectionInput(
            image: detectionImage,
            sourceWidth: cgImage.width,
            sourceHeight: cgImage.height,
            downScale: downScale,
            clampedMaxDimension: clampedMaxDimension
        )
    }

    private struct GrayImageF32 {
        let width: UInt32
        let height: UInt32
        let data: [Float]
    }

    private func makeGrayImage(from cgImage: CGImage, detectMaxSide: UInt32) -> (GrayImageF32, Float)? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let maxSide = max(width, height)
        let downScale: Float
        if maxSide > Int(detectMaxSide) {
            downScale = Float(detectMaxSide) / Float(maxSide)
        } else {
            downScale = 1.0
        }

        let dw = max(1, Int((Float(width) * downScale).rounded()))
        let dh = max(1, Int((Float(height) * downScale).rounded()))

        var rgba = [UInt8](repeating: 0, count: dw * dh * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: &rgba,
                width: dw,
                height: dh,
                bitsPerComponent: 8,
                bytesPerRow: dw * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        bitmap.interpolationQuality = .high
        bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: dw, height: dh))

        var luma = [Float](repeating: 0, count: dw * dh)
        for i in 0..<(dw * dh) {
            let base = i * 4
            let r = Float(rgba[base]) / 255.0
            let g = Float(rgba[base + 1]) / 255.0
            let b = Float(rgba[base + 2]) / 255.0
            luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
        }

        return (GrayImageF32(width: UInt32(dw), height: UInt32(dh), data: luma), downScale)
    }
}
