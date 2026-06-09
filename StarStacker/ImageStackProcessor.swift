//
//  ImageStackProcessor.swift
//  StarStacker
//

import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

struct ImageStackProcessor {
    nonisolated static func buildStackedImage(
        from uiImages: [UIImage],
        mode: StackMode,
        preserveForeground: Bool,
        feather: Double,
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> UIImage? {
        guard let first = uiImages.first,
              let firstCI = normalizedCIImage(from: first) else {
            return nil
        }

        let context = CIContext()
        let targetExtent = firstCI.extent.integral

        let preparedImages = uiImages.compactMap { image -> CIImage? in
            guard let ci = normalizedCIImage(from: image) else { return nil }
            return fitToExtent(ci, target: targetExtent)
        }

        guard preparedImages.count >= 2 else { return nil }

        var stacked = preparedImages[0]

        switch mode {
        case .maximum:
            for image in preparedImages.dropFirst() {
                let filter = CIFilter.maximumCompositing()
                filter.inputImage = image
                filter.backgroundImage = stacked
                guard let output = filter.outputImage else { return nil }
                stacked = output.cropped(to: targetExtent)
            }
        case .average:
            var sumImage = preparedImages[0]
            for image in preparedImages.dropFirst() {
                let addFilter = CIFilter.additionCompositing()
                addFilter.inputImage = image
                addFilter.backgroundImage = sumImage
                guard let output = addFilter.outputImage else { return nil }
                sumImage = output.cropped(to: targetExtent)
            }

            let divisor = CGFloat(preparedImages.count)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = sumImage
            matrix.rVector = CIVector(x: 1.0 / divisor, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: 1.0 / divisor, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: 1.0 / divisor, w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

            guard let output = matrix.outputImage else { return nil }
            stacked = output.cropped(to: targetExtent)
        }

        if preserveForeground {
            stacked = blendForeground(
                stacked: stacked,
                original: preparedImages[0],
                extent: targetExtent,
                feather: feather,
                groundBrushMask: groundBrushMask,
                brushMaskResolution: brushMaskResolution
            )
        }

        guard let cgImage = context.createCGImage(stacked, from: targetExtent) else {
            return nil
        }

        return UIImage(cgImage: cgImage, scale: first.scale, orientation: .up)
    }

    nonisolated static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) -> UIImage? {
        guard resolution > 0, mask.count == resolution * resolution else { return nil }

        let maxValue = mask.max() ?? 0
        if maxValue == 0 { return nil }

        var rgba = [UInt8](repeating: 0, count: resolution * resolution * 4)
        for i in 0..<(resolution * resolution) {
            let strength = mask[i]
            let alpha = UInt8(Double(strength) * 0.42)
            rgba[i * 4 + 3] = alpha

            // premultiplied alpha to avoid edge color bleed.
            rgba[i * 4] = UInt8((Int(alpha) * 255) / 255)
            rgba[i * 4 + 1] = UInt8((Int(alpha) * 90) / 255)
            rgba[i * 4 + 2] = UInt8((Int(alpha) * 40) / 255)
        }

        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cgImage = CGImage(
                width: resolution,
                height: resolution,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: resolution * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }

    private static func normalizedCIImage(from image: UIImage) -> CIImage? {
        if let cgImage = image.cgImage {
            return CIImage(cgImage: cgImage)
                .oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        if let ciImage = image.ciImage {
            return ciImage.oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        return nil
    }

    private static func fitToExtent(_ image: CIImage, target: CGRect) -> CIImage {
        let sx = target.width / image.extent.width
        let sy = target.height / image.extent.height
        let scale = max(sx, sy)

        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let tx = target.midX - scaled.extent.midX
        let ty = target.midY - scaled.extent.midY

        return scaled
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .cropped(to: target)
    }

    private static func blendForeground(
        stacked: CIImage,
        original: CIImage,
        extent: CGRect,
        feather: Double,
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> CIImage {
        guard let mask = makeGroundMask(
            extent: extent,
            feather: feather,
            groundBrushMask: groundBrushMask,
            brushMaskResolution: brushMaskResolution
        ) else {
            return stacked
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = stacked
        blend.backgroundImage = original
        blend.maskImage = mask

        return (blend.outputImage ?? stacked).cropped(to: extent)
    }

    private static func makeGroundMask(
        extent: CGRect,
        feather: Double,
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> CIImage? {
        guard brushMaskResolution > 0,
              groundBrushMask.count == brushMaskResolution * brushMaskResolution else {
            return nil
        }

        let maskWidth = 1024
        let ratio = Double(extent.height / max(extent.width, 1))
        let maskHeight = max(Int(Double(maskWidth) * ratio), 64)
        var bytes = [UInt8](repeating: 0, count: maskWidth * maskHeight)

        for x in 0..<maskWidth {
            for y in 0..<maskHeight {
                let bx = min(brushMaskResolution - 1, (x * brushMaskResolution) / maskWidth)
                let by = min(brushMaskResolution - 1, (y * brushMaskResolution) / maskHeight)
                let groundValue = Int(groundBrushMask[by * brushMaskResolution + bx])

                // blendWithMask expects white=stacked, black=original.
                bytes[y * maskWidth + x] = UInt8(255 - groundValue)
            }
        }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgMask = CGImage(
                width: maskWidth,
                height: maskHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: maskWidth,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        var mask = CIImage(cgImage: cgMask)
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(maskWidth), y: extent.height / CGFloat(maskHeight)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)

        let blurRadius = max(0.8, extent.height * CGFloat(feather) * 0.5)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mask
        blur.radius = Float(blurRadius)

        mask = (blur.outputImage ?? mask)
            .clampedToExtent()
            .cropped(to: extent)

        return mask
    }
}
