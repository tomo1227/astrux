import Accelerate
import Foundation

public struct StarDetectProcessor {
    public enum DetectionAlgorithm {
        case dog(sigmaSmall: Float, sigmaLarge: Float, threshold: Float, minDistance: UInt32)
    }

    public struct DetectionInput: Sendable {
        public let image: GrayImageF32
        public let sourceWidth: Int
        public let sourceHeight: Int
        public let downScale: Float
        public let clampedMaxDimension: Int

        public init(
            image: GrayImageF32,
            sourceWidth: Int,
            sourceHeight: Int,
            downScale: Float,
            clampedMaxDimension: Int
        ) {
            self.image = image
            self.sourceWidth = sourceWidth
            self.sourceHeight = sourceHeight
            self.downScale = downScale
            self.clampedMaxDimension = clampedMaxDimension
        }
    }

    private struct StarDetection {
        let x: Float
        let y: Float
        let response: Float
    }

    private struct StarDetectionJson: Codable {
        let x: Float
        let y: Float
        let response: Float
    }

    private struct StarDetectionsFile: Codable {
        let width: Int
        let height: Int
        let maxDimension: Int
        let savedAt: TimeInterval
        let stars: [StarDetectionJson]
    }

    private struct DogParams {
        // 小さい方のガウシアンの標準偏差
        var sigmaSmall: Float = 1.0
        // 大きい方のガウシアンの標準偏差
        var sigmaLarge: Float = 2.2
        // 星として採用するDoG応答の閾値
        var threshold: Float = 0.03
        // 検出点同士の最小距離（近い点は1つにまとめる）
        var minDistance: UInt32 = 4
    }

    public nonisolated static func latestDetectionsJSONURL() -> URL {
        let baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("StarStacker", isDirectory: true)
            .appendingPathComponent("detection", isDirectory: true)
            .appendingPathComponent("latest_stars.json", isDirectory: false)
    }

    public nonisolated static func detectStars(
        from input: DetectionInput,
        algorithm: DetectionAlgorithm = .dog(sigmaSmall: 1.0, sigmaLarge: 2.2, threshold: 0.03, minDistance: 4)
    ) -> [StarPoint] {
        let mapped = detectStars(
            in: input.image,
            sourceWidth: input.sourceWidth,
            sourceHeight: input.sourceHeight,
            downScale: input.downScale,
            algorithm: algorithm
        )

        saveDetectionsJSON(
            stars: mapped,
            width: input.sourceWidth,
            height: input.sourceHeight,
            maxDimension: input.clampedMaxDimension
        )

        return mapped
    }

    public nonisolated static func detectStars(
        in image: GrayImageF32,
        algorithm: DetectionAlgorithm = .dog(sigmaSmall: 1.0, sigmaLarge: 2.2, threshold: 0.03, minDistance: 4)
    ) -> [StarPoint] {
        detectStars(
            in: image,
            sourceWidth: Int(image.width),
            sourceHeight: Int(image.height),
            downScale: 1.0,
            algorithm: algorithm
        )
    }

    private static func detectStars(
        in image: GrayImageF32,
        sourceWidth: Int,
        sourceHeight: Int,
        downScale: Float,
        algorithm: DetectionAlgorithm
    ) -> [StarPoint] {
        let detections: [StarDetection]
        switch algorithm {
        case .dog(let sigmaSmall, let sigmaLarge, let threshold, let minDistance):
            let params = DogParams(
                sigmaSmall: sigmaSmall,
                sigmaLarge: sigmaLarge,
                threshold: threshold,
                minDistance: minDistance
            )
            detections = detectStarsDoG(in: image, params: params) ?? []
        }

        let maxX = Float(max(0, sourceWidth - 1))
        let maxY = Float(max(0, sourceHeight - 1))

        return detections.map { star in
            let mappedX = min(max((star.x / downScale).rounded(), 0), maxX)
            let mappedY = min(max((star.y / downScale).rounded(), 0), maxY)
            return StarPoint(
                x: UInt32(mappedX),
                y: UInt32(mappedY),
                intensity: star.response
            )
        }
    }

    @available(*, deprecated, renamed: "detectStars(from:algorithm:)")
    public nonisolated static func detectStarsDoG(from input: DetectionInput) -> [StarPoint] {
        detectStars(from: input, algorithm: .dog(sigmaSmall: 1.0, sigmaLarge: 2.2, threshold: 0.03, minDistance: 4))
    }

