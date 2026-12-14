import Accelerate
import CoreGraphics
import Foundation

nonisolated struct StarDetectProcessor {
    static func percentage(forMaxDimension dimension: Double, imageLongSide: Int) -> Double {
        min(max((dimension / Double(imageLongSide) * 100).rounded(), 1), 100)
    }

    static func maxDimension(forPercentage percentage: Double, imageLongSide: Int) -> Int {
        max(1, Int((Double(imageLongSide) * min(max(percentage, 1), 100) / 100).rounded()))
    }

    enum ResolutionFailure: LocalizedError {
        case invalidImage
        case imageTooLarge
        case insufficientMemory
        case processingFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage:
                "星検出に使用する画像を読み込めませんでした。"
            case .imageTooLarge:
                "検出画像が大きすぎます。検出解像度を下げてください。"
            case .insufficientMemory:
                "星検出に必要なメモリが不足しています。検出解像度を下げてください。"
            case .processingFailed:
                "星検出用の画像を処理できませんでした。検出解像度を下げて再度お試しください。"
            }
        }
    }

    static func validateResolution(
        imageSize: CGSize, maxDimension: Int,
        availableMemory: UInt64? = ImageProcessingMemory.availableBytes ?? ProcessInfo.processInfo.physicalMemory / 2
    ) throws {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0,
            maxDimension > 0
        else { throw ResolutionFailure.invalidImage }
        let scale = min(1, CGFloat(maxDimension) / max(imageSize.width, imageSize.height))
        let width = max(1, (imageSize.width * scale).rounded())
        let height = max(1, (imageSize.height * scale).rounded())
        let pixels = width * height
        guard pixels <= 160_000_000 else { throw ResolutionFailure.imageTooLarge }
        // Include detection buffers, the full-size rendered input, and working-memory headroom.
        let requiredBytes = Double(pixels) * 64 + Double(imageSize.width * imageSize.height) * 4 + 256 * 1024 * 1024
        if let availableMemory, Double(availableMemory) < requiredBytes {
            throw ResolutionFailure.insufficientMemory
        }
    }

    static func detectStarsDoG(from cgImage: CGImage, maxDimension: Int) throws -> [StarPoint] {
        // Rust CLIの --max-dimension 相当で検出解像度を制御する。
        guard
            let (grayImage, downScale) = makeGrayImage(
                from: cgImage,
                maxDimension: maxDimension
            )
        else {
            throw ResolutionFailure.processingFailed
        }

        var detectorConfig = NativeDoGStarDetector.Configuration()
        // Rust版 detect_stars_dog の既定値へ合わせる。
        detectorConfig.useRustLikeDetector = true
        detectorConfig.sigmaSmall = 1.0
        detectorConfig.sigmaLarge = 2.2
        detectorConfig.absoluteThreshold = 0.03
        detectorConfig.edgeRatioMax = 8.0
        detectorConfig.prominenceFactor = 0.6
        detectorConfig.minDistance = 4.0
        detectorConfig.localStdRadius = 3
        detectorConfig.minSNR = 2.8
        // 0以下で候補数上限を無効化。
        detectorConfig.maxCandidateCount = 0
        // Rust CLI最新に合わせ、下部除外は既定で無効化する。
        detectorConfig.bottomExclusionRatio = 0

        let detector = NativeDoGStarDetector(config: detectorConfig)
        let detected = try detector.detectStars(in: grayImage)

        return detected.map { star in
            StarPoint(
                x: Float(star.x / Double(downScale)),
                y: Float(star.y / Double(downScale)),
                brightness: star.brightness
            )
        }
    }

    static func makeGrayImage(from cgImage: CGImage, maxDimension: Int) -> (GrayImage, CGFloat)? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let maxSide = CGFloat(max(width, height))
        let downScale = min(1, CGFloat(max(1, maxDimension)) / maxSide)
        let dw = max(1, Int((CGFloat(width) * downScale).rounded()))
        let dh = max(1, Int((CGFloat(height) * downScale).rounded()))

        var rgba = [UInt8](repeating: 0, count: dw * dh * 4)
        let didDraw = rgba.withUnsafeMutableBytes { bytes in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                let bitmap = CGContext(
                    data: bytes.baseAddress,
                    width: dw,
                    height: dh,
                    bitsPerComponent: 8,
                    bytesPerRow: dw * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else {
                return false
            }
            bitmap.interpolationQuality = .high
            bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: dw, height: dh))
            return true
        }
        guard didDraw else { return nil }

        let count = dw * dh
        var r = [Float](repeating: 0, count: count)
        var g = [Float](repeating: 0, count: count)
        var b = [Float](repeating: 0, count: count)
        var gray = [Float](repeating: 0, count: count)

        vDSP_vfltu8(rgba, 4, &r, 1, vDSP_Length(count))
        vDSP_vfltu8(Array(rgba.dropFirst()), 4, &g, 1, vDSP_Length(count))
        vDSP_vfltu8(Array(rgba.dropFirst(2)), 4, &b, 1, vDSP_Length(count))

        // Rust image crate の to_luma8() と同等の BT.601 係数。
        var wr: Float = 0.299
        var wg: Float = 0.587
        var wb: Float = 0.114
        var rg = [Float](repeating: 0, count: count)

        vDSP_vsmul(r, 1, &wr, &gray, 1, vDSP_Length(count))
        vDSP_vsmul(g, 1, &wg, &rg, 1, vDSP_Length(count))
        vDSP_vadd(gray, 1, rg, 1, &gray, 1, vDSP_Length(count))
        vDSP_vsmul(b, 1, &wb, &rg, 1, vDSP_Length(count))
        vDSP_vadd(gray, 1, rg, 1, &gray, 1, vDSP_Length(count))

        var inv255: Float = 1 / 255
        vDSP_vsmul(gray, 1, &inv255, &gray, 1, vDSP_Length(count))

        guard let grayImage = try? GrayImage(width: dw, height: dh, pixels32: gray, maxValue: 1) else {
            return nil
        }
        return (grayImage, downScale)
    }
}

