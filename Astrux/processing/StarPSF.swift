import CoreGraphics
import CoreImage
import Foundation

nonisolated enum StarPSF {
    enum Model: String, CaseIterable, Identifiable, Codable, Sendable {
        case gaussian = "Gaussian"
        case moffat = "Moffat"

        var id: Self { self }
    }

    struct Fit: Sendable {
        let fwhm: Double
        let scale: Double
        let beta: Double?
        let error: Double
    }

    enum Failure: LocalizedError {
        case invalidImage
        case noUsableStars

        var errorDescription: String? {
            switch self {
            case .invalidImage: "画像を読み込めません。"
            case .noUsableStars: "推定できる星がありません。星を検出・選択してから再実行してください。"
            }
        }
    }

    @concurrent static func estimate(
        image: StackImage, positions: [CGPoint], model: Model
    ) async throws -> [Fit] {
        let patches = try sample(image: image, positions: positions)
        let results = patches.compactMap { rgba in
            let pixels = (0..<(21 * 21)).map { i in
                Double(0.2126 * rgba[4 * i] + 0.7152 * rgba[4 * i + 1] + 0.0722 * rgba[4 * i + 2])
            }
            return fit(pixels, side: 21, model: model)
        }
        guard !results.isEmpty else { throw Failure.noUsableStars }
        return results
    }

    static func channelGaussianScales(image: StackImage, positions: [CGPoint]) throws -> [Float] {
        let patches = try sample(image: image, positions: positions)
        var scales: [Float] = []
        for channel in 0..<3 {
            var fits: [Double] = []
            for rgba in patches {
                try Task.checkCancellation()
                let values = (0..<(21 * 21)).map { Double(rgba[4 * $0 + channel]) }
                if let fit = fit(values, side: 21, model: .gaussian) { fits.append(fit.scale) }
            }
            guard fits.count >= 3 else { throw SharpeningProcessor.Failure.insufficientChannelPSFStars }
            fits.sort()
            scales.append(Float(fits[fits.count / 2]))
        }
        return scales
    }

    static func estimatedKernel(image: StackImage, positions: [CGPoint]) throws -> [Float] {
        let patches = try sample(image: image, positions: positions)
        let side = 21
        let kernelSide = 11
        var kernels: [[Float]] = []
        for rgba in patches {
            try Task.checkCancellation()
            let values = (0..<(side * side)).map { i in
                0.2126 * rgba[4 * i] + 0.7152 * rgba[4 * i + 1] + 0.0722 * rgba[4 * i + 2]
            }
            let edge = values.indices.filter {
                $0 / side == 0 || $0 / side == side - 1 || $0 % side == 0 || $0 % side == side - 1
            }.map { values[$0] }.sorted()
            let background = edge[edge.count / 2]
            let candidates = values.indices.filter {
                abs($0 % side - 10) <= 4 && abs($0 / side - 10) <= 4
            }
            guard let peak = candidates.max(by: { values[$0] < values[$1] }),
                values[peak] - background > 0.01, values[peak] < 0.98
            else { continue }
            let centerX = peak % side
            let centerY = peak / side
            var kernel = (0..<(kernelSide * kernelSide)).map { i in
                let x = centerX + i % kernelSide - kernelSide / 2
                let y = centerY + i / kernelSide - kernelSide / 2
                return max(0, values[y * side + x] - background)
            }
            let sum = kernel.reduce(0, +)
            guard sum > 0 else { continue }
            for i in kernel.indices { kernel[i] /= sum }
            kernels.append(kernel)
        }
        guard kernels.count >= 3 else { throw SharpeningProcessor.Failure.insufficientKernelStars }
        var median = (0..<(kernelSide * kernelSide)).map { i in
            let values = kernels.map { $0[i] }.sorted()
            return values[values.count / 2]
        }
        let sum = median.reduce(0, +)
        guard sum > 0 else { throw SharpeningProcessor.Failure.insufficientKernelStars }
        for i in median.indices { median[i] /= sum }
        return median
    }

    private static func sample(image: StackImage, positions: [CGPoint]) throws -> [[Float]] {
        guard let source = ImageStackProcessor.normalizedCIImage(from: image),
            let colorSpace = StackPixelCombiner.colorSpace,
            !source.extent.isEmpty, !source.extent.isInfinite
        else { throw Failure.invalidImage }
        let context = CIContext(options: [.cacheIntermediates: false])
        let side = 21
        let half = side / 2
        var patches: [[Float]] = []
        for position in positions.prefix(100) {
            try Task.checkCancellation()
            guard position.x.isFinite, position.y.isFinite,
                (0...1).contains(position.x), (0...1).contains(position.y)
            else { continue }
            let x = source.extent.minX + position.x * source.extent.width
            let y = source.extent.maxY - position.y * source.extent.height
            let bounds = CGRect(x: floor(x) - CGFloat(half), y: floor(y) - CGFloat(half), width: 21, height: 21)
            guard source.extent.contains(bounds) else { continue }
            var rgba = [Float](repeating: 0, count: side * side * 4)
            context.render(
                source, toBitmap: &rgba, rowBytes: side * 16, bounds: bounds, format: .RGBAf,
                colorSpace: colorSpace)
            guard stride(from: 3, to: rgba.count, by: 4).allSatisfy({ rgba[$0] > 0.99 }) else { continue }
            patches.append(rgba)
        }
        return patches
    }

    static func fit(_ pixels: [Double], side: Int, model: Model) -> Fit? {
        guard side >= 7, pixels.count == side * side, pixels.allSatisfy(\.isFinite) else { return nil }
        let edge = pixels.indices.filter {
            $0 / side == 0 || $0 / side == side - 1 || $0 % side == 0 || $0 % side == side - 1
        }.map { pixels[$0] }.sorted()
        let background = edge[edge.count / 2]
        let center = side / 2
        let search = max(1, side / 5)
        let candidates = pixels.indices.filter {
            abs($0 % side - center) <= search && abs($0 / side - center) <= search
        }
        guard let peak = candidates.max(by: { pixels[$0] < pixels[$1] }),
            pixels[peak] - background > 0.001, pixels[peak] < 0.98
        else { return nil }

        // Fit a circular profile; amplitude and background are solved by linear least squares.
        var parameters = [Double(peak % side), Double(peak / side), 2.0, 2.5]
        var steps = [1.0, 1.0, 1.0, 1.0]
        func evaluate(_ p: [Double]) -> (Double, Double) {
            guard p[0] >= Double(center - search), p[0] <= Double(center + search),
                p[1] >= Double(center - search), p[1] <= Double(center + search),
                p[2] >= 0.5, p[2] <= Double(side) / 3, p[3] >= 1.1, p[3] <= 8
            else { return (.infinity, 0) }
            var sum = 0.0
            var sumSquared = 0.0
            var cross = 0.0
            var valueSum = 0.0
            for i in pixels.indices {
                let dx = Double(i % side) - p[0]
                let dy = Double(i / side) - p[1]
                let radius = (dx * dx + dy * dy) / (p[2] * p[2])
                let shape = model == .gaussian ? exp(-radius / 2) : pow(1 + radius, -p[3])
                sum += shape
                sumSquared += shape * shape
                cross += shape * pixels[i]
                valueSum += pixels[i]
            }
            let count = Double(pixels.count)
            let denominator = sumSquared - sum * sum / count
            guard denominator > 0 else { return (.infinity, 0) }
            let amplitude = (cross - sum * valueSum / count) / denominator
            guard amplitude > 0 else { return (.infinity, 0) }
            let offset = (valueSum - amplitude * sum) / count
            var error = 0.0
            for i in pixels.indices {
                let dx = Double(i % side) - p[0]
                let dy = Double(i / side) - p[1]
                let radius = (dx * dx + dy * dy) / (p[2] * p[2])
                let shape = model == .gaussian ? exp(-radius / 2) : pow(1 + radius, -p[3])
                let residual = pixels[i] - offset - amplitude * shape
                error += residual * residual
            }
            return (error, amplitude)
        }
        var best = evaluate(parameters)
        for _ in 0..<80 {
            var improved = false
            for index in 0..<(model == .gaussian ? 3 : 4) {
                for direction in [-1.0, 1.0] {
                    var candidate = parameters
                    candidate[index] += direction * steps[index]
                    let score = evaluate(candidate)
                    if score.0 < best.0 {
                        parameters = candidate
                        best = score
                        improved = true
                    }
                }
            }
            if !improved {
                steps = steps.map { $0 / 2 }
                if steps.allSatisfy({ $0 < 0.002 }) { break }
            }
        }
        guard best.0.isFinite, best.1 > 0 else { return nil }
        let error = sqrt(best.0 / Double(pixels.count)) / best.1
        guard error < 0.15 else { return nil }
        let fwhm =
            model == .gaussian
            ? 2 * sqrt(2 * log(2)) * parameters[2]
            : 2 * parameters[2] * sqrt(pow(2, 1 / parameters[3]) - 1)
        return Fit(
            fwhm: fwhm, scale: parameters[2], beta: model == .moffat ? parameters[3] : nil, error: error
        )
    }
}
