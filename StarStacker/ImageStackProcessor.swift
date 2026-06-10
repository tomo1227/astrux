//
//  ImageStackProcessor.swift
//  StarStacker
//

import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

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

        let alignedImages = alignImages(preparedImages, context: context, extent: targetExtent)
        guard !alignedImages.isEmpty else { return nil }

        var stacked = alignedImages[0]

        switch mode {
        case .maximum:
            for image in alignedImages.dropFirst() {
                let filter = CIFilter.maximumCompositing()
                filter.inputImage = image
                filter.backgroundImage = stacked
                guard let output = filter.outputImage else { return nil }
                stacked = output.cropped(to: targetExtent)
            }
        case .mean:
            var sumImage = alignedImages[0]
            for image in alignedImages.dropFirst() {
                let addFilter = CIFilter.additionCompositing()
                addFilter.inputImage = image
                addFilter.backgroundImage = sumImage
                guard let output = addFilter.outputImage else { return nil }
                sumImage = output.cropped(to: targetExtent)
            }

            let divisor = CGFloat(alignedImages.count)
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
                original: alignedImages[0],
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

    private static func alignImages(_ images: [CIImage], context: CIContext, extent: CGRect) -> [CIImage] {
        guard let reference = images.first else { return [] }

        let referenceStars = detectStars(in: reference, context: context, extent: extent)
        if referenceStars.count < 6 {
            return images
        }

        return images.enumerated().map { index, image in
            if index == 0 { return image }

            let stars = detectStars(in: image, context: context, extent: extent)
            guard let transform = estimateTransform(moving: stars, reference: referenceStars) else {
                return image
            }

            return apply(transform: transform, to: image, extent: extent)
        }
    }

    private static func detectStars(in image: CIImage, context: CIContext, extent: CGRect) -> [StarPoint] {
        let maxSide = max(extent.width, extent.height)
        let scale = maxSide > 1024 ? (1024 / maxSide) : 1
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent.integral

        let gray = CIFilter.colorControls()
        gray.inputImage = scaled
        gray.saturation = 0

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = gray.outputImage
        blur.radius = 1.2

        let filtered = (blur.outputImage ?? gray.outputImage ?? scaled)
            .cropped(to: scaledExtent)

        guard let cg = context.createCGImage(filtered, from: scaledExtent) else {
            return []
        }

        let width = cg.width
        let height = cg.height
        guard width > 10, height > 10 else { return [] }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return []
        }

        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var luminance = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                luminance[y * width + x] =
                    0.2126 * Float(rgba[i]) +
                    0.7152 * Float(rgba[i + 1]) +
                    0.0722 * Float(rgba[i + 2])
            }
        }

        // LoG approximation with a 4-neighborhood Laplacian.
        var laplacian = [Float](repeating: 0, count: width * height)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let c = luminance[y * width + x]
                let n = luminance[(y - 1) * width + x]
                let s = luminance[(y + 1) * width + x]
                let e = luminance[y * width + (x + 1)]
                let w = luminance[y * width + (x - 1)]
                laplacian[y * width + x] = max(0, 4 * c - n - s - e - w)
            }
        }

        let stats = laplacian.reduce((sum: Float(0), sum2: Float(0), count: Float(0))) { acc, v in
            (acc.sum + v, acc.sum2 + v * v, acc.count + 1)
        }
        let mean = stats.sum / max(stats.count, 1)
        let variance = max(0, stats.sum2 / max(stats.count, 1) - mean * mean)
        let std = sqrt(variance)
        let threshold = mean + std * 2.2

        var stars: [StarPoint] = []
        stars.reserveCapacity(300)

        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                let value = laplacian[y * width + x]
                if value < threshold { continue }

                var localMax = true
                for oy in -1...1 {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        if laplacian[(y + oy) * width + (x + ox)] >= value {
                            localMax = false
                            break
                        }
                    }
                    if !localMax { break }
                }
                if !localMax { continue }

                let sx = Float(CGFloat(x) / scale)
                let sy = Float(CGFloat(y) / scale)
                stars.append(StarPoint(x: sx, y: sy, brightness: value))
            }
        }

        return Array(stars.sorted(by: { $0.brightness > $1.brightness }).prefix(260))
    }

    private static func estimateTransform(moving: [StarPoint], reference: [StarPoint]) -> Transform? {
        let movingTop = Array(moving.prefix(50))
        let referenceTop = Array(reference.prefix(50))
        guard movingTop.count >= 8, referenceTop.count >= 8 else { return nil }

        var bestTransform: Transform?
        var bestInlierCount = 0

        // RANSAC-like random pair matching to estimate translation + rotation.
        for _ in 0..<260 {
            guard let ma = movingTop.randomElement(),
                  let mb = movingTop.randomElement(),
                  let ra = referenceTop.randomElement(),
                  let rb = referenceTop.randomElement() else {
                continue
            }

            let mdx = mb.x - ma.x
            let mdy = mb.y - ma.y
            let rdx = rb.x - ra.x
            let rdy = rb.y - ra.y

            let movingDist = hypotf(mdx, mdy)
            let referenceDist = hypotf(rdx, rdy)
            if movingDist < 12 || referenceDist < 12 { continue }

            let distanceRatio = referenceDist / movingDist
            if distanceRatio < 0.97 || distanceRatio > 1.03 { continue }

            let movingAngle = atan2f(mdy, mdx)
            let referenceAngle = atan2f(rdy, rdx)
            let rotation = referenceAngle - movingAngle
            if abs(rotation) > Float.pi / 5 { continue }

            let cosR = cosf(rotation)
            let sinR = sinf(rotation)
            let dx = ra.x - (ma.x * cosR - ma.y * sinR)
            let dy = ra.y - (ma.x * sinR + ma.y * cosR)
            let candidate = Transform(dx: dx, dy: dy, rotation: rotation)

            let inliers = countInliers(transform: candidate, moving: movingTop, reference: referenceTop)
            if inliers > bestInlierCount {
                bestInlierCount = inliers
                bestTransform = candidate
            }
        }

        guard let transform = bestTransform, bestInlierCount >= 6 else { return nil }
        return transform
    }

    private static func countInliers(transform: Transform, moving: [StarPoint], reference: [StarPoint]) -> Int {
        let cosR = cosf(transform.rotation)
        let sinR = sinf(transform.rotation)
        let thresholdSquared: Float = 64

        var inliers = 0
        for m in moving {
            let tx = m.x * cosR - m.y * sinR + transform.dx
            let ty = m.x * sinR + m.y * cosR + transform.dy

            var bestDistanceSquared = Float.greatestFiniteMagnitude
            for r in reference {
                let dx = tx - r.x
                let dy = ty - r.y
                let d2 = dx * dx + dy * dy
                if d2 < bestDistanceSquared {
                    bestDistanceSquared = d2
                }
            }

            if bestDistanceSquared <= thresholdSquared {
                inliers += 1
            }
        }

        return inliers
    }

    private static func apply(transform: Transform, to image: CIImage, extent: CGRect) -> CIImage {
        let matrix = CGAffineTransform(rotationAngle: CGFloat(transform.rotation))
            .concatenating(CGAffineTransform(translationX: CGFloat(transform.dx), y: CGFloat(transform.dy)))
        return image.transformed(by: matrix).cropped(to: extent)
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