nonisolated struct GrayImage {
    let width: Int
    let height: Int
    var pixels: [Float]
    let maxValue: Float

    init(width: Int, height: Int, pixels16: [UInt16]) throws {
        guard width > 0, height > 0, pixels16.count == width * height else {
            throw NativeStarDetectorError.invalidImageLayout
        }

        self.width = width
        self.height = height
        self.maxValue = Float(UInt16.max)
        self.pixels = pixels16.map(Float.init)
    }

    init(width: Int, height: Int, pixels32: [Float], maxValue: Float? = nil) throws {
        guard width > 0, height > 0, pixels32.count == width * height else {
            throw NativeStarDetectorError.invalidImageLayout
        }

        self.width = width
        self.height = height
        self.pixels = pixels32
        if let maxValue {
            self.maxValue = max(maxValue, 1)
        } else {
            self.maxValue = max(pixels32.max() ?? 1, 1)
        }
    }

    @inline(__always)
    func index(_ x: Int, _ y: Int) -> Int {
        y * width + x
    }
}

nonisolated struct Star {
    let x: Double
    let y: Double
    let brightness: Float
    let area: Int
    let fwhm: Float
    let circularity: Float
}

nonisolated protocol StarDetector {
    func detectStars(in image: GrayImage) throws -> [Star]
}

enum NativeStarDetectorError: Error {
    case invalidImageLayout
    case bufferAllocationFailed
}

