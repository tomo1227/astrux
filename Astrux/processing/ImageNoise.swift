import CoreGraphics
import CoreImage

/// The noise of one image, measured once so every tile is denoised with the same strength.
nonisolated struct ImageNoise: Equatable, Sendable {
    private static let maximumSampleSide = 128
    /// The smallest block that every denoising method accepts.
    private static let minimumSampleSide = 8
    private static let samplesPerAxis = 4
    /// Interpolation and demosaicing correlate neighboring pixels, so compare pixels a few steps apart.
    private static let lag = 4
    /// Convolution near the edge of a sample sees repeated pixels.
    private static let border = 12

    /// The deviation of a pixel.
    let pixel: Float
    /// The deviations of the three wavelet layers.
    let layers: [Float]
    /// The deviation of `SharpeningProcessor.starSignal`.
    let star: Float

    /// The median absolute deviation ignores stars, but texture such as a landscape can only add to it.
    init(luminance: [Float], side: Int) throws {
        let border = side > 4 * Self.border ? Self.border : 0
        func deviation(_ values: [Float]) -> Float {
            var kept: [Float] = []
            for y in border..<(side - border) {
                for x in border..<(side - border) { kept.append(abs(values[y * side + x])) }
            }
            return 1.4826 * StackPixelCombiner.quantile(kept.sorted(), percentile: 0.5)
        }
        var differences = [Float](repeating: 0, count: luminance.count)
        for index in luminance.indices {
            let x = index % side
            // The mirrored neighbor keeps the count complete at the right edge.
            differences[index] = luminance[index] - luminance[x + Self.lag < side ? index + Self.lag : index - Self.lag]
        }
        pixel = deviation(differences) / Float(2).squareRoot()
        layers = try SharpeningProcessor.waveletDetails(luminance, side: side).map(deviation)
        star = deviation(try SharpeningProcessor.starSignal(luminance, side: side))
    }

    private init(pixel: Float, layers: [Float], star: Float) {
        self.pixel = pixel
        self.layers = layers
        self.star = star
    }

    /// Combines samples from across an image, favoring smooth sky over samples of a textured landscape.
    init(samples: [ImageNoise]) {
        func low(_ values: [Float]) -> Float {
            let positive = values.filter { $0 > 0 }.sorted()
            return positive.isEmpty ? 0 : StackPixelCombiner.quantile(positive, percentile: 0.25)
        }
        self.init(
            pixel: low(samples.map(\.pixel)),
            layers: (0..<3).map { layer in low(samples.map { $0.layers[layer] }) },
            star: low(samples.map(\.star)))
    }

    /// The noise that each denoising method will meet, including the effect of the methods before it.
    static func beforeEach(
        _ methods: [SharpeningMethod], in image: CIImage, context: CIContext
    ) throws -> [SharpeningMethod: ImageNoise] {
        let denoising = methods.filter(\.isDenoising)
        guard !denoising.isEmpty else { return [:] }
        // A sample larger than the image would contain repeated edge pixels, which have no noise.
        let shorter = Int(min(image.extent.width, image.extent.height))
        let side = min(maximumSampleSide, max(minimumSampleSide, shorter))
        var tiles = try samples(of: image, side: side, context: context)
        var result: [SharpeningMethod: ImageNoise] = [:]
        for (index, method) in denoising.enumerated() {
            try Task.checkCancellation()
            let noise = ImageNoise(samples: try tiles.map { try ImageNoise(luminance: $0, side: side) })
            result[method] = noise
            guard index + 1 < denoising.count else { break }
            tiles = try tiles.map {
                try SharpeningProcessor.filter($0, method: method, side: side, spectrum: nil, noise: noise)
            }
        }
        return result
    }

    private static func samples(of image: CIImage, side: Int, context: CIContext) throws -> [[Float]] {
        let extent = image.extent
        let columns = min(samplesPerAxis, max(1, Int(extent.width) / side))
        let rows = min(samplesPerAxis, max(1, Int(extent.height) / side))
        let clamped = image.clampedToExtent()
        return try (0..<(rows * columns)).map { index in
            try Task.checkCancellation()
            let x = extent.width * (CGFloat(index % columns) + 0.5) / CGFloat(columns)
            let y = extent.height * (CGFloat(index / columns) + 0.5) / CGFloat(rows)
            let half = CGFloat(side / 2)
            let bounds = CGRect(
                x: extent.minX + floor(x) - half, y: extent.minY + floor(y) - half,
                width: CGFloat(side), height: CGFloat(side))
            var pixels = [Float](repeating: 0, count: side * side * 4)
            context.render(
                clamped, toBitmap: &pixels, rowBytes: side * 16, bounds: bounds, format: .RGBAf,
                colorSpace: StackPixelCombiner.colorSpace)
            return SharpeningProcessor.luminance(of: pixels)
        }
    }
}
