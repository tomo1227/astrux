import CoreImage
import CoreImage.CIFilterBuiltins

nonisolated enum LuminanceHistogram {
    typealias Distribution = (before: [Double], after: [Double])

    private static let binCount = 256
    private static let context = CIContext(options: [.cacheIntermediates: false])

    @concurrent static func compare(before: StackImage, after: StackImage) async -> Distribution? {
        guard !Task.isCancelled, let beforeBins = distribution(of: before),
            !Task.isCancelled, let afterBins = distribution(of: after)
        else { return nil }
        return (beforeBins, afterBins)
    }

    private static func distribution(of image: StackImage) -> [Double]? {
        guard let input = ImageStackProcessor.normalizedCIImage(from: image),
            !input.extent.isEmpty, !input.extent.isInfinite
        else { return nil }

        let luminance = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let grayscale = CIFilter.colorMatrix()
        grayscale.inputImage = input
        grayscale.rVector = luminance
        grayscale.gVector = luminance
        grayscale.bVector = luminance

        let histogram = CIFilter.areaHistogram()
        histogram.inputImage = grayscale.outputImage
        histogram.extent = input.extent
        histogram.count = binCount
        histogram.scale = 1
        guard let output = histogram.outputImage else { return nil }

        var rgba = [Float](repeating: 0, count: binCount * 4)
        rgba.withUnsafeMutableBytes { bytes in
            guard let buffer = bytes.baseAddress else { return }
            context.render(
                output, toBitmap: buffer, rowBytes: bytes.count, bounds: output.extent,
                format: .RGBAf, colorSpace: nil)
        }
        let counts = stride(from: 0, to: rgba.count, by: 4).map { Double(rgba[$0]) }
        let total = counts.reduce(0, +)
        guard total.isFinite, total > 0 else { return nil }
        return counts.map { $0 / total }
    }
}