nonisolated final class NativeDoGStarDetector: StarDetector {
    struct Configuration {
        // DoGのsmall側ぼかし半径。
        var sigmaSmall: Float = 1.2
        // DoGのlarge側ぼかし半径。
        var sigmaLarge: Float = 2.6
        // 動的閾値: mean + thresholdSigma * stddev。
        var thresholdSigma: Float = 2.4
        // 連結成分の最小面積(px)。
        var minArea: Int = 2
        // 連結成分の最大面積(px)。
        var maxArea: Int = 80
        // 円形度の最小値（4πA/P^2）。
        var minCircularity: Float = 0.35
        // 飽和判定の比率（maxValue * saturationRatio以上を飽和扱い）。
        var saturationRatio: Float = 0.995
        // ホットピクセル除外のしきい値係数（inputMean + hotPixelSigma * inputStd）。
        var hotPixelSigma: Float = 7.0
        // ブロブ内のピーク/平均DoG比の下限。
        var minPeakToMeanRatio: Float = 1.2
        // 星像サイズ(FWHM)の下限。
        var minFWHM: Float = 0.8
        // 星像サイズ(FWHM)の上限。
        var maxFWHM: Float = 3.8
        // 1ブロブ内で許容する局所最大数の上限。
        var maxLocalMaximumCount: Int = 4
        // Hessian行列の主曲率比に基づくエッジ除外（Rust版相当）。
        var edgeRatioMax: Float = 8.0
        // 近傍平均との差分の最小係数（thresholdとの比）。
        var prominenceFactor: Float = 0.6
        // 最終NMSの最小距離(px)。
        var minDistance: Float = 4.0
        // Rust準拠の軽量ピーク検出パスを使う。
        var useRustLikeDetector: Bool = false
        // Rust版detect_stars_dogの固定閾値（0..1想定）。
        var absoluteThreshold: Float = 0.03
        // 局所標準偏差を計算する半径（Rust: 3）。
        var localStdRadius: Int = 3
        // SNR下限（Rust: 2.8）。
        var minSNR: Float = 2.8
        // NMS前に保持する候補数の上限。
        var maxCandidateCount: Int = 12000
        // 画像下部を除外する割合(0...1)。
        var bottomExclusionRatio: Float = 0.08
    }

    private let config: Configuration

    init(config: Configuration = Configuration()) {
        self.config = config
    }

    func detectStars(in image: GrayImage) throws -> [Star] {
        if config.useRustLikeDetector {
            return try detectStarsRustLike(in: image)
        }

        let blurredSmall = try gaussianBlur(image, sigma: config.sigmaSmall)
        let blurredLarge = try gaussianBlur(image, sigma: config.sigmaLarge)
        let dog = subtract(blurredSmall, blurredLarge)

        let (dogMean, dogStd) = meanAndStd(dog)
        let baseThreshold = dogMean + config.thresholdSigma * dogStd

        let (inputMean, inputStd) = meanAndStd(image.pixels)
        let hotThreshold = inputMean + config.hotPixelSigma * inputStd
        let saturationValue = image.maxValue * config.saturationRatio

        // 初回閾値で0件なら段階的に閾値を緩めて再試行する。
        let thresholdRatios: [Float] = [1.0, 0.82, 0.68]
        for ratio in thresholdRatios {
            let threshold = max(dogMean + dogStd * 1.2, baseThreshold * ratio)
            let binary = thresholdAndFilter(
                dog: dog,
                image: image,
                threshold: threshold,
                hotThreshold: hotThreshold
            )
            let localMaxMask = localMaximaMask(dog: dog, threshold: threshold, width: image.width, height: image.height)
            let labels = connectedComponents(binary: binary, width: image.width, height: image.height)

            let stars = measureStars(
                labels: labels,
                localMaxMask: localMaxMask,
                dog: dog,
                image: image,
                saturationValue: saturationValue
            )
            if !stars.isEmpty {
                return stars
            }
        }

        return []
    }

    private func detectStarsRustLike(in image: GrayImage) throws -> [Star] {
        let width = image.width
        let height = image.height
        guard width >= 3, height >= 3 else { return [] }

        let blurredSmall = try gaussianBlur(image, sigma: config.sigmaSmall)
        let blurredLarge = try gaussianBlur(image, sigma: config.sigmaLarge)
        let dog = subtractRaw(blurredSmall, blurredLarge)
        let localStd = localStdMap(
            data: dog,
            width: width,
            height: height,
            radius: max(config.localStdRadius, 1)
        )
        let threshold = max(1e-6, config.absoluteThreshold * image.maxValue)

        var candidates: [Star] = []
        candidates.reserveCapacity((width * height) / 64)

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = y * width + x
                let value = dog[idx]
                if value < threshold { continue }

                let snr = value / (localStd[idx] + 1e-6)
                if snr < config.minSNR { continue }

                if !passesEdgeRejection(dog: dog, width: width, x: x, y: y, ratioMax: config.edgeRatioMax) { continue }
                if localProminence(dog: dog, width: width, x: x, y: y) < threshold * config.prominenceFactor {
                    continue
                }

                var isLocalMax = true
                for oy in -1...1 {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        let n = (y + oy) * width + (x + ox)
                        if dog[n] >= value {
                            isLocalMax = false
                            break
                        }
                    }
                    if !isLocalMax { break }
                }
                if !isLocalMax { continue }

                let yNorm = Float(y) / Float(max(height - 1, 1))
                if config.bottomExclusionRatio > 0, yNorm > (1 - config.bottomExclusionRatio) {
                    continue
                }

                candidates.append(
                    Star(
                        x: Double(x),
                        y: Double(y),
                        brightness: value,
                        area: 1,
                        fwhm: 0,
                        circularity: 1
                    )
                )
            }
        }

        let sorted = candidates.sorted { $0.brightness > $1.brightness }
        if config.maxCandidateCount > 0 {
            return nonMaximumSuppression(
                stars: sorted.prefix(max(config.maxCandidateCount, 2000)),
                minDistance: config.minDistance
            )
        }
        return nonMaximumSuppression(stars: sorted, minDistance: config.minDistance)
    }

    private func localStdMap(data: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        let iw = width + 1
        var integral = [Double](repeating: 0, count: (height + 1) * (width + 1))
        var integralSq = [Double](repeating: 0, count: (height + 1) * (width + 1))

        for y in 0..<height {
            var rowSum = 0.0
            var rowSumSq = 0.0
            for x in 0..<width {
                let v = Double(data[y * width + x])
                rowSum += v
                rowSumSq += v * v

                let above = integral[y * iw + (x + 1)]
                let aboveSq = integralSq[y * iw + (x + 1)]
                integral[(y + 1) * iw + (x + 1)] = above + rowSum
                integralSq[(y + 1) * iw + (x + 1)] = aboveSq + rowSumSq
            }
        }

        var out = [Float](repeating: 0, count: data.count)
        let r = max(radius, 1)

        for y in 0..<height {
            let y0 = max(0, y - r)
            let y1 = min(height - 1, y + r)

            for x in 0..<width {
                let x0 = max(0, x - r)
                let x1 = min(width - 1, x + r)

                let area = Double((x1 - x0 + 1) * (y1 - y0 + 1))
                let sum = boxSum(integral, stride: iw, x0: x0, y0: y0, x1: x1, y1: y1)
                let sumSq = boxSum(integralSq, stride: iw, x0: x0, y0: y0, x1: x1, y1: y1)

                let mean = sum / area
                let variance = max(0, (sumSq / area) - mean * mean)
                out[y * width + x] = Float(sqrt(variance))
            }
        }

        return out
    }

    private func boxSum(_ integral: [Double], stride: Int, x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let a = integral[y0 * stride + x0]
        let b = integral[y0 * stride + (x1 + 1)]
        let c = integral[(y1 + 1) * stride + x0]
        let d = integral[(y1 + 1) * stride + (x1 + 1)]
        return d - b - c + a
    }

    private func gaussianBlur(_ image: GrayImage, sigma: Float) throws -> [Float] {
        if sigma <= 0 { return image.pixels }

        let kernel = gaussianKernel1D(sigma: sigma)
        let width = image.width
        let height = image.height
        let count = width * height

        var horizontal = [Float](repeating: 0, count: count)
        var output = [Float](repeating: 0, count: count)

        try horizontal.withUnsafeMutableBytes { horizontalBytes in
            let horizontalBuffer = vImage_Buffer(
                data: horizontalBytes.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width * MemoryLayout<Float>.size
            )
            try image.pixels.withUnsafeBytes { sourceBytes in
                var source = horizontalBuffer
                // vImageConvolve_PlanarF reads the source through a legacy mutable data pointer.
                source.data = UnsafeMutableRawPointer(mutating: sourceBytes.baseAddress)
                var destination = horizontalBuffer
                let error = vImageConvolve_PlanarF(
                    &source, &destination, nil, 0, 0, kernel, 1, UInt32(kernel.count), 0,
                    vImage_Flags(kvImageEdgeExtend)
                )
                guard error == kvImageNoError else {
                    throw NativeStarDetectorError.bufferAllocationFailed
                }
            }
            try output.withUnsafeMutableBytes { outputBytes in
                var source = horizontalBuffer
                var destination = horizontalBuffer
                destination.data = outputBytes.baseAddress
                let error = vImageConvolve_PlanarF(
                    &source, &destination, nil, 0, 0, kernel, UInt32(kernel.count), 1, 0,
                    vImage_Flags(kvImageEdgeExtend)
                )
                guard error == kvImageNoError else {
                    throw NativeStarDetectorError.bufferAllocationFailed
                }
            }
        }

        return output
    }

    private func gaussianKernel1D(sigma: Float) -> [Float] {
        let s = max(0.5, sigma)
        let radius = max(1, Int(ceil(3 * s)))
        let count = radius * 2 + 1
        let twoSigma2 = 2 * s * s

        var kernel = [Float](repeating: 0, count: count)
        var sum: Float = 0

        for i in -radius...radius {
            let value = exp(-(Float(i * i)) / twoSigma2)
            kernel[i + radius] = value
            sum += value
        }

        if sum > 0 {
            var sInv = 1 / sum
            vDSP_vsmul(kernel, 1, &sInv, &kernel, 1, vDSP_Length(kernel.count))
        }
        return kernel
    }

    private func subtract(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: a.count)
        vDSP_vsub(b, 1, a, 1, &out, 1, vDSP_Length(a.count))
        var zero: Float = 0
        vDSP_vthres(out, 1, &zero, &out, 1, vDSP_Length(out.count))
        return out
    }

    private func subtractRaw(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: a.count)
        vDSP_vsub(b, 1, a, 1, &out, 1, vDSP_Length(a.count))
        return out
    }

    private func meanAndStd(_ values: [Float]) -> (Float, Float) {
        guard !values.isEmpty else { return (0, 0) }
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, vDSP_Length(values.count))

        var meanSquare: Float = 0
        vDSP_measqv(values, 1, &meanSquare, vDSP_Length(values.count))
        let variance = max(0, meanSquare - mean * mean)
        return (mean, sqrt(variance))
    }

    private func thresholdAndFilter(
        dog: [Float],
        image: GrayImage,
        threshold: Float,
        hotThreshold: Float
    ) -> [UInt8] {
        let width = image.width
        let height = image.height
        var binary = [UInt8](repeating: 0, count: width * height)

        if width < 3 || height < 3 {
            return binary
        }

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = image.index(x, y)
                let value = dog[idx]
                if value < threshold { continue }
                if isHotPixel(x: x, y: y, image: image, hotThreshold: hotThreshold) { continue }
                if !passesEdgeRejection(dog: dog, width: width, x: x, y: y, ratioMax: config.edgeRatioMax) { continue }
                if localProminence(dog: dog, width: width, x: x, y: y) < threshold * config.prominenceFactor {
                    continue
                }
                binary[idx] = 1
            }
        }

        return binary
    }

    private func isHotPixel(x: Int, y: Int, image: GrayImage, hotThreshold: Float) -> Bool {
        let center = image.pixels[image.index(x, y)]
        if center < hotThreshold { return false }

        var neighborSum: Float = 0
        var maxNeighbor: Float = 0

        for oy in -1...1 {
            for ox in -1...1 where !(ox == 0 && oy == 0) {
                let v = image.pixels[image.index(x + ox, y + oy)]
                neighborSum += v
                maxNeighbor = max(maxNeighbor, v)
            }
        }

        let neighborMean = neighborSum / 8
        let isIsolatedSpike = maxNeighbor < center * 0.22
        let isFarAboveNeighbors = center > neighborMean * 4.0
        let isVeryBright = center > hotThreshold * 1.3
        return isIsolatedSpike && isFarAboveNeighbors && isVeryBright
    }

    private func passesEdgeRejection(dog: [Float], width: Int, x: Int, y: Int, ratioMax: Float) -> Bool {
        let idx = { (xx: Int, yy: Int) in yy * width + xx }

        let c = dog[idx(x, y)]
        let dxx = dog[idx(x + 1, y)] - 2 * c + dog[idx(x - 1, y)]
        let dyy = dog[idx(x, y + 1)] - 2 * c + dog[idx(x, y - 1)]
        let dxy =
            (dog[idx(x + 1, y + 1)]
                - dog[idx(x + 1, y - 1)]
                - dog[idx(x - 1, y + 1)]
                + dog[idx(x - 1, y - 1)]) * 0.25

        let tr = dxx + dyy
        let det = dxx * dyy - dxy * dxy
        if det <= 1e-12 { return false }

        let score = (tr * tr) / det
        let maxScore = ((ratioMax + 1) * (ratioMax + 1)) / ratioMax
        return score <= maxScore
    }

    private func localProminence(dog: [Float], width: Int, x: Int, y: Int) -> Float {
        let idx = { (xx: Int, yy: Int) in yy * width + xx }
        let center = dog[idx(x, y)]

        var sum: Float = 0
        var count: Float = 0
        for oy in -1...1 {
            for ox in -1...1 where !(ox == 0 && oy == 0) {
                sum += dog[idx(x + ox, y + oy)]
                count += 1
            }
        }

        guard count > 0 else { return 0 }
        return center - (sum / count)
    }

    private func localMaximaMask(dog: [Float], threshold: Float, width: Int, height: Int) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: width * height)
        if width < 3 || height < 3 {
            return mask
        }

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = y * width + x
                let value = dog[idx]
                if value < threshold { continue }

                var isMax = true
                for oy in -1...1 {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        let n = (y + oy) * width + (x + ox)
                        if dog[n] >= value {
                            isMax = false
                            break
                        }
                    }
                    if !isMax { break }
                }

                if isMax {
                    mask[idx] = 1
                }
            }
        }

        return mask
    }

    private func connectedComponents(binary: [UInt8], width: Int, height: Int) -> [Int32] {
        let count = width * height
        var labels = [Int32](repeating: 0, count: count)
        var parent = [Int32](repeating: 0, count: count + 1)
        var nextLabel: Int32 = 1

        func find(_ x: Int32) -> Int32 {
            var r = x
            while parent[Int(r)] != r {
                r = parent[Int(r)]
            }
            var n = x
            while parent[Int(n)] != r {
                let p = parent[Int(n)]
                parent[Int(n)] = r
                n = p
            }
            return r
        }

        func union(_ a: Int32, _ b: Int32) {
            let ra = find(a)
            let rb = find(b)
            if ra == rb { return }
            if ra < rb {
                parent[Int(rb)] = ra
            } else {
                parent[Int(ra)] = rb
            }
        }

        if width < 2 || height < 2 {
            return labels
        }

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = y * width + x
                if binary[idx] == 0 { continue }

                let neighbors = [
                    labels[idx - 1],
                    labels[idx - width],
                    labels[idx - width - 1],
                    labels[idx - width + 1],
                ].filter { $0 > 0 }

                if neighbors.isEmpty {
                    labels[idx] = nextLabel
                    parent[Int(nextLabel)] = nextLabel
                    nextLabel += 1
                } else {
                    let minLabel = neighbors.min() ?? 0
                    labels[idx] = minLabel
                    for n in neighbors where n != minLabel {
                        union(minLabel, n)
                    }
                }
            }
        }

        for i in labels.indices where labels[i] > 0 {
            labels[i] = find(labels[i])
        }

        return labels
    }

    private struct ComponentStats {
        var area: Int = 0
        var perimeter: Int = 0
        var weightSum: Double = 0
        var sumX: Double = 0
        var sumY: Double = 0
        var sumXX: Double = 0
        var sumYY: Double = 0
        var peak: Float = 0
        var hasLocalMaximum = false
        var localMaximumCount: Int = 0
        var saturatedPixelCount = 0
    }

    private func measureStars(
        labels: [Int32],
        localMaxMask: [UInt8],
        dog: [Float],
        image: GrayImage,
        saturationValue: Float
    ) -> [Star] {
        let statsByLabel = measureComponents(
            labels: labels,
            localMaxMask: localMaxMask,
            dog: dog,
            image: image,
            saturationValue: saturationValue
        )
        let height = image.height
        var stars: [Star] = []
        stars.reserveCapacity(statsByLabel.count)

        for (_, stats) in statsByLabel {
            if stats.area < config.minArea || stats.area > config.maxArea { continue }
            if !stats.hasLocalMaximum { continue }
            if stats.localMaximumCount > config.maxLocalMaximumCount { continue }
            if stats.saturatedPixelCount > 0 { continue }
            if stats.perimeter <= 0 || stats.weightSum <= 0 { continue }

            let areaF = Double(stats.area)
            let perimeterF = Double(stats.perimeter)
            let circularity = Float((4 * Double.pi * areaF) / (perimeterF * perimeterF))
            if circularity < config.minCircularity { continue }

            let cx = stats.sumX / stats.weightSum
            let cy = stats.sumY / stats.weightSum

            let varX = max(0, stats.sumXX / stats.weightSum - cx * cx)
            let varY = max(0, stats.sumYY / stats.weightSum - cy * cy)
            let sigma = Float(sqrt(max((varX + varY) * 0.5, 0)))
            let fwhm = max(0.1, 2.3548 * sigma)
            if fwhm < config.minFWHM || fwhm > config.maxFWHM { continue }

            let meanDog = Float(stats.weightSum / Double(max(stats.area, 1)))
            if meanDog <= 0 { continue }
            let peakToMean = stats.peak / meanDog
            if peakToMean < config.minPeakToMeanRatio { continue }

            if config.bottomExclusionRatio > 0 {
                let yNorm = Float(cy / Double(max(height - 1, 1)))
                if yNorm > (1 - config.bottomExclusionRatio) {
                    continue
                }
            }

            stars.append(
                Star(
                    x: cx,
                    y: cy,
                    brightness: stats.peak,
                    area: stats.area,
                    fwhm: fwhm,
                    circularity: circularity
                )
            )
        }

        let sorted = stars.sorted { $0.brightness > $1.brightness }
        return nonMaximumSuppression(stars: sorted, minDistance: config.minDistance)
    }

    private func measureComponents(
        labels: [Int32],
        localMaxMask: [UInt8],
        dog: [Float],
        image: GrayImage,
        saturationValue: Float
    ) -> [Int32: ComponentStats] {
        let width = image.width
        let height = image.height
        var statsByLabel: [Int32: ComponentStats] = [:]
        statsByLabel.reserveCapacity(4096)

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = y * width + x
                let label = labels[idx]
                if label == 0 { continue }

                var stats = statsByLabel[label] ?? ComponentStats()
                stats.area += 1

                let weight = max(Double(dog[idx]), 1e-6)
                let dx = Double(x)
                let dy = Double(y)

                stats.weightSum += weight
                stats.sumX += dx * weight
                stats.sumY += dy * weight
                stats.sumXX += dx * dx * weight
                stats.sumYY += dy * dy * weight
                stats.peak = max(stats.peak, dog[idx])
                if localMaxMask[idx] == 1 {
                    stats.hasLocalMaximum = true
                    stats.localMaximumCount += 1
                }
                if image.pixels[idx] >= saturationValue {
                    stats.saturatedPixelCount += 1
                }

                var boundaryCount = 0
                if labels[idx - 1] != label { boundaryCount += 1 }
                if labels[idx + 1] != label { boundaryCount += 1 }
                if labels[idx - width] != label { boundaryCount += 1 }
                if labels[idx + width] != label { boundaryCount += 1 }
                stats.perimeter += boundaryCount

                statsByLabel[label] = stats
            }
        }

        return statsByLabel
    }

    private func nonMaximumSuppression<S: Sequence>(stars: S, minDistance: Float) -> [Star] where S.Element == Star {
        let minD2 = Double(max(minDistance, 0.5) * max(minDistance, 0.5))
        var selected: [Star] = []
        selected.reserveCapacity(2048)

        candidateLoop: for candidate in stars {
            for existing in selected {
                let dx = candidate.x - existing.x
                let dy = candidate.y - existing.y
                if (dx * dx + dy * dy) <= minD2 {
                    continue candidateLoop
                }
            }
            selected.append(candidate)
        }

        return selected
    }
}
