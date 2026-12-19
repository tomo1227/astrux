import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import simd

nonisolated enum StackBackgroundNormalizer {
    static func normalize(
        _ images: [CIImage], mask: CIImage?, extent: CGRect, context: CIContext, fractionalCoverage: Bool = false
    ) -> (images: [CIImage], weights: [Float])? {
        guard let reference = images.first else { return nil }

        let scale = min(1, 128 / max(extent.width, extent.height))
        let toSample = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .scaledBy(x: scale, y: scale)
        let bounds = CGRect(origin: .zero, size: CGSize(width: extent.width * scale, height: extent.height * scale))
            .integral
        let pixelCount = Int(bounds.width * bounds.height)
        func render(_ image: CIImage) -> [Float] {
            var pixels = [Float](repeating: 0, count: pixelCount * 4)
            context.render(
                image.transformed(by: toSample), toBitmap: &pixels,
                rowBytes: Int(bounds.width) * 4 * MemoryLayout<Float>.stride,
                bounds: bounds, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
            )
            return pixels
        }

        let referencePixels = render(reference)
        let maskPixels = mask.map(render)
        let minimumCoverage: Float = fractionalCoverage ? 0.1 : 0.999
        let eligible = Swift.stride(from: 0, to: pixelCount * 4, by: 4).filter {
            referencePixels[$0 + 3] >= minimumCoverage && (maskPixels?[$0] ?? 1) >= 0.5
        }
        let referenceLuma = eligible.map { luminance(referencePixels, at: $0) }
        var normalized = [reference]
        var weights: [Float] = [1]
        for image in images.dropFirst() {
            guard !Task.isCancelled else { return nil }
            let pixels = render(image)
            var differences = [Float]()
            var levels = [Float]()
            differences.reserveCapacity(eligible.count)
            levels.reserveCapacity(eligible.count)
            for (index, offset) in eligible.enumerated() where pixels[offset + 3] >= minimumCoverage {
                let difference = referenceLuma[index] - luminance(pixels, at: offset)
                guard difference.isFinite else { continue }
                differences.append(difference)
                levels.append(referenceLuma[index])
            }
            // With too little overlap there is no reliable background correction.
            guard differences.count >= min(16, pixelCount) else {
                normalized.append(image)
                weights.append(1)
                continue
            }

            let offset = StackPixelCombiner.quantile(differences.sorted(), percentile: 0.5)
            let level = StackPixelCombiner.quantile(levels.sorted(), percentile: 0.5)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            let bias = CGFloat(offset)
            matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
            guard let corrected = matrix.outputImage else { return nil }
            normalized.append(corrected.cropped(to: extent))
            weights.append(1 / (1 + 2.2 * abs(offset) / max(level, 0.04)))
        }
        return (normalized, weights)
    }

    private static func luminance(_ pixels: [Float], at offset: Int) -> Float {
        let rgb = SIMD3(pixels[offset], pixels[offset + 1], pixels[offset + 2]) / pixels[offset + 3]
        return simd_dot(rgb, StackPixelCombiner.luma)
    }
}
