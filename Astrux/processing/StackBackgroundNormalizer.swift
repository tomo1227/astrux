import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import simd

nonisolated enum StackBackgroundNormalizer {
    /// Matches every image to the first one with a transparency scale and a separate offset for each color channel.
    static func normalize(
        _ images: [CIImage], mask: CIImage?, extent: CGRect, context: CIContext, fractionalCoverage: Bool = false,
        scales: [Float]? = nil
    ) -> [CIImage]? {
        guard let reference = images.first, (scales?.count ?? images.count) == images.count else { return nil }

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
        let referenceColors = eligible.map { color(referencePixels, at: $0) }
        var normalized = [reference]
        for (index, image) in images.enumerated().dropFirst() {
            guard !Task.isCancelled else { return nil }
            let scale = scales?[index] ?? 1
            let pixels = render(image)
            var differences = [[Float]](repeating: [], count: 3)
            for (sample, offset) in eligible.enumerated() where pixels[offset + 3] >= minimumCoverage {
                let difference = referenceColors[sample] - scale * color(pixels, at: offset)
                guard difference.x.isFinite, difference.y.isFinite, difference.z.isFinite else { continue }
                for channel in 0..<3 { differences[channel].append(difference[channel]) }
            }
            // With too little overlap there is no reliable background correction.
            guard differences[0].count >= min(16, pixelCount) else {
                normalized.append(image)
                continue
            }

            let offsets = SIMD3(
                differences.map { StackPixelCombiner.quantile($0.sorted(), percentile: 0.5) })
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            let gain = CGFloat(scale)
            matrix.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
            matrix.biasVector = CIVector(x: CGFloat(offsets.x), y: CGFloat(offsets.y), z: CGFloat(offsets.z), w: 0)
            guard let corrected = matrix.outputImage else { return nil }
            normalized.append(corrected.cropped(to: extent))
        }
        return normalized
    }

    private static func color(_ pixels: [Float], at offset: Int) -> SIMD3<Float> {
        SIMD3(pixels[offset], pixels[offset + 1], pixels[offset + 2]) / pixels[offset + 3]
    }
}
