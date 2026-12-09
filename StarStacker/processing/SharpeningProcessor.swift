import Accelerate
import CoreImage
import ImageIO
import UniformTypeIdentifiers

#if !os(macOS)
import UIKit
#endif

nonisolated enum SharpeningProcessor {
    enum Failure: LocalizedError, Equatable {
        case invalidImage
        case externalRequired
        case invalidExternalImage
        case render
        case convolution(vImage_Error)

        var errorDescription: String? {
            switch self {
            case .invalidImage: "スタック画像を読み込めません。"
            case .externalRequired: "この方式は外部アプリで処理してください。"
            case .invalidExternalImage: "書き出し時と同じ縦横のピクセル数のTIFFを選んでください。"
            case .render: "鮮鋭化画像を生成できません。"
            case .convolution(let error): "鮮鋭化の畳み込みに失敗しました（\(error)）。"
            }
        }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let side = 512
    private static let core = 384
    private static let margin = (side - core) / 2
    private static let standardPSF = gaussian(sigma: 1.1)

    @concurrent static func apply(_ methods: [SharpeningMethod], to source: StackImage) async throws -> StackImage {
        try Task.checkCancellation()
        guard !methods.isEmpty else { return source }
        guard !methods.contains(where: \.isExternal) else { throw Failure.externalRequired }
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace,
            let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            !image.extent.isEmpty, !image.extent.isInfinite, image.extent == image.extent.integral
        else { throw Failure.invalidImage }
        let extent = image.extent
        let width = Int(extent.width)
        let height = Int(extent.height)
        let clamped = image.clampedToExtent()
        let needsSpectrum = methods.contains(.wiener) || methods.contains(.splitBregman)
        let spectrum = needsSpectrum ? SharpeningSpectrum(side: side, kernel: standardPSF) : nil
        if needsSpectrum && spectrum == nil { throw Failure.render }
        var output = Data(count: width * height * 4)
        try output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw Failure.render }
            for y in stride(from: 0, to: height, by: core) {
                for x in stride(from: 0, to: width, by: core) {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let tile = CGRect(
                            x: extent.minX + CGFloat(x - margin), y: extent.minY + CGFloat(y - margin),
                            width: CGFloat(side), height: CGFloat(side))
                        var pixels = [Float](repeating: 0, count: side * side * 4)
                        context.render(
                            clamped, toBitmap: &pixels, rowBytes: side * 16,
                            bounds: tile, format: .RGBAf, colorSpace: linear)
                        let luma = StackPixelCombiner.luma
                        let original = (0..<(side * side)).map { i -> Float in
                            let p = i * 4
                            let alpha = pixels[p + 3]
                            guard alpha > 0 else { return 0 }
                            let rg = pixels[p] * luma.x + pixels[p + 1] * luma.y
                            let b = pixels[p + 2] * luma.z
                            return (rg + b) / alpha
                        }
                        var result = original
                        for method in methods {
                            try Task.checkCancellation()
                            let weights: [Float] =
                                method == .spatialPSF
                                ? (0..<(side * side)).map { i in
                                    let nx = 2 * Float(x - margin + i % side) / Float(max(1, width - 1)) - 1
                                    let ny = 2 * Float(y - margin + i / side) / Float(max(1, height - 1)) - 1
                                    return min(1, (nx * nx + ny * ny) / 2)
                                } : []
                            result = try filter(
                                result, method: method, side: side, spectrum: spectrum, spatialWeights: weights)
                        }
                        for i in original.indices {
                            let p = i * 4
                            let delta = (result[i] - original[i]) * pixels[p + 3]
                            guard delta.isFinite else { throw Failure.render }
                            for channel in 0..<3 { pixels[p + channel] += delta }
                        }
                        let resultTile = CIImage(
                            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
                            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: linear
                        )
                        let rows = min(core, height - y)
                        let columns = min(core, width - x)
                        let tileRowBytes = columns * 4
                        var rendered = Data(count: tileRowBytes * rows)
                        try rendered.withUnsafeMutableBytes { (tileBytes: UnsafeMutableRawBufferPointer) in
                            guard let tileBase = tileBytes.baseAddress else { throw Failure.render }
                            context.render(
                                resultTile, toBitmap: tileBase, rowBytes: tileRowBytes,
                                bounds: CGRect(x: margin, y: margin, width: columns, height: rows),
                                format: .RGBA8, colorSpace: srgb
                            )
                            for row in 0..<rows {
                                let destination = base + ((height - y - rows + row) * width + x) * 4
                                destination.copyMemory(from: tileBase + row * tileRowBytes, byteCount: tileRowBytes)
                            }
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: output as CFData),
            let result = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw Failure.render }
        return StackImage(cgImage: result)
    }

    @concurrent static func externalInput(_ source: StackImage) async throws -> Data {
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace
        else { throw Failure.invalidImage }
        guard let data = context.tiffRepresentation(of: image, format: .RGBA16, colorSpace: linear)
        else { throw Failure.render }
        return data
    }

    @concurrent static func readExternalOutput(_ url: URL, matching source: StackImage) async throws -> StackImage {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetType(data) == UTType.tiff.identifier as CFString,
            let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
            let input = ImageStackProcessor.normalizedCIImage(from: source),
            image.extent.size == input.extent.size
        else { throw Failure.invalidExternalImage }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            let rendered = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: srgb)
        else { throw Failure.render }
        return StackImage(cgImage: rendered)
    }

    static func filter(
        _ source: [Float], method: SharpeningMethod, side: Int,
        spectrum: SharpeningSpectrum?, spatialWeights: [Float] = []
    ) throws -> [Float] {
        switch method {
        case .unsharp:
            let blurred = try blur(source, side: side, kernel: gaussian(sigma: 1.3))
            return zip(source, blurred).map { $0 + 0.55 * ($0 - $1) }
        case .atrous, .multiscaleLinear, .multiscaleMedian:
            var detail = source
            var low = source
            for (layer, gain) in [Float(0.35), 0.22, 0.12].enumerated() {
                let stride = 1 << layer
                let next: [Float]
                switch method {
                case .multiscaleMedian:
                    next = median(low, side: side, stride: stride)
                case .atrous:
                    var kernel = [Float](repeating: 0, count: 4 * stride + 1)
                    for (i, coefficient) in [Float(1), 4, 6, 4, 1].enumerated() {
                        kernel[i * stride] = coefficient / 16
                    }
                    next = try blur(low, side: side, kernel: kernel)
                default:
                    next = try blur(source, side: side, kernel: gaussian(sigma: Float(stride)))
                }
                for i in detail.indices { detail[i] += gain * (low[i] - next[i]) }
                low = next
            }
            return detail
        case .richardsonLucy, .spatialPSF:
            return try richardsonLucy(source, side: side, weights: spatialWeights)
        case .wiener, .splitBregman:
            guard let spectrum else { throw Failure.render }
            return try method == .wiener
                ? wiener(source, spectrum: spectrum)
                : splitBregman(source, side: side, spectrum: spectrum)
        case .blurXTerminator, .cosmicClarity:
            throw Failure.externalRequired
        }
    }

    private static func gaussian(sigma: Float) -> [Float] {
        let radius = Int(ceil(3 * sigma))
        let values = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let sum = values.reduce(0, +)
        return values.map { $0 / sum }
    }

    private static func blur(_ input: [Float], side: Int, kernel: [Float]) throws -> [Float] {
        var result = [Float](repeating: 0, count: input.count)
        let status = input.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                    height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                var target = vImage_Buffer(
                    data: output.baseAddress, height: vImagePixelCount(side),
                    width: vImagePixelCount(side), rowBytes: side * 4)
                return vImageSepConvolve_PlanarF(
                    &source, &target, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count),
                    0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        guard status == kvImageNoError else { throw Failure.convolution(status) }
        return result
    }

    private static func median(_ input: [Float], side: Int, stride: Int) -> [Float] {
        var output = input
        var neighbors = [Float](repeating: 0, count: 9)
        for y in 0..<side {
            let top = max(0, y - stride) * side
            let middle = y * side
            let bottom = min(side - 1, y + stride) * side
            for x in 0..<side {
                let left = max(0, x - stride)
                let right = min(side - 1, x + stride)
                neighbors[0] = input[top + left]
                neighbors[1] = input[top + x]
                neighbors[2] = input[top + right]
                neighbors[3] = input[middle + left]
                neighbors[4] = input[middle + x]
                neighbors[5] = input[middle + right]
                neighbors[6] = input[bottom + left]
                neighbors[7] = input[bottom + x]
                neighbors[8] = input[bottom + right]
                neighbors.sort()
                output[middle + x] = neighbors[4]
            }
        }
        return output
    }

    private static func richardsonLucy(_ input: [Float], side: Int, weights: [Float]) throws -> [Float] {
        let epsilon: Float = 0.000001
        let lowPSF = weights.isEmpty ? standardPSF : gaussian(sigma: 0.85)
        let highPSF = weights.isEmpty ? [] : gaussian(sigma: 1.55)
        func forward(_ values: [Float]) throws -> [Float] {
            let low = try blur(values, side: side, kernel: lowPSF)
            guard !weights.isEmpty else { return low }
            let high = try blur(values, side: side, kernel: highPSF)
            return low.indices.map { low[$0] + weights[$0] * (high[$0] - low[$0]) }
        }
        func adjoint(_ values: [Float]) throws -> [Float] {
            guard !weights.isEmpty else { return try blur(values, side: side, kernel: lowPSF) }
            let high = values.indices.map { values[$0] * weights[$0] }
            let low = vDSP.subtract(values, high)
            return try vDSP.add(blur(low, side: side, kernel: lowPSF), blur(high, side: side, kernel: highPSF))
        }
        let normalization =
            weights.isEmpty
            ? [Float](repeating: 1, count: input.count)
            : try adjoint([Float](repeating: 1, count: input.count))
        let observation = input.map { max(0, $0) }
        var estimate = observation.map { max(epsilon, $0) }
        for _ in 0..<6 {
            try Task.checkCancellation()
            let prediction = try forward(estimate)
            let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
            let correction = try adjoint(ratio)
            for i in estimate.indices { estimate[i] *= correction[i] / max(epsilon, normalization[i]) }
        }
        return estimate
    }

    private static func wiener(_ input: [Float], spectrum: SharpeningSpectrum) -> [Float] {
        var coefficients = spectrum.forward(input)
        for i in input.indices {
            let h = spectrum.psf[i]
            let noiseRatio: Float = 0.035
            let gain = (1 + noiseRatio) * h / (h * h + noiseRatio)
            coefficients.real[i] *= gain
            coefficients.imaginary[i] *= gain
        }
        return spectrum.inverse(&coefficients)
    }

    private static func splitBregman(
        _ input: [Float], side: Int, spectrum: SharpeningSpectrum
    ) throws -> [Float] {
        let observed = spectrum.forward(input)
        let penalty: Float = 0.65
        let threshold: Float = 0.004 / penalty
        let zero = [Float](repeating: 0, count: input.count)
        var dx = zero
        var dy = zero
        var bx = zero
        var by = zero
        var rhs = zero
        var estimate = input
        for _ in 0..<8 {
            try Task.checkCancellation()
            for y in 0..<side {
                let previousRow = (y + side - 1) % side * side
                for x in 0..<side {
                    let i = y * side + x
                    let left = y * side + (x + side - 1) % side
                    let above = previousRow + x
                    rhs[i] = dx[left] - bx[left] - dx[i] + bx[i] + dy[above] - by[above] - dy[i] + by[i]
                }
            }
            var coefficients = spectrum.forward(rhs)
            for i in input.indices {
                let h = spectrum.psf[i]
                let divisor = h * h + penalty * spectrum.laplacian[i]
                coefficients.real[i] = (h * observed.real[i] + penalty * coefficients.real[i]) / divisor
                coefficients.imaginary[i] = (h * observed.imaginary[i] + penalty * coefficients.imaginary[i]) / divisor
            }
            estimate = spectrum.inverse(&coefficients)
            for y in 0..<side {
                let nextRow = (y + 1) % side * side
                for x in 0..<side {
                    let i = y * side + x
                    let vx = estimate[y * side + (x + 1) % side] - estimate[i] + bx[i]
                    let vy = estimate[nextRow + x] - estimate[i] + by[i]
                    let length = hypot(vx, vy)
                    let scale = length > threshold ? 1 - threshold / length : 0
                    dx[i] = vx * scale
                    dy[i] = vy * scale
                    bx[i] = vx - dx[i]
                    by[i] = vy - dy[i]
                }
            }
        }
        return estimate
    }
}