    private static func saveDetectionsJSON(stars: [StarPoint], width: Int, height: Int, maxDimension: Int) {
        let payload = StarDetectionsFile(
            width: width,
            height: height,
            maxDimension: maxDimension,
            savedAt: Date().timeIntervalSince1970,
            stars: stars.map {
                StarDetectionJson(x: Float($0.x), y: Float($0.y), response: $0.intensity)
            }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let data = try? encoder.encode(payload) else {
            return
        }

        let outputURL = latestDetectionsJSONURL()
        let outputDirectory = outputURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            try data.write(to: outputURL, options: .atomic)
        } catch {
            // 検出失敗扱いにしないため、保存エラーは握りつぶす。
        }
    }

    private static func detectStarsDoG(in image: GrayImageF32, params: DogParams) -> [StarDetection]? {
        let width = image.width
        let height = image.height
        if width < 3 || height < 3 { return [] }

        let EDGE_RATIO_MAX: Float = 8.0
        let PROMINENCE_FACTOR: Float = 0.6
        let LOCAL_STD_RADIUS: Int = 3
        let MIN_SNR: Float = 2.8
        let ISOLATION_RADIUS: UInt32 = 28
        let MIN_NEIGHBOR_STARS = 3
        let MIN_FILTERED_KEEP = 3

                guard let blurredSmall = gaussianBlur(image, sigma: params.sigmaSmall),
                            let blurredLarge = gaussianBlur(image, sigma: params.sigmaLarge) else {
                        return nil
                }
        let dog = zip(blurredSmall, blurredLarge).map { $0 - $1 }
                let localStd = localStdMap(dog, width: width, height: height, radius: LOCAL_STD_RADIUS)

        var candidates: [StarDetection] = []
        candidates.reserveCapacity(Int(width * height) / 64)

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = Int(y * width + x)
                let value = dog[idx]
                if value < params.threshold { continue }

                let snr = value / (localStd[idx] + 1e-6)
                if snr < MIN_SNR { continue }

                if !passesEdgeRejection(dog, width: width, x: x, y: y, EDGE_RATIO_MAX: EDGE_RATIO_MAX) { continue }
                if localProminence(dog, width: width, x: x, y: y) < params.threshold * PROMINENCE_FACTOR { continue }

                var isLocalMax = true
                for ny in (y - 1)...(y + 1) {
                    for nx in (x - 1)...(x + 1) where !(nx == x && ny == y) {
                        let nIdx = Int(ny * width + nx)
                        if dog[nIdx] >= value {
                            isLocalMax = false
                            break
                        }
                    }
                    if !isLocalMax { break }
                }

                if isLocalMax {
                    candidates.append(StarDetection(x: Float(x), y: Float(y), response: value))
                }
            }
        }

        let selected = nonMaximumSuppression(candidates, minDistance: params.minDistance)
        let filtered = filterIsolatedDetections(
            selected,
            ISOLATION_RADIUS: ISOLATION_RADIUS,
            MIN_NEIGHBOR_STARS: MIN_NEIGHBOR_STARS
        )

        if filtered.count >= MIN_FILTERED_KEEP {
            return filtered
        }
        return selected
    }

    private static func gaussianKernel1D(_ sigma: Float) -> [Float] {
        let radius = max(1, Int((sigma * 3.0).rounded(.up)))
        let kernelSize = radius * 2 + 1

        var kernel: [Float] = []
        kernel.reserveCapacity(kernelSize)
        var norm: Float = 0

        for i in (-radius)...radius {
            let x = Float(i)
            // ガウス関数
            let v = exp(-x * x / (2 * sigma * sigma))
            kernel.append(v)
            norm += v
        }

        if norm > 0 {
            for i in 0..<kernel.count {
                kernel[i] /= norm
            }
        }

        return kernel
    }

    private static func gaussianBlur(_ image: GrayImageF32, sigma: Float) -> [Float]? {
        if sigma <= 0 {
            return image.pixels
        }

        let kernel = gaussianKernel1D(sigma)
        let width = Int(image.width)
        let height = Int(image.height)
        let count = width * height

        var input = image.pixels
        var temp = [Float](repeating: 0, count: count)
        var output = [Float](repeating: 0, count: count)

        guard let inPtr = input.withUnsafeMutableBufferPointer({ $0.baseAddress }),
              let tempPtr = temp.withUnsafeMutableBufferPointer({ $0.baseAddress }),
              let outPtr = output.withUnsafeMutableBufferPointer({ $0.baseAddress }) else {
            return nil
        }

        var src = vImage_Buffer(
            data: inPtr,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.size
        )
        var dstH = vImage_Buffer(
            data: tempPtr,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.size
        )
        var dstV = vImage_Buffer(
            data: outPtr,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.size
        )

        var kernelBuffer = kernel
        let horizontalErr = vImageConvolve_PlanarF(
            &src,
            &dstH,
            nil,
            0,
            0,
            &kernelBuffer,
            1,
            UInt32(kernel.count),
            0,
            vImage_Flags(kvImageEdgeExtend)
        )
        guard horizontalErr == kvImageNoError else {
            return nil
        }

        let verticalErr = vImageConvolve_PlanarF(
            &dstH,
            &dstV,
            nil,
            0,
            0,
            &kernelBuffer,
            UInt32(kernel.count),
            1,
            0,
            vImage_Flags(kvImageEdgeExtend)
        )
        guard verticalErr == kvImageNoError else {
            return nil
        }

        return output
    }

    private static func localStdMap(_ dog: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        let w = width
        let h = height
        guard w > 0, h > 0, dog.count == w * h else { return [] }

        let iw = w + 1
        var integral = [Double](repeating: 0, count: (h + 1) * (w + 1))
        var integralSq = [Double](repeating: 0, count: (h + 1) * (w + 1))

        for y in 0..<h {
            var rowSum = 0.0
            var rowSumSq = 0.0
            for x in 0..<w {
                let v = Double(dog[y * w + x])
                rowSum += v
                rowSumSq += v * v

                let above = integral[y * iw + (x + 1)]
                let aboveSq = integralSq[y * iw + (x + 1)]
                integral[(y + 1) * iw + (x + 1)] = above + rowSum
                integralSq[(y + 1) * iw + (x + 1)] = aboveSq + rowSumSq
            }
        }

        func boxSum(_ ii: [Double], _ stride: Int, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
            let a = ii[y0 * stride + x0]
            let b = ii[y0 * stride + (x1 + 1)]
            let c = ii[(y1 + 1) * stride + x0]
            let d = ii[(y1 + 1) * stride + (x1 + 1)]
            return d - b - c + a
        }

        var out = [Float](repeating: 0, count: dog.count)
        let r = Int(radius)

        for y in 0..<h {
            let y0 = max(0, y - r)
            let y1 = min(h - 1, y + r)

            for x in 0..<w {
                let x0 = max(0, x - r)
                let x1 = min(w - 1, x + r)

                let area = Double((x1 - x0 + 1) * (y1 - y0 + 1))
                let sum = boxSum(integral, iw, x0, y0, x1, y1)
                let sumSq = boxSum(integralSq, iw, x0, y0, x1, y1)

                let mean = sum / area
                let variance = (sumSq / area) - mean * mean
                out[y * w + x] = Float(sqrt(max(0, variance)))
            }
        }

        return out
    }

    private static func passesEdgeRejection(_ dog: [Float], width: Int, x: Int, y: Int, EDGE_RATIO_MAX: Float) -> Bool {
        let idx: (Int, Int) -> Int = { xx, yy in
            yy * width + xx
        }

        let c = dog[idx(x, y)]
        let dxx = dog[idx(x + 1, y)] - 2 * c + dog[idx(x - 1, y)]
        let dyy = dog[idx(x, y + 1)] - 2 * c + dog[idx(x, y - 1)]
        let dxy = (dog[idx(x + 1, y + 1)]
            - dog[idx(x + 1, y - 1)]
            - dog[idx(x - 1, y + 1)]
            + dog[idx(x - 1, y - 1)]) * 0.25

        let tr = dxx + dyy
        let det = dxx * dyy - dxy * dxy
        if det <= 1e-12 {
            return false
        }

        let score = (tr * tr) / det
        let maxScore = ((EDGE_RATIO_MAX + 1) * (EDGE_RATIO_MAX + 1)) / EDGE_RATIO_MAX
        return score <= maxScore
    }

    private static func localProminence(_ dog: [Float], width: Int, x: Int, y: Int) -> Float {
        let idx: (Int, Int) -> Int = { xx, yy in
            yy * width + xx
        }
        let center = dog[idx(x, y)]

        var sum: Float = 0
        var count: Float = 0
        for ny in (y - 1)...(y + 1) {
            for nx in (x - 1)...(x + 1) where !(nx == x && ny == y) {
                sum += dog[idx(nx, ny)]
                count += 1
            }
        }

        if count <= 0 {
            return 0
        }
        return center - (sum / count)
    }

    private static func nonMaximumSuppression(_ candidates: [StarDetection], minDistance: UInt32) -> [StarDetection] {
        // let sorted = candidates.sorted { $0.response > $1.response }
        // let minD2 = Int64(minDistance) * Int64(minDistance)
        // let cellSize = max(1, Int(minDistance))

        // var selected: [StarDetection] = []
        // selected.reserveCapacity(sorted.count)
        // var buckets: [Int64: [Int]] = [:]

        // candidateLoop: for c in sorted {
        //     let cx = Int64(c.x.rounded())
        //     let cy = Int64(c.y.rounded())
        //     let cellX = Int(cx) / cellSize
        //     let cellY = Int(cy) / cellSize

        //     for ny in (cellY - 1)...(cellY + 1) {
        //         for nx in (cellX - 1)...(cellX + 1) {
        //             let key = spatialKey(x: nx, y: ny)
        //             guard let ids = buckets[key] else { continue }
        //             for idx in ids {
        //                 let s = selected[idx]
        //                 let sx = Int64(s.x.rounded())
        //                 let sy = Int64(s.y.rounded())
        //                 let dx = cx - sx
        //                 let dy = cy - sy
        //                 if dx * dx + dy * dy <= minD2 {
        //                     continue candidateLoop
        //                 }
        //             }
        //         }
        //     }

        //     selected.append(c)
        //     let insertKey = spatialKey(x: cellX, y: cellY)
        //     buckets[insertKey, default: []].append(selected.count - 1)
        // }

        // return selected
        let sortedCandidates = candidates.sorted { a, b in
            b.response < a.response
        }

        let minD2 = Int64(minDistance) * Int64(minDistance)
        var selected: [StarDetection] = []

        candidateLoop: for c in sortedCandidates {
            for s in selected {
                let cx = Int64(c.x.rounded())
                let cy = Int64(c.y.rounded())
                let sx = Int64(s.x.rounded())
                let sy = Int64(s.y.rounded())
                let dx = cx - sx
                let dy = cy - sy
                if dx * dx + dy * dy <= minD2 {
                    continue candidateLoop
                }
            }
            selected.append(c)
        }

        return selected
    }

    private static func filterIsolatedDetections(
        _ detections: [StarDetection],
        ISOLATION_RADIUS: UInt32,
        MIN_NEIGHBOR_STARS: Int
    ) -> [StarDetection] {
        if detections.isEmpty || MIN_NEIGHBOR_STARS == 0 {
            return detections
        }

        let radius = Int(max(1, ISOLATION_RADIUS))
        let r2 = Int64(radius * radius)
        let searchRange = max(1, (radius + radius - 1) / radius)

        var buckets: [Int64: [Int]] = [:]
        buckets.reserveCapacity(detections.count)

        for (idx, star) in detections.enumerated() {
            let x = Int(star.x.rounded())
            let y = Int(star.y.rounded())
            let key = spatialKey(x: x / radius, y: y / radius)
            buckets[key, default: []].append(idx)
        }

        var keep = [Bool](repeating: false, count: detections.count)

        for i in detections.indices {
            let ix = Int(detections[i].x.rounded())
            let iy = Int(detections[i].y.rounded())
            let cellX = ix / radius
            let cellY = iy / radius

            var neighbors = 0
            outer: for ny in (cellY - searchRange)...(cellY + searchRange) {
                for nx in (cellX - searchRange)...(cellX + searchRange) {
                    let key = spatialKey(x: nx, y: ny)
                    guard let ids = buckets[key] else { continue }
                    for j in ids where j != i {
                        let jx = Int(detections[j].x.rounded())
                        let jy = Int(detections[j].y.rounded())
                        let dx = Int64(ix - jx)
                        let dy = Int64(iy - jy)
                        if dx * dx + dy * dy <= r2 {
                            neighbors += 1
                            if neighbors >= MIN_NEIGHBOR_STARS {
                                keep[i] = true
                                break outer
                            }
                        }
                    }
                }
            }
        }

        return detections.enumerated().compactMap { index, detection in
            keep[index] ? detection : nil
        }
    }

    @inline(__always)
    private static func spatialKey(x: Int, y: Int) -> Int64 {
        (Int64(x) << 32) ^ Int64(UInt32(bitPattern: Int32(y)))
    }
}
