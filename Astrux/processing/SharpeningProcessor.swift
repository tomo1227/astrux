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
        case insufficientChromaticStars
        case insufficientChannelPSFStars
        case insufficientKernelStars
        case invalidRestorationFrames
        case insufficientMemory

        var errorDescription: String? {
            switch self {
            case .invalidImage: "処理対象の画像を読み込めません。"
            case .externalRequired: "この方式は外部アプリで処理してください。"
            case .invalidExternalImage: "書き出し時と同じ縦横のピクセル数のTIFFを選んでください。"
            case .render: "画像処理結果を生成できません。"
            case .convolution(let error): "画像処理の畳み込みに失敗しました（\(error)）。"
            case .insufficientChromaticStars: "色ずれを推定できません。飽和していない星を3個以上選択してください。"
            case .insufficientChannelPSFStars: "各色のPSFを推定できません。飽和していない星を3個以上選択してください。"
            case .insufficientKernelStars: "ブレカーネルを推定できません。飽和していない星を3個以上選択してください。"
            case .invalidRestorationFrames: "複数フレーム復元に必要な画像を位置合わせできません。等倍のスタックと2枚以上の元画像を確認してください。"
            case .insufficientMemory: "画像の補正に必要なメモリが不足しています。小さい画像でスタックし直すか、Drizzleを解除してください。"
            }
        }
    }

    private static let externalContext = CIContext(options: [.cacheIntermediates: false])
    private static let side = 512
    private static let core = 384
    private static let standardPSF = gaussian(sigma: 1.1)
    private static let radialDirections = [(-3, 0), (3, 0), (0, -3), (0, 3)]
    private static let flareDirections = [(4, 0), (3, 3), (0, 4), (-3, 3), (-4, 0), (-3, -3), (0, -4), (3, -3)]

    struct RestorationInput: Sendable {
        let images: [StackImage]
        let groundBrushMask: [UInt8]
        let brushMaskResolution: Int
        let options: StarProtection
    }

    static func hasMemoryForOutput(
        byteCount: Int, outputAllocated: Bool, availableBytes: UInt64?
    ) -> Bool {
        guard let availableBytes else { return true }
        // Leave space for the result's display/save copy and for the active tile and render resources.
        let required = UInt64(byteCount) * (outputAllocated ? 1 : 2) + 256 * 1024 * 1024
        return availableBytes >= required
    }

    @concurrent static func apply(
        _ methods: [SharpeningMethod], to source: StackImage, stars: [CGPoint] = [],
        restorationInput: RestorationInput? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> StackImage {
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
        let depth = OutputDepth.best(pixelCount: width * height)
        let byteCount = width * height * depth.bytesPerPixel
        let context = CIContext(options: [.cacheIntermediates: false])
        func checkMemory(outputAllocated: Bool) throws {
            try checkOutputMemory(byteCount: byteCount, outputAllocated: outputAllocated, context: context)
        }
        try checkMemory(outputAllocated: false)
        let frames =
            methods.contains(.multiFrameRestoration)
            ? try prepareRestorationFrames(restorationInput, extent: extent)
            : []
        let side = methods == [.bm3d] ? 128 : Self.side
        let core =
            methods == [.bm3d]
            ? 64
            : methods.contains(.radialComa) || methods.contains(.sagittalFlare) || methods.contains(.spatialAstigmatism)
                ? 320 : Self.core
        let margin = (side - core) / 2
        let clamped = image.clampedToExtent()
        let chromaticShifts =
            methods.contains(.rgbRegistration)
            ? try ChromaticRegistration.estimate(image: image, stars: stars, context: context, colorSpace: linear)
            : nil
        let channelKernels =
            methods.contains(.channelPSF)
            ? try StarPSF.channelGaussianScales(image: source, positions: stars).map { gaussian(sigma: $0) }
            : []
        let estimatedKernel =
            methods.contains(.estimatedBlur) || methods.contains(.blindDeconvolution)
            ? try StarPSF.estimatedKernel(image: source, positions: stars) : []
        let (spectrum, specialSpectra) = try prepareSpectra(for: methods, side: side)
        let noise = try ImageNoise.beforeEach(methods, in: image, context: context)
        let tileCount = ((width - 1) / core + 1) * ((height - 1) / core + 1)
        var completedTiles = 0
        try checkMemory(outputAllocated: false)
        var output = Data(count: byteCount)
        try output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw Failure.render }
            for y in stride(from: 0, to: height, by: core) {
                for x in stride(from: 0, to: width, by: core) {
                    try Task.checkCancellation()
                    try checkMemory(outputAllocated: true)
                    try autoreleasepool {
                        let tile = CGRect(
                            x: extent.minX + CGFloat(x - margin), y: extent.minY + CGFloat(y - margin),
                            width: CGFloat(side), height: CGFloat(side))
                        var pixels = [Float](repeating: 0, count: side * side * 4)
                        context.render(
                            clamped, toBitmap: &pixels, rowBytes: side * 16,
                            bounds: tile, format: .RGBAf, colorSpace: linear)
                        var original = luminance(of: pixels)
                        var result = original
                        func applyLuminance() throws {
                            for i in original.indices {
                                let p = i * 4
                                let delta = (result[i] - original[i]) * pixels[p + 3]
                                guard delta.isFinite else { throw Failure.render }
                                for channel in 0..<3 { pixels[p + channel] += delta }
                            }
                        }
                        for method in methods {
                            try Task.checkCancellation()
                            if method == .rgbRegistration {
                                guard let chromaticShifts else { throw Failure.insufficientChromaticStars }
                                try applyLuminance()
                                ChromaticRegistration.apply(chromaticShifts, to: &pixels, side: side)
                                original = luminance(of: pixels)
                                result = original
                                continue
                            }
                            if method == .channelPSF {
                                try applyLuminance()
                                try deconvolveChannels(&pixels, side: side, kernels: channelKernels)
                                original = luminance(of: pixels)
                                result = original
                                continue
                            }
                            if method == .estimatedBlur {
                                result = try estimatedKernelDeconvolution(result, side: side, kernel: estimatedKernel)
                                continue
                            }
                            if method == .blindDeconvolution {
                                result = try blindDeconvolution(result, side: side, initialKernel: estimatedKernel)
                                    .image
                                continue
                            }
                            if method == .spatialAstigmatism {
                                let weights = spatialAstigmatismWeights(
                                    originX: x - margin, originY: height - (y - margin + side),
                                    width: width, height: height, side: side)
                                result = try spatialAstigmatismDeconvolution(result, side: side, weights: weights)
                                continue
                            }
                            if method == .multiFrameRestoration {
                                result = try multiFrameDeconvolution(
                                    result, side: side, frames: frames, tile: tile, context: context,
                                    colorSpace: linear,
                                    checkMemory: { try checkMemory(outputAllocated: true) }
                                )
                                continue
                            }
                            let weights: [Float] =
                                method == .spatialPSF
                                ? (0..<(side * side)).map { i in
                                    let nx = 2 * Float(x - margin + i % side) / Float(max(1, width - 1)) - 1
                                    let ny = 2 * Float(y - margin + i / side) / Float(max(1, height - 1)) - 1
                                    return min(1, (nx * nx + ny * ny) / 2)
                                } : []
                            let comaWeights =
                                method == .radialComa
                                ? radialComaWeights(
                                    originX: x - margin, originY: height - (y - margin + side),
                                    width: width, height: height, side: side) : []
                            let flareWeights =
                                method == .sagittalFlare
                                ? sagittalFlareWeights(
                                    originX: x - margin, originY: height - (y - margin + side),
                                    width: width, height: height, side: side) : []
                            result = try filter(
                                result, method: method, side: side, spectrum: specialSpectra[method] ?? spectrum,
                                spatialWeights: weights,
                                comaWeights: method == .sagittalFlare ? flareWeights : comaWeights,
                                noise: noise[method])
                        }
                        try applyLuminance()
                        let resultTile = CIImage(
                            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
                            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: linear
                        )
                        let rows = min(core, height - y)
                        let columns = min(core, width - x)
                        let tileRowBytes = columns * depth.bytesPerPixel
                        var rendered = Data(count: tileRowBytes * rows)
                        try rendered.withUnsafeMutableBytes { (tileBytes: UnsafeMutableRawBufferPointer) in
                            guard let tileBase = tileBytes.baseAddress else { throw Failure.render }
                            context.render(
                                resultTile, toBitmap: tileBase, rowBytes: tileRowBytes,
                                bounds: CGRect(x: margin, y: margin, width: columns, height: rows),
                                format: depth.format, colorSpace: srgb
                            )
                            for row in 0..<rows {
                                let destination =
                                    base + ((height - y - rows + row) * width + x) * depth.bytesPerPixel
                                destination.copyMemory(from: tileBase + row * tileRowBytes, byteCount: tileRowBytes)
                            }
                        }
                    }
                    completedTiles += 1
                    progress?(Double(completedTiles) / Double(tileCount))
                }
            }
        }
        try Task.checkCancellation()
        try checkMemory(outputAllocated: true)
        guard let provider = CGDataProvider(data: output as CFData),
            let result = depth.image(width: width, height: height, provider: provider, colorSpace: srgb)
        else { throw Failure.render }
        return StackImage(cgImage: result)
    }

    static func luminance(of pixels: [Float]) -> [Float] {
        let luma = StackPixelCombiner.luma
        return stride(from: 0, to: pixels.count, by: 4).map { p -> Float in
            let alpha = pixels[p + 3]
            guard alpha > 0 else { return 0 }
            let rg = pixels[p] * luma.x + pixels[p + 1] * luma.y
            return (rg + pixels[p + 2] * luma.z) / alpha
        }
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

    private static func prepareRestorationFrames(_ input: RestorationInput?, extent: CGRect) throws -> [CIImage] {
        guard let input,
            let reference = input.images.first.flatMap(ImageStackProcessor.normalizedCIImage),
            reference.extent == extent,
            let prepared = ImageStackProcessor.restorationFrames(
                from: input.images, groundBrushMask: input.groundBrushMask,
                brushMaskResolution: input.brushMaskResolution, options: input.options),
            prepared.count >= 2
        else { throw Failure.invalidRestorationFrames }
        return prepared
    }

    private static func prepareSpectra(
        for methods: [SharpeningMethod], side: Int
    ) throws -> (SharpeningSpectrum?, [SharpeningMethod: SharpeningSpectrum]) {
        let needsSpectrum = methods.contains(.wiener) || methods.contains(.splitBregman)
        let spectrum = needsSpectrum ? SharpeningSpectrum(side: side, kernel: standardPSF) : nil
        if needsSpectrum && spectrum == nil { throw Failure.render }
        var specialSpectra: [SharpeningMethod: SharpeningSpectrum] = [:]
        for method in methods {
            guard specialSpectra[method] == nil else { continue }
            if let direction = method.trackingDirection {
                guard let trackingSpectrum = SharpeningSpectrum(side: side, trackingDirection: direction) else {
                    throw Failure.render
                }
                specialSpectra[method] = trackingSpectrum
            } else if let sigmas = method.astigmatismSigmas {
                guard
                    let spectrum = SharpeningSpectrum(
                        side: side, kernel: gaussian(sigma: sigmas.x), verticalKernel: gaussian(sigma: sigmas.y)
                    )
                else { throw Failure.render }
                specialSpectra[method] = spectrum
            }
        }
        return (spectrum, specialSpectra)
    }

    @concurrent static func externalInput(_ source: StackImage) async throws -> Data {
        guard let image = ImageStackProcessor.normalizedCIImage(from: source),
            let linear = StackPixelCombiner.colorSpace
        else { throw Failure.invalidImage }
        guard let data = externalContext.tiffRepresentation(of: image, format: .RGBA16, colorSpace: linear)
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
            let rendered = externalContext.createCGImage(
                image, from: image.extent,
                format: OutputDepth.best(pixelCount: Int(image.extent.width * image.extent.height)).format,
                colorSpace: srgb)
        else { throw Failure.render }
        return StackImage(cgImage: rendered)
    }

    static func filter(
        _ source: [Float], method: SharpeningMethod, side: Int,
        spectrum: SharpeningSpectrum?, spatialWeights: [Float] = [], comaWeights: [[Float]] = [],
        noise: ImageNoise? = nil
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
        case .radialComa:
            return try asymmetricDeconvolution(
                source, side: side, weights: comaWeights, directions: radialDirections, fraction: 0.25)
        case .sagittalFlare:
            return try asymmetricDeconvolution(
                source, side: side, weights: comaWeights, directions: flareDirections, fraction: 0.4)
        case .wiener, .splitBregman, .trackingHorizontal, .trackingVertical, .trackingDiagonalDown,
            .trackingDiagonalUp, .astigmatismHorizontal, .astigmatismVertical:
            guard let spectrum else { throw Failure.render }
            return try method == .splitBregman
                ? splitBregman(source, side: side, spectrum: spectrum)
                : wiener(source, spectrum: spectrum)
        case .nonLocalMeans, .waveletDenoise, .bm3d:
            return try denoise(source, method: method, side: side, noise: noise)
        case .rgbRegistration, .channelPSF, .estimatedBlur, .blindDeconvolution, .spatialAstigmatism,
            .multiFrameRestoration,
            .blurXTerminator, .cosmicClarity:
            throw Failure.externalRequired
        }
    }

    static func radialComaWeights(
        originX: Int, originY: Int, width: Int, height: Int, side: Int
    ) -> [[Float]] {
        var result = Array(repeating: [Float](repeating: 0, count: side * side), count: 4)
        for i in 0..<(side * side) {
            let x = 2 * Float(originX + i % side) / Float(max(1, width - 1)) - 1
            let y = 2 * Float(originY + i / side) / Float(max(1, height - 1)) - 1
            let sum = abs(x) + abs(y)
            guard sum > 0 else { continue }
            let strength = min(1, hypot(x, y) / sqrt(2))
            result[x < 0 ? 0 : 1][i] = strength * abs(x) / sum
            result[y < 0 ? 2 : 3][i] = strength * abs(y) / sum
        }
        return result
    }

    static func radialComaForward(
        _ input: [Float], side: Int, weights: [[Float]], adjoint: Bool
    ) throws -> [Float] {
        try asymmetricForward(
            input, side: side, weights: weights, directions: radialDirections, fraction: 0.25, adjoint: adjoint)
    }

    static func sagittalFlareWeights(
        originX: Int, originY: Int, width: Int, height: Int, side: Int
    ) -> [[Float]] {
        var result = Array(repeating: [Float](repeating: 0, count: side * side), count: 8)
        for i in 0..<(side * side) {
            let x = 2 * Float(originX + i % side) / Float(max(1, width - 1)) - 1
            let y = 2 * Float(originY + i / side) / Float(max(1, height - 1)) - 1
            let strength = min(1, hypot(x, y) / sqrt(2))
            guard strength > 0 else { continue }
            let angle = atan2(y, x)
            for offset in [-Float.pi / 4, Float.pi / 4] {
                let position = (angle + offset) * 4 / .pi
                let base = Int(floor(position))
                let fraction = position - Float(base)
                let first = ((base % 8) + 8) % 8
                let second = (first + 1) % 8
                result[first][i] += strength * 0.5 * (1 - fraction)
                result[second][i] += strength * 0.5 * fraction
            }
        }
        return result
    }

    static func sagittalFlareForward(
        _ input: [Float], side: Int, weights: [[Float]], adjoint: Bool
    ) throws -> [Float] {
        try asymmetricForward(
            input, side: side, weights: weights, directions: flareDirections, fraction: 0.4, adjoint: adjoint)
    }

    private static func asymmetricForward(
        _ input: [Float], side: Int, weights: [[Float]], directions: [(Int, Int)],
        fraction: Float, adjoint: Bool
    ) throws -> [Float] {
        guard side > 0, input.count == side * side,
            weights.count == directions.count, weights.allSatisfy({ $0.count == input.count })
        else {
            throw Failure.render
        }
        var output = try blur(input, side: side, kernel: standardPSF)
        var scratch = [Float](repeating: 0, count: input.count)
        for (index, direction) in directions.enumerated() {
            try Task.checkCancellation()
            let (dx, dy) = direction
            let weight = weights[index]
            if adjoint {
                for y in 0..<side {
                    let row = y * side
                    let shiftedRow = min(max(y + dy, 0), side - 1) * side
                    for x in 0..<side {
                        let i = row + x
                        scratch[i] = input[shiftedRow + min(max(x + dx, 0), side - 1)] - input[i]
                    }
                }
                let blurred = try blur(scratch, side: side, kernel: standardPSF)
                for i in output.indices { output[i] += fraction * weight[i] * blurred[i] }
            } else {
                vDSP_vmul(input, 1, weight, 1, &scratch, 1, vDSP_Length(input.count))
                let blurred = try blur(scratch, side: side, kernel: standardPSF)
                for y in 0..<side {
                    let row = y * side
                    let shiftedRow = min(max(y - dy, 0), side - 1) * side
                    for x in 0..<side {
                        let i = row + x
                        let shifted = blurred[shiftedRow + min(max(x - dx, 0), side - 1)]
                        output[i] += fraction * (shifted - blurred[i])
                    }
                }
            }
        }
        return output
    }

    private static func asymmetricDeconvolution(
        _ input: [Float], side: Int, weights: [[Float]], directions: [(Int, Int)], fraction: Float
    ) throws -> [Float] {
        let epsilon: Float = 0.000001
        let observation = input.map { max(0, $0) }
        var estimate = observation.map { max(epsilon, $0) }
        let normalizer = try asymmetricForward(
            [Float](repeating: 1, count: input.count), side: side, weights: weights,
            directions: directions, fraction: fraction, adjoint: true)
        for _ in 0..<6 {
            try Task.checkCancellation()
            let prediction = try asymmetricForward(
                estimate, side: side, weights: weights, directions: directions, fraction: fraction, adjoint: false)
            let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
            let correction = try asymmetricForward(
                ratio, side: side, weights: weights, directions: directions, fraction: fraction, adjoint: true)
            for i in estimate.indices {
                estimate[i] *= correction[i] / max(epsilon, normalizer[i])
            }
        }
        return estimate
    }

    private static func denoise(
        _ input: [Float], method: SharpeningMethod, side: Int, noise measured: ImageNoise?
    ) throws -> [Float] {
        let noise = try measured ?? ImageNoise(luminance: input, side: side)
        guard noise.pixel > 0 else { return input }
        var output: [Float]
        switch method {
        case .nonLocalMeans: output = try nonLocalMeans(input, side: side, sigma: noise.pixel)
        case .waveletDenoise: output = try waveletDenoise(input, side: side, noise: noise.layers)
        default: output = try BM3DDenoising.apply(input, side: side, sigma: noise.pixel)
        }
        let protection = try starProtection(input, side: side, deviation: noise.star)
        for i in output.indices { output[i] += protection[i] * (input[i] - output[i]) }
        return output
    }

    /// Correlates the image with a star-sized blob, which lifts faint stars above the pixel noise.
    static func starSignal(_ input: [Float], side: Int) throws -> [Float] {
        let star = try blur(input, side: side, kernel: gaussian(sigma: 1.2))
        let surroundings = try blur(input, side: side, kernel: gaussian(sigma: 3))
        return zip(star, surroundings).map { $0 - $1 }
    }

    /// 1 where a star is certain, 0 where the image is consistent with noise.
    private static func starProtection(_ input: [Float], side: Int, deviation: Float) throws -> [Float] {
        guard deviation > 0 else { return [Float](repeating: 0, count: input.count) }
        return try starSignal(input, side: side).map { min(max($0 / deviation - 4, 0) / 2, 1) }
    }

    private static func nonLocalMeans(_ input: [Float], side: Int, sigma: Float) throws -> [Float] {
        let patch = [Float](repeating: 1 / 3, count: 3)
        let variance = sigma * sigma
        var weighted = input
        var total = [Float](repeating: 1, count: input.count)
        var difference = [Float](repeating: 0, count: input.count)
        for dy in -2...2 {
            for dx in -2...2 where dx != 0 || dy != 0 {
                try Task.checkCancellation()
                for y in 0..<side {
                    let shiftedY = min(max(y + dy, 0), side - 1)
                    for x in 0..<side {
                        let shiftedX = min(max(x + dx, 0), side - 1)
                        let i = y * side + x
                        let delta = input[i] - input[shiftedY * side + shiftedX]
                        difference[i] = delta * delta
                    }
                }
                let distances = try blur(difference, side: side, kernel: patch)
                for y in 0..<side {
                    let shiftedY = min(max(y + dy, 0), side - 1)
                    for x in 0..<side {
                        let shiftedX = min(max(x + dx, 0), side - 1)
                        let i = y * side + x
                        // Equal patches already differ by twice the variance.
                        let weight = exp(-max(distances[i] - 2 * variance, 0) / variance)
                        weighted[i] += weight * input[shiftedY * side + shiftedX]
                        total[i] += weight
                    }
                }
            }
        }
        return weighted.indices.map { weighted[$0] / total[$0] }
    }

    /// The differences between three successive smoothings.
    static func waveletDetails(_ input: [Float], side: Int) throws -> [[Float]] {
        var low = input
        return try (0..<3).map { layer in
            try Task.checkCancellation()
            let stride = 1 << layer
            var kernel = [Float](repeating: 0, count: 4 * stride + 1)
            for (i, coefficient) in [Float(1), 4, 6, 4, 1].enumerated() {
                kernel[i * stride] = coefficient / 16
            }
            let next = try blur(low, side: side, kernel: kernel)
            defer { low = next }
            return zip(low, next).map { $0 - $1 }
        }
    }

    private static func waveletDenoise(_ input: [Float], side: Int, noise: [Float]) throws -> [Float] {
        var output = input
        for (detail, deviation) in zip(try waveletDetails(input, side: side), noise) {
            let threshold = 3 * deviation
            for i in output.indices {
                output[i] -= min(abs(detail[i]), threshold) * (detail[i] < 0 ? -1 : 1)
            }
        }
        return output
    }

    private static func gaussian(sigma: Float) -> [Float] {
        let radius = Int(ceil(3 * sigma))
        let values = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let sum = values.reduce(0, +)
        return values.map { $0 / sum }
    }

    private static func blur(
        _ input: [Float], side: Int, kernel: [Float], verticalKernel: [Float]? = nil
    ) throws -> [Float] {
        var result = [Float](repeating: 0, count: input.count)
        let vertical = verticalKernel ?? kernel
        let status = input.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                    height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                var target = vImage_Buffer(
                    data: output.baseAddress, height: vImagePixelCount(side),
                    width: vImagePixelCount(side), rowBytes: side * 4)
                return vImageSepConvolve_PlanarF(
                    &source, &target, nil, 0, 0, vertical, UInt32(vertical.count), kernel, UInt32(kernel.count),
                    0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        guard status == kvImageNoError else { throw Failure.convolution(status) }
        return result
    }

    static func spatialAstigmatismWeights(
        originX: Int, originY: Int, width: Int, height: Int, side: Int
    ) -> [[Float]] {
        var result = Array(repeating: [Float](repeating: 0, count: side * side), count: 3)
        for i in 0..<(side * side) {
            let x = 2 * Float(originX + i % side) / Float(max(1, width - 1)) - 1
            let y = 2 * Float(originY + i / side) / Float(max(1, height - 1)) - 1
            let radiusSquared = x * x + y * y
            let strength = min(1, sqrt(radiusSquared / 2))
            result[0][i] = 1 - strength
            guard radiusSquared > 0 else { continue }
            result[1][i] = strength * x * x / radiusSquared
            result[2][i] = strength * y * y / radiusSquared
        }
        return result
    }

    static func spatialAstigmatismForward(
        _ input: [Float], side: Int, weights: [[Float]], adjoint: Bool
    ) throws -> [Float] {
        guard weights.count == 3, weights.allSatisfy({ $0.count == input.count }) else { throw Failure.render }
        let narrow = gaussian(sigma: 1)
        let wide = gaussian(sigma: 2)
        let kernels = [(narrow, narrow), (wide, narrow), (narrow, wide)]
        var output = [Float](repeating: 0, count: input.count)
        for i in kernels.indices {
            try Task.checkCancellation()
            let source = adjoint ? input : zip(input, weights[i]).map(*)
            let blurred = try blur(source, side: side, kernel: kernels[i].0, verticalKernel: kernels[i].1)
            for index in output.indices {
                output[index] += adjoint ? blurred[index] * weights[i][index] : blurred[index]
            }
        }
        return output
    }

    static func spatialAstigmatismDeconvolution(
        _ input: [Float], side: Int, weights: [[Float]]
    ) throws -> [Float] {
        let epsilon: Float = 0.000001
        let observation = input.map { max(0, $0) }
        var estimate = observation.map { max(epsilon, $0) }
        let normalization = try spatialAstigmatismForward(
            [Float](repeating: 1, count: input.count), side: side, weights: weights, adjoint: true)
        for _ in 0..<6 {
            let prediction = try spatialAstigmatismForward(estimate, side: side, weights: weights, adjoint: false)
            let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
            let correction = try spatialAstigmatismForward(ratio, side: side, weights: weights, adjoint: true)
            for i in estimate.indices { estimate[i] *= correction[i] / max(epsilon, normalization[i]) }
        }
        return estimate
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

    private static func deconvolveChannels(
        _ pixels: inout [Float], side: Int, kernels: [[Float]]
    ) throws {
        guard kernels.count == 3 else { throw Failure.render }
        for channel in 0..<3 {
            let input = (0..<(side * side)).map { index -> Float in
                let alpha = pixels[4 * index + 3]
                return alpha > 0 ? pixels[4 * index + channel] / alpha : 0
            }
            let output = try richardsonLucy(input, side: side, weights: [], kernel: kernels[channel])
            for i in output.indices {
                guard output[i].isFinite else { throw Failure.render }
                pixels[4 * i + channel] = output[i] * pixels[4 * i + 3]
            }
        }
    }

    private static func multiFrameDeconvolution(
        _ input: [Float], side: Int, frames: [CIImage], tile: CGRect, context: CIContext, colorSpace: CGColorSpace,
        checkMemory: () throws -> Void
    ) throws -> [Float] {
        var observations: [[Float]] = []
        var masks: [[Float]] = []
        for frame in frames {
            try Task.checkCancellation()
            try checkMemory()
            var rgba = [Float](repeating: 0, count: side * side * 4)
            autoreleasepool {
                context.render(
                    frame, toBitmap: &rgba, rowBytes: side * 16, bounds: tile, format: .RGBAf, colorSpace: colorSpace)
            }
            var values = [Float](repeating: 0, count: side * side)
            var mask = values
            for i in values.indices {
                let p = 4 * i
                let alpha = rgba[p + 3]
                guard alpha > 0.001 else { continue }
                mask[i] = alpha
                values[i] = max(0, (0.2126 * rgba[p] + 0.7152 * rgba[p + 1] + 0.0722 * rgba[p + 2]) / alpha)
            }
            observations.append(values)
            masks.append(mask)
        }
        return try multiFrameDeconvolution(input, side: side, observations: observations, masks: masks)
    }

    static func multiFrameDeconvolution(
        _ input: [Float], side: Int, observations: [[Float]], masks: [[Float]]
    ) throws -> [Float] {
        guard observations.count >= 2, observations.count == masks.count,
            observations.allSatisfy({ $0.count == input.count }),
            masks.allSatisfy({ $0.count == input.count })
        else { throw Failure.invalidRestorationFrames }
        let epsilon: Float = 0.000001
        var estimate = input.map { max(epsilon, $0) }
        var normalizer = [Float](repeating: 0, count: input.count)
        for mask in masks {
            let blurred = try blur(mask, side: side, kernel: standardPSF)
            for i in normalizer.indices { normalizer[i] += blurred[i] }
        }
        for _ in 0..<6 {
            try Task.checkCancellation()
            let prediction = try blur(estimate, side: side, kernel: standardPSF)
            var total = [Float](repeating: 0, count: input.count)
            for (observation, mask) in zip(observations, masks) {
                let ratio = observation.indices.map { observation[$0] * mask[$0] / max(epsilon, prediction[$0]) }
                let correction = try blur(ratio, side: side, kernel: standardPSF)
                for i in total.indices { total[i] += correction[i] }
            }
            for i in estimate.indices where normalizer[i] > epsilon {
                estimate[i] *= total[i] / normalizer[i]
            }
        }
        return estimate
    }

    static func kernelConvolution(
        _ input: [Float], side: Int, kernel: [Float], kernelSide: Int
    ) throws -> [Float] {
        guard input.count == side * side, kernelSide > 0, kernelSide % 2 == 1,
            kernel.count == kernelSide * kernelSide
        else { throw Failure.render }
        var result = [Float](repeating: 0, count: input.count)
        let status = input.withUnsafeBufferPointer { sourceValues in
            result.withUnsafeMutableBufferPointer { targetValues in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: sourceValues.baseAddress),
                    height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                var target = vImage_Buffer(
                    data: targetValues.baseAddress, height: vImagePixelCount(side),
                    width: vImagePixelCount(side), rowBytes: side * 4)
                return vImageConvolve_PlanarF(
                    &source, &target, nil, 0, 0, kernel, UInt32(kernelSide), UInt32(kernelSide), 0,
                    vImage_Flags(kvImageEdgeExtend))
            }
        }
        guard status == kvImageNoError else { throw Failure.convolution(status) }
        return result
    }

    static func estimatedKernelDeconvolution(
        _ input: [Float], side: Int, kernel: [Float]
    ) throws -> [Float] {
        let kernelSide = 11
        guard kernel.count == kernelSide * kernelSide else { throw Failure.render }
        let forward = Array(kernel.reversed())
        let epsilon: Float = 0.000001
        let observation = input.map { max(0, $0) }
        var estimate = observation.map { max(epsilon, $0) }
        for _ in 0..<6 {
            try Task.checkCancellation()
            let prediction = try kernelConvolution(estimate, side: side, kernel: forward, kernelSide: kernelSide)
            let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
            let correction = try kernelConvolution(ratio, side: side, kernel: kernel, kernelSide: kernelSide)
            for i in estimate.indices { estimate[i] *= correction[i] }
        }
        return estimate
    }

    static func blindDeconvolution(
        _ input: [Float], side: Int, initialKernel: [Float]
    ) throws -> (image: [Float], kernel: [Float]) {
        let kernelSide = 11
        let epsilon: Float = 0.000001
        guard input.count == side * side, side >= kernelSide, side.nonzeroBitCount == 1,
            initialKernel.count == kernelSide * kernelSide,
            initialKernel.allSatisfy({ $0.isFinite && $0 >= 0 }),
            let spectrum = SharpeningSpectrum(side: side, kernel: [1])
        else { throw Failure.render }
        let observation = input.map { max(0, $0) }
        var estimate = observation.map { max(epsilon, $0) }
        var kernel = initialKernel.map { max(0.00001, $0) }
        let initialSum = kernel.reduce(0, +)
        guard initialSum > 0 else { throw Failure.render }
        for i in kernel.indices { kernel[i] /= initialSum }
        for _ in 0..<4 {
            try Task.checkCancellation()
            let forward = Array(kernel.reversed())
            for _ in 0..<2 {
                let prediction = try kernelConvolution(estimate, side: side, kernel: forward, kernelSide: kernelSide)
                let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
                let correction = try kernelConvolution(ratio, side: side, kernel: kernel, kernelSide: kernelSide)
                for i in estimate.indices { estimate[i] *= correction[i] }
            }
            let prediction = try kernelConvolution(estimate, side: side, kernel: forward, kernelSide: kernelSide)
            let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
            let signalSpectrum = spectrum.forward(estimate)
            let ratioSpectrum = spectrum.forward(ratio)
            var cross = signalSpectrum
            for i in cross.real.indices {
                let real = signalSpectrum.real[i]
                let imaginary = signalSpectrum.imaginary[i]
                cross.real[i] = real * ratioSpectrum.real[i] + imaginary * ratioSpectrum.imaginary[i]
                cross.imaginary[i] = real * ratioSpectrum.imaginary[i] - imaginary * ratioSpectrum.real[i]
            }
            let correlation = spectrum.inverse(&cross)
            let normalization = max(epsilon, estimate.reduce(0, +))
            for i in kernel.indices {
                let dx = i % kernelSide - kernelSide / 2
                let dy = i / kernelSide - kernelSide / 2
                let index = ((dy + side) % side) * side + (dx + side) % side
                let update = max(epsilon, correlation[index] / normalization)
                kernel[i] *= sqrt(update)
            }
            let sum = kernel.reduce(0, +)
            guard sum.isFinite, sum > 0 else { throw Failure.render }
            for i in kernel.indices { kernel[i] /= sum }
        }
        guard estimate.allSatisfy(\.isFinite) else { throw Failure.render }
        return (estimate, kernel)
    }

    private static func richardsonLucy(
        _ input: [Float], side: Int, weights: [Float], kernel: [Float]? = nil
    ) throws -> [Float] {
        let epsilon: Float = 0.000001
        let lowPSF = weights.isEmpty ? kernel ?? standardPSF : gaussian(sigma: 0.85)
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
