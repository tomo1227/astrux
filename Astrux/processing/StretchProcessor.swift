import Accelerate
import CoreImage
import ImageIO
import UniformTypeIdentifiers

#if !os(macOS)
import UIKit
#endif

nonisolated enum StretchProcessor {
    enum Failure: LocalizedError, Equatable {
        case invalidImage
        case render
        case insufficientMemory

        var errorDescription: String? {
            switch self {
            case .invalidImage: "処理対象の画像を読み込めません。"
            case .render: "画像処理結果を生成できません。"
            case .insufficientMemory: "画像の処理に必要なメモリが不足しています。小さい画像でスタックし直してください。"
            }
        }
    }

    private static let side = 512
    private static let core = 384
    private static let previewMaxDimension = 1400

    static func hasMemoryForOutput(
        byteCount: Int, outputAllocated: Bool, availableBytes: UInt64?
    ) -> Bool {
        guard let availableBytes else { return true }
        // Leave space for the result's display/save copy and for the active tile and render resources.
        let required = UInt64(byteCount) * (outputAllocated ? 1 : 2) + 256 * 1024 * 1024
        return availableBytes >= required
    }

    private static func checkOutputMemory(byteCount: Int, outputAllocated: Bool, context: CIContext) throws {
        guard
            !hasMemoryForOutput(
                byteCount: byteCount, outputAllocated: outputAllocated,
                availableBytes: ImageProcessingMemory.availableBytes)
        else { return }
        context.clearCaches()
        guard
            hasMemoryForOutput(
                byteCount: byteCount, outputAllocated: outputAllocated,
                availableBytes: ImageProcessingMemory.availableBytes)
        else { throw Failure.insufficientMemory }
    }

    /// Applies a nonlinear tone transform to a linear stacked image and returns a new
    /// 8-bit sRGB image. The source StackImage is never modified.
    @concurrent static func apply(
        _ parameters: StretchTransform.Parameters, to source: StackImage,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> StackImage {
        try Task.checkCancellation()
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace,
            let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            !image.extent.isEmpty, !image.extent.isInfinite, image.extent == image.extent.integral
        else { throw Failure.invalidImage }
        let extent = image.extent
        let width = Int(extent.width)
        let height = Int(extent.height)
        let byteCount = width * height * 4
        let context = CIContext(options: [.cacheIntermediates: false])
        try checkOutputMemory(byteCount: byteCount, outputAllocated: false, context: context)
        let side = Self.side
        let core = Self.core
        let margin = (side - core) / 2
        let clamped = image.clampedToExtent()
        let tileCount = ((width - 1) / core + 1) * ((height - 1) / core + 1)
        var completedTiles = 0
        try checkOutputMemory(byteCount: byteCount, outputAllocated: false, context: context)
        var output = Data(count: byteCount)
        try output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw Failure.render }
            for y in stride(from: 0, to: height, by: core) {
                for x in stride(from: 0, to: width, by: core) {
                    try Task.checkCancellation()
                    try checkOutputMemory(byteCount: byteCount, outputAllocated: true, context: context)
                    try autoreleasepool {
                        let tile = CGRect(
                            x: extent.minX + CGFloat(x - margin), y: extent.minY + CGFloat(y - margin),
                            width: CGFloat(side), height: CGFloat(side))
                        var pixels = [Float](repeating: 0, count: side * side * 4)
                        context.render(
                            clamped, toBitmap: &pixels, rowBytes: side * 16,
                            bounds: tile, format: .RGBAf, colorSpace: linear)
                        try StretchProcessor.applyTransform(
                            parameters, to: &pixels, side: side, context: context,
                            colorSpace: linear, tile: tile, margin: margin)
                        let rows = min(core, height - y)
                        let columns = min(core, width - x)
                        let tileRowBytes = columns * 4
                        var rendered = Data(count: tileRowBytes * rows)
                        try rendered.withUnsafeMutableBytes { (tileBytes: UnsafeMutableRawBufferPointer) in
                            guard let tileBase = tileBytes.baseAddress else { throw Failure.render }
                            context.render(
                                resultTile(pixels, side: side, colorSpace: linear),
                                toBitmap: tileBase, rowBytes: tileRowBytes,
                                bounds: CGRect(x: margin, y: margin, width: columns, height: rows),
                                format: .RGBA8, colorSpace: srgb
                            )
                            for row in 0..<rows {
                                let destination = base + ((height - y - rows + row) * width + x) * 4
                                destination.copyMemory(from: tileBase + row * tileRowBytes, byteCount: tileRowBytes)
                            }
                        }
                    }
                    completedTiles += 1
                    progress?(Double(completedTiles) / Double(tileCount))
                }
            }
        }
        try checkOutputMemory(byteCount: byteCount, outputAllocated: true, context: context)
        guard let provider = CGDataProvider(data: output as CFData),
            let result = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw Failure.render }
        return StackImage(cgImage: result)
    }

    /// Renders a tone-transformed preview of a linear image for display only.
    /// Downscales before transforming so slider adjustments stay responsive; the
    /// source image is never modified and the result is never persisted.
    @concurrent static func renderPreview(
        _ parameters: StretchTransform.Parameters, to source: StackImage,
        maxDimension: Int = previewMaxDimension
    ) async throws -> StackImage {
        try Task.checkCancellation()
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace,
            let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            !image.extent.isEmpty, !image.extent.isInfinite
        else { throw Failure.invalidImage }
        var effectiveParameters = parameters
        if parameters.method == .autoMTF {
            effectiveParameters = try await estimatedParameters(
                for: source, targetMedian: parameters.autoTargetMedian)
        }
        let width = Int(image.extent.width)
        let height = Int(image.extent.height)
        let scale = min(1, CGFloat(max(1, maxDimension)) / CGFloat(max(width, height)))
        let previewWidth = max(1, Int((CGFloat(width) * scale).rounded(.down)))
        let previewHeight = max(1, Int((CGFloat(height) * scale).rounded(.down)))
        let context = CIContext(options: [.cacheIntermediates: false])
        let scaled: CIImage
        if abs(scale - 1) < 0.001 {
            scaled = image
        } else {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = image
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1
            scaled =
                (lanczos.outputImage ?? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
                .transformed(
                    by: CGAffineTransform(
                        translationX: image.extent.minX - image.extent.minX * scale,
                        y: image.extent.minY - image.extent.minY * scale))
        }
        let side = Self.side
        let core = Self.core
        let margin = (side - core) / 2
        let extent = CGRect(
            x: image.extent.minX, y: image.extent.minY, width: CGFloat(previewWidth),
            height: CGFloat(previewHeight))
        let clamped = scaled.clampedToExtent()
        var output = Data(count: previewWidth * previewHeight * 4)
        try output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw Failure.render }
            for y in stride(from: 0, to: previewHeight, by: core) {
                for x in stride(from: 0, to: previewWidth, by: core) {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let tile = CGRect(
                            x: extent.minX + CGFloat(x - margin), y: extent.minY + CGFloat(y - margin),
                            width: CGFloat(side), height: CGFloat(side))
                        var pixels = [Float](repeating: 0, count: side * side * 4)
                        context.render(
                            clamped, toBitmap: &pixels, rowBytes: side * 16,
                            bounds: tile, format: .RGBAf, colorSpace: linear)
                        try StretchProcessor.applyTransform(
                            effectiveParameters, to: &pixels, side: side, context: context,
                            colorSpace: linear, tile: tile, margin: margin)
                        let rows = min(core, previewHeight - y)
                        let columns = min(core, previewWidth - x)
                        let tileRowBytes = columns * 4
                        var rendered = Data(count: tileRowBytes * rows)
                        try rendered.withUnsafeMutableBytes { (tileBytes: UnsafeMutableRawBufferPointer) in
                            guard let tileBase = tileBytes.baseAddress else { throw Failure.render }
                            context.render(
                                resultTile(pixels, side: side, colorSpace: linear),
                                toBitmap: tileBase, rowBytes: tileRowBytes,
                                bounds: CGRect(x: margin, y: margin, width: columns, height: rows),
                                format: .RGBA8, colorSpace: srgb
                            )
                            for row in 0..<rows {
                                let destination =
                                    base + ((previewHeight - y - rows + row) * previewWidth + x) * 4
                                destination.copyMemory(
                                    from: tileBase + row * tileRowBytes, byteCount: tileRowBytes)
                            }
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: output as CFData),
            let result = CGImage(
                width: previewWidth, height: previewHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: previewWidth * 4, space: srgb,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw Failure.render }
        return StackImage(cgImage: result)
    }

    private static func resultTile(
        _ pixels: [Float], side: Int, colorSpace: CGColorSpace?
    ) -> CIImage {
        CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: colorSpace
        )
    }

    /// Estimates MTF parameters from a downscaled luminance sample of the linear image.
    /// The source image is never modified; the result is only suggested parameter values.
    @concurrent static func estimatedParameters(
        for source: StackImage, targetMedian: Double = 0.25
    ) async throws -> StretchTransform.Parameters {
        try Task.checkCancellation()
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace,
            !image.extent.isEmpty, !image.extent.isInfinite
        else { throw Failure.invalidImage }
        let width = Int(image.extent.width)
        let height = Int(image.extent.height)
        let scale = min(1, CGFloat(side) / CGFloat(max(width, height)))
        let sampleWidth = max(1, Int((CGFloat(width) * scale).rounded(.down)))
        let sampleHeight = max(1, Int((CGFloat(height) * scale).rounded(.down)))
        var pixels = [Float](repeating: 0, count: sampleWidth * sampleHeight * 4)
        let context = CIContext(options: [.cacheIntermediates: false])
        pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            if let base = buffer.baseAddress {
                context.render(
                    image, toBitmap: base, rowBytes: sampleWidth * 16,
                    bounds: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight),
                    format: .RGBAf, colorSpace: linear)
            }
        }
        let rendered = pixels[sampleWidth * sampleHeight * 4 - 1].isFinite
        guard rendered else { throw Failure.render }
        let samples = StretchTransform.luminanceSamples(
            pixels, width: sampleWidth, height: sampleHeight, luma: StackPixelCombiner.luma)
        guard samples.count >= 8 else { throw Failure.render }
        return StretchTransform.Parameters.estimated(from: samples, targetMedian: targetMedian)
    }

    /// Single-entry tone transform per tile. MTF / Asinh / Histogram are point operations
    /// applied channel-wise (Asinh shares one luminance-derived scale to keep colors);
    /// CLAHE is a luminance-only local contrast pass.
    private static func applyTransform(
        _ parameters: StretchTransform.Parameters, to pixels: inout [Float], side: Int,
        context: CIContext, colorSpace: CGColorSpace?, tile: CGRect, margin: Int
    ) throws {
        let luma = StackPixelCombiner.luma
        let blackPoint = Float(max(0, min(0.999, parameters.blackPoint)))
        let whitePoint = Float(
            max(Double(blackPoint) + 0.001, min(1, parameters.whitePoint)))
        let count = side * side
        switch parameters.resolvedMethod {
        case .manualMTF:
            let midtones = Float(max(0.001, min(0.999, parameters.midtones)))
            for i in 0..<count {
                let p = i * 4
                let alpha = pixels[p + 3]
                guard alpha > 0 else { continue }
                for channel in 0..<3 {
                    pixels[p + channel] =
                        StretchTransform.mtf(
                            pixels[p + channel] / max(alpha, 1e-12), midtones: midtones,
                            blackPoint: blackPoint, whitePoint: whitePoint) * alpha
                }
            }
        case .asinh:
            let stretchFactor = Float(max(0, parameters.stretchFactor))
            for i in 0..<count {
                let p = i * 4
                let alpha = pixels[p + 3]
                guard alpha > 0 else { continue }
                let red = pixels[p] / max(alpha, 1e-12)
                let green = pixels[p + 1] / max(alpha, 1e-12)
                let blue = pixels[p + 2] / max(alpha, 1e-12)
                let (r, g, b) = StretchTransform.asinhStretchRGB(
                    red, green, blue, stretchFactor: stretchFactor, blackPoint: blackPoint,
                    luma: luma)
                pixels[p] = r * alpha
                pixels[p + 1] = g * alpha
                pixels[p + 2] = b * alpha
            }
        case .histogram:
            let gamma = Float(max(0.05, min(4, parameters.gamma)))
            for i in 0..<count {
                let p = i * 4
                let alpha = pixels[p + 3]
                guard alpha > 0 else { continue }
                for channel in 0..<3 {
                    pixels[p + channel] =
                        StretchTransform.histogramStretch(
                            pixels[p + channel] / max(alpha, 1e-12), blackPoint: blackPoint,
                            whitePoint: whitePoint, gamma: gamma) * alpha
                }
            }
        case .clahe:
            StretchTransform.applyCLAHE(
                &pixels, side: side, tileCount: parameters.claheTileCount,
                clipLimit: Float(max(1, parameters.claheClipLimit)),
                strength: Float(max(0, min(1, parameters.claheStrength))), luma: luma)
        case .autoMTF:
            throw StretchTransform.Failure.invalidParameters
        }
    }
}
