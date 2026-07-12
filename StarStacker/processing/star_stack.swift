//
//  star_stack.swift
//  StarStacker
//

import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Accelerate
import Foundation

struct StarStackProcessor {
    private struct StarDetectionJson: Codable {
        let x: Float
        let y: Float
        let response: Float
    }

    private struct StarDetectionsFile: Codable {
        let width: Int
        let height: Int
        let stars: [StarDetectionJson]
    }

    private struct FrameMetric {
        let index: Int
        let score: Float
        let starScore: Float
    }

    private struct SimilarityTransform {
        var a: Float
        var b: Float
        var tx: Float
        var ty: Float

        static var identity: SimilarityTransform {
            SimilarityTransform(a: 1, b: 0, tx: 0, ty: 0)
        }
    }

    private nonisolated static let rustTrimRatio: Float = 0.10
    private nonisolated static let rustMiddleRatio: Float = 0.50
    private nonisolated static let rustSigmaClipIterations = 2
    private nonisolated static let rustSigmaScoreK: Float = 2.5
    private nonisolated static let rustWeightBeta: Float = 2.0

    nonisolated private static let sharedCIContext = CIContext()

    /// 1枚画像からDoGで星候補を検出する（プレビュー/保存前提の軽量入口）。
    nonisolated static func detectStarsDoG(from image: UIImage, maxDimension: Int) -> [StarPoint] {
        guard let ciImage = normalizedCIImage(from: image) else { return [] }

        let context = sharedCIContext
        let extent = ciImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return [] }

        guard let cgImage = context.createCGImage(ciImage, from: extent) else { return [] }

        return StarDetectProcessor.detectStarsDoG(from: cgImage, maxDimension: maxDimension)
    }

    /// 画像群を位置合わせ・スタック・空地合成し、最終出力UIImageを生成する。
    nonisolated static func buildStackedImage(
        from uiImages: [UIImage],
        referenceIndex: Int,
        skyMode: StackMode,
        groundMode: StackMode,
        blendPolicy: BlendPolicy,
        percentile: Double,
        sigmaClipSigma: Double,
        weightedStarBoost: Double,
        featherRadius: Double,
        exposureCompensation: Double,
        preserveForeground: Bool,
        selectedDetectedStars: [DetectedStarState],
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> UIImage? {
        guard let first = uiImages.first,
              let firstCI = normalizedCIImage(from: first) else {
            return nil
        }

        let context = CIContext()
        let targetExtent = firstCI.extent.integral

        var preparedImages: [CIImage] = []
        preparedImages.reserveCapacity(uiImages.count)
        for image in uiImages {
            guard let ci = normalizedCIImage(from: image) else { return nil }
            let extent = ci.extent.integral
            guard abs(extent.width - targetExtent.width) < 0.5,
                  abs(extent.height - targetExtent.height) < 0.5 else {
                // Rust版と同様に、寸法不一致はスタック対象外ではなく失敗扱いにする。
                return nil
            }

            let alignedToTarget = ci
                .transformed(by: CGAffineTransform(
                    translationX: targetExtent.minX - extent.minX,
                    y: targetExtent.minY - extent.minY
                ))
                .cropped(to: targetExtent)
            preparedImages.append(alignedToTarget)
        }

        guard preparedImages.count >= 2 else { return nil }

        let persistedStars = loadDetectedStarsFromJSON()
        let starsForMask = selectedDetectedStars.isEmpty ? persistedStars : selectedDetectedStars
        let clampedReferenceIndex = min(max(referenceIndex, 0), preparedImages.count - 1)

        let alignedImages = alignWithReferenceStars(
            images: preparedImages,
            referenceIndex: clampedReferenceIndex,
            referenceStars: starsForMask,
            extent: targetExtent,
            context: context
        )
        guard !alignedImages.isEmpty else { return nil }

        let starMask = makeStarRegionMask(
            reference: alignedImages[0],
            selectedDetectedStars: starsForMask,
            extent: targetExtent,
            context: context
        )

        let groundMask = loadGroundMaskPNG(extent: targetExtent)
        let skyMask = groundMask.map { invertMask($0, extent: targetExtent) }

        let normalizedAligned = normalizeExposure(
            alignedImages,
            mask: skyMask,
            extent: targetExtent,
            context: context
        )

        let stackedSky = stackAlignedFrames(
            normalizedAligned,
            mode: skyMode,
            percentile: percentile,
            sigmaClipSigma: sigmaClipSigma,
            weightedStarBoost: weightedStarBoost,
            extent: targetExtent,
            context: context,
            skyMask: skyMask,
            starMask: starMask
        ) ?? alignedImages[0]

        let denoiseAnchorSky = makeDenoiseAnchorImage(
            images: normalizedAligned,
            mask: skyMask,
            extent: targetExtent,
            context: context
        )
        let stabilizedSky = blendWithDenoiseAnchor(
            image: stackedSky,
            anchor: denoiseAnchorSky,
            mode: skyMode,
            frameCount: normalizedAligned.count,
            extent: targetExtent
        )

        let groundImage = stackAlignedFrames(
            normalizedAligned,
            mode: groundMode,
            percentile: percentile,
            sigmaClipSigma: sigmaClipSigma,
            weightedStarBoost: weightedStarBoost,
            extent: targetExtent,
            context: context,
            skyMask: groundMask,
            starMask: nil
        ) ?? alignedImages[0]

        let stacked: CIImage
        if preserveForeground,
           let groundMask,
           let skyMask {
            stacked = blendSkyAndGround(
                sky: stabilizedSky,
                ground: groundImage,
                skyMask: skyMask,
                groundMask: groundMask,
                starMask: starMask,
                policy: blendPolicy,
                featherRadius: featherRadius,
                exposureCompensation: exposureCompensation,
                extent: targetExtent
            )
        } else {
            stacked = stabilizedSky
        }

        let luminanceAnchored = matchLuminanceToReference(
            image: stacked,
            reference: normalizedAligned[0],
            extent: targetExtent,
            context: context
        )
        let highlightProtected = limitPeakHighlightIfNeeded(
            image: luminanceAnchored,
            extent: targetExtent,
            context: context
        )
        let output = reduceSkyNoise(
            image: highlightProtected,
            skyMask: skyMask,
            starMask: starMask,
            frameCount: normalizedAligned.count,
            extent: targetExtent
        )

        guard let cgImage = context.createCGImage(output, from: targetExtent) else {
            return nil
        }

        return UIImage(cgImage: cgImage, scale: first.scale, orientation: .up)
    }

    /// アライン済みフレームを指定モードで合成する。
    private static func stackAlignedFrames(
        _ images: [CIImage],
        mode: StackMode,
        percentile: Double,
        sigmaClipSigma: Double,
        weightedStarBoost: Double,
        extent: CGRect,
        context: CIContext,
        skyMask: CIImage?,
        starMask: CIImage?
    ) -> CIImage? {
        guard !images.isEmpty else { return nil }
        let metrics = frameMetrics(
            images: images,
            scoreMask: skyMask,
            starMask: starMask,
            extent: extent,
            context: context
        )

        switch mode {
        case .average:
            return meanComposite(images, extent: extent)
        case .sigmaClip:
            return sigmaClipComposite(
                images: images,
                sigmaK: Float(max(sigmaClipSigma, 0.1)),
                iterations: rustSigmaClipIterations,
                extent: extent,
                context: context
            )
        case .mean:
            let selected = trimmedIndices(metrics: metrics, trimRatio: rustTrimRatio)
            let candidates = selected.isEmpty ? images : selected.map { images[$0] }
            return meanComposite(candidates, extent: extent)
        case .max:
            return maximumComposite(images, extent: extent)
        case .percentile:
            let selected = trimmedIndices(metrics: metrics, trimRatio: rustTrimRatio)
            let candidates = selected.isEmpty ? images : selected.map { images[$0] }
            guard let meanImage = meanComposite(candidates, extent: extent),
                  let maxImage = maximumComposite(images, extent: extent) else {
                return nil
            }
            let p = min(max(percentile, 0.5), 0.98)
            let t = (p - 0.5) / 0.48
            return mixImages(base: meanImage, accent: maxImage, factor: min(t, 0.35), extent: extent)
        case .median:
            let selected = middleBandIndices(metrics: metrics, middleRatio: rustMiddleRatio)
            let candidates = selected.isEmpty ? images : selected.map { images[$0] }
            return meanComposite(candidates, extent: extent)
        case .sigmaClipMean:
            let keep = sigmaScoreIndices(metrics: metrics, k: rustSigmaScoreK)
            let candidates = keep.isEmpty ? images : keep.map { images[$0] }
            return meanComposite(candidates, extent: extent)
        case .weightedMean:
            let gamma = Float(max(weightedStarBoost - 1.0, 0.0))
            let weights = normalizedRustWeights(metrics: metrics, beta: rustWeightBeta, gamma: gamma)
            return weightedMeanComposite(images: images, weights: weights, extent: extent)
        }
    }

    /// 各フレームの露出スコアと星領域スコアを算出する。
    private static func frameMetrics(
        images: [CIImage],
        scoreMask: CIImage?,
        starMask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> [FrameMetric] {
        let scores = maskedLuminanceScores(images: images, mask: scoreMask, extent: extent, context: context)
        let starScores = maskedLuminanceScores(images: images, mask: starMask, extent: extent, context: context)
        let starMap = Dictionary(uniqueKeysWithValues: starScores.map { ($0.index, $0.score) })

        return scores.map { s in
            FrameMetric(index: s.index, score: s.score, starScore: starMap[s.index] ?? 0)
        }
    }

    private static func trimmedIndices(metrics: [FrameMetric], trimRatio: Float) -> [Int] {
        guard !metrics.isEmpty else { return [] }
        let sorted = metrics.sorted(by: { $0.score < $1.score })
        let n = sorted.count
        let trim = Int(floor(Float(n) * min(max(trimRatio, 0), 0.45)))
        let start = min(trim, max(0, n - 1))
        let endExclusive = max(start + 1, n - trim)
        return Array(sorted[start..<endExclusive].map(\.index))
    }

    private static func middleBandIndices(metrics: [FrameMetric], middleRatio: Float) -> [Int] {
        guard !metrics.isEmpty else { return [] }
        let sorted = metrics.sorted(by: { $0.score < $1.score })
        let n = sorted.count
        let ratio = min(max(middleRatio, 0.1), 1.0)
        let band = min(max(1, Int((Float(n) * ratio).rounded())), n)
        let start = max(0, (n - band) / 2)
        return Array(sorted[start..<(start + band)].map(\.index))
    }

    private static func sigmaScoreIndices(metrics: [FrameMetric], k: Float) -> [Int] {
        guard !metrics.isEmpty else { return [] }
        let values = metrics.map(\.score)
        let mean = values.reduce(0, +) / Float(values.count)
        let variance = values.reduce(Float(0)) { partial, value in
            let d = value - mean
            return partial + d * d
        } / Float(values.count)
        let std = sqrt(max(variance, 0))
        if std <= 1e-6 {
            return metrics.map(\.index)
        }

        return metrics
            .filter { abs($0.score - mean) <= max(k, 0.1) * std }
            .map(\.index)
    }

    private static func normalizedRustWeights(metrics: [FrameMetric], beta: Float, gamma: Float) -> [Float] {
        guard !metrics.isEmpty else { return [] }
        let sortedScores = metrics.map(\.score).sorted()
        let medianScore = max(sortedScores[sortedScores.count / 2], 1e-6)
        let maxStarScore = max(metrics.map(\.starScore).max() ?? 0, 1e-6)

        let raw = metrics.map { metric -> Float in
            let termS = 1 / (1 + beta * abs(metric.score - medianScore) / medianScore)
            let termB = 1 + gamma * min(metric.starScore / maxStarScore, 1)
            return min(max(termS * termB, 0), 4)
        }

        let sum = max(raw.reduce(0, +), 0.0001)
        return raw.map { max($0 / sum, 0.0001) }
    }

    /// ピクセル単位のSigmaClipで外れ値を除去しながら平均合成する。
    private static func sigmaClipComposite(
        images: [CIImage],
        sigmaK: Float,
        iterations: Int,
        extent: CGRect,
        context: CIContext
    ) -> CIImage? {
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 1, height > 1 else { return nil }

        var output = [UInt8](repeating: 0, count: width * height * 4)

        // Full-frame buffers are memory-heavy on mobile (e.g. 10x12MP).
        // Process line-by-line (with a tiny Y halo) to avoid any periodic tile/band seams.
        let rowHaloY = 1
        let frameCount = images.count
        var workR = [Float](repeating: 0, count: frameCount)
        var workG = [Float](repeating: 0, count: frameCount)
        var workB = [Float](repeating: 0, count: frameCount)

        for y in 0..<height {
            autoreleasepool {
                let paddedY = max(0, y - rowHaloY)
                let paddedTop = min(height, y + rowHaloY + 1)
                let paddedHeight = paddedTop - paddedY
                let rowInPadded = y - paddedY
                let rowBase = rowInPadded * width * 4

                var renderedRows: [[UInt8]] = []
                renderedRows.reserveCapacity(frameCount)

                let rowBounds = CGRect(
                    x: extent.minX,
                    y: extent.minY + CGFloat(paddedY),
                    width: CGFloat(width),
                    height: CGFloat(paddedHeight)
                )

                for image in images {
                    var rowStrip = [UInt8](repeating: 0, count: width * paddedHeight * 4)
                    context.render(
                        image,
                        toBitmap: &rowStrip,
                        rowBytes: width * 4,
                        bounds: rowBounds,
                        format: .RGBA8,
                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
                    )
                    renderedRows.append(rowStrip)
                }

                for x in 0..<width {
                    let sampleBase = rowBase + x * 4

                    for (frameIndex, frame) in renderedRows.enumerated() {
                        workR[frameIndex] = Float(frame[sampleBase])
                        workG[frameIndex] = Float(frame[sampleBase + 1])
                        workB[frameIndex] = Float(frame[sampleBase + 2])
                    }

                    let r = sigmaClipMeanInPlace(&workR, validCount: frameCount, sigmaK: sigmaK, iterations: iterations) ?? 0
                    let g = sigmaClipMeanInPlace(&workG, validCount: frameCount, sigmaK: sigmaK, iterations: iterations) ?? 0
                    let b = sigmaClipMeanInPlace(&workB, validCount: frameCount, sigmaK: sigmaK, iterations: iterations) ?? 0
                    let outputY = (height - 1) - y
                    let outBase = (outputY * width + x) * 4

                    output[outBase] = UInt8(min(max(Int(r.rounded()), 0), 255))
                    output[outBase + 1] = UInt8(min(max(Int(g.rounded()), 0), 255))
                    output[outBase + 2] = UInt8(min(max(Int(b.rounded()), 0), 255))
                    output[outBase + 3] = 255
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(output) as CFData),
              let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return CIImage(cgImage: cg).cropped(to: extent)
    }

    /// 同一バッファ上で外れ値を詰め直し、再割り当てなしでSigmaClip平均を返す。
    private static func sigmaClipMeanInPlace(
        _ values: inout [Float],
        validCount: Int,
        sigmaK: Float,
        iterations: Int
    ) -> Float? {
        guard validCount > 0, values.count >= validCount else { return nil }
        var count = validCount

        for _ in 0..<max(iterations, 0) {
            if count < 2 { break }

            var sum: Float = 0
            for i in 0..<count { sum += values[i] }
            let mean = sum / Float(count)

            var varianceSum: Float = 0
            for i in 0..<count {
                let d = values[i] - mean
                varianceSum += d * d
            }
            let std = sqrt(max(varianceSum / Float(count), 0))
            if std <= 1e-6 { break }

            let limit = max(sigmaK, 0.1) * std
            var writeIndex = 0
            for readIndex in 0..<count {
                let v = values[readIndex]
                if abs(v - mean) <= limit {
                    values[writeIndex] = v
                    writeIndex += 1
                }
            }

            if writeIndex == 0 || writeIndex == count {
                break
            }
            count = writeIndex
        }

        guard count > 0 else { return nil }
        var total: Float = 0
        for i in 0..<count { total += values[i] }
        return total / Float(count)
    }

    /// 保存済み基準星を使って各フレームの類似変換を推定し、参照フレームへ整列する。
    private static func alignWithReferenceStars(
        images: [CIImage],
        referenceIndex: Int,
        referenceStars: [DetectedStarState],
        extent: CGRect,
        context: CIContext
    ) -> [CIImage] {
        guard images.indices.contains(referenceIndex) else { return images }
        let reference = images[referenceIndex]

        func reorderedWithReferenceFirst(_ frames: [CIImage]) -> [CIImage] {
            var out: [CIImage] = [frames[referenceIndex]]
            out.reserveCapacity(frames.count)
            for idx in frames.indices where idx != referenceIndex {
                out.append(frames[idx])
            }
            return out
        }

        guard referenceStars.count >= 3 else { return reorderedWithReferenceFirst(images) }

        guard let referenceLuma = renderLuma(reference, extent: extent, context: context) else {
            return reorderedWithReferenceFirst(images)
        }

        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 2, height > 2 else { return images }

        let referencePoints = referenceStars.map { star -> (tx: Float, ty: Float) in
            let px = Float(Int((min(max(star.x, 0), 1) * Double(width - 1)).rounded()))
            let py = Float(Int((min(max(star.y, 0), 1) * Double(height - 1)).rounded()))
            return (px, py)
        }

        var alignedByIndex = images
        alignedByIndex[referenceIndex] = reference

        var prior = SimilarityTransform.identity
        if referenceIndex + 1 < images.count {
            for index in (referenceIndex + 1)..<images.count {
                let image = images[index]
                guard let currentLuma = renderLuma(image, extent: extent, context: context) else {
                    alignedByIndex[index] = image
                    continue
                }

                let estimated = estimateSimilarityFromReferenceStars(
                    referenceLuma: referenceLuma,
                    currentLuma: currentLuma,
                    referencePoints: referencePoints,
                    width: width,
                    height: height,
                    initial: prior,
                    searchRadius: 14,
                    minPeak: 0.15
                )
                prior = estimated

                let affine = ciAffineFromImageSimilarity(estimated, imageHeight: height)
                alignedByIndex[index] = image.transformed(by: affine).cropped(to: extent)
            }
        }

        prior = SimilarityTransform.identity
        if referenceIndex > 0 {
            for index in stride(from: referenceIndex - 1, through: 0, by: -1) {
                let image = images[index]
                guard let currentLuma = renderLuma(image, extent: extent, context: context) else {
                    alignedByIndex[index] = image
                    continue
                }

                let estimated = estimateSimilarityFromReferenceStars(
                    referenceLuma: referenceLuma,
                    currentLuma: currentLuma,
                    referencePoints: referencePoints,
                    width: width,
                    height: height,
                    initial: prior,
                    searchRadius: 14,
                    minPeak: 0.15
                )
                prior = estimated

                let affine = ciAffineFromImageSimilarity(estimated, imageHeight: height)
                alignedByIndex[index] = image.transformed(by: affine).cropped(to: extent)
            }
        }

        return reorderedWithReferenceFirst(alignedByIndex)
    }

    /// 画像座標系(左上原点・Y下向き)で推定した類似変換をCoreImage座標系(左下原点・Y上向き)へ変換する。
    private static func ciAffineFromImageSimilarity(_ t: SimilarityTransform, imageHeight: Int) -> CGAffineTransform {
        let h = Float(max(imageHeight - 1, 0))

        // y-down: x' = a*x - b*y + tx, y' = b*x + a*y + ty
        // y-up  : x' = a*x + b*y + (tx - b*h)
        //         y' = -b*x + a*y + ((1-a)*h - ty)
        let ciTx = t.tx - t.b * h
        let ciTy = (1 - t.a) * h - t.ty

        return CGAffineTransform(
            a: CGFloat(t.a),
            b: CGFloat(-t.b),
            c: CGFloat(t.b),
            d: CGFloat(t.a),
            tx: CGFloat(ciTx),
            ty: CGFloat(ciTy)
        )
    }

    private static func renderLuma(_ image: CIImage, extent: CGRect, context: CIContext) -> [Float]? {
                let width = Int(extent.width)
                let height = Int(extent.height)
                guard width > 0, height > 0 else { return nil }
                guard let cg = context.createCGImage(image, from: extent) else { return nil }

                var rgba = [UInt8](repeating: 0, count: width * height * 4)
                guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                            let bitmap = CGContext(
                                data: &rgba,
                                width: width,
                                height: height,
                                bitsPerComponent: 8,
                                bytesPerRow: width * 4,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                            ) else {
                        return nil
                }

                bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var luma = [Float](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let b = i * 4
            let r = Float(rgba[b]) / 255
            let g = Float(rgba[b + 1]) / 255
            let bl = Float(rgba[b + 2]) / 255
            luma[i] = 0.299 * r + 0.587 * g + 0.114 * bl
        }
        return luma
    }

    private static func estimateSimilarityFromReferenceStars(
        referenceLuma: [Float],
        currentLuma: [Float],
        referencePoints: [(tx: Float, ty: Float)],
        width: Int,
        height: Int,
        initial: SimilarityTransform,
        searchRadius: Int,
        minPeak: Float
    ) -> SimilarityTransform {
        var model = initial
        for _ in 0..<3 {
            let pairs = matchReferenceStarsToImage(
                referenceLuma: referenceLuma,
                currentLuma: currentLuma,
                referencePoints: referencePoints,
                width: width,
                height: height,
                model: model,
                searchRadius: searchRadius,
                minPeak: minPeak
            )
            guard pairs.count >= 3 else { break }
            if let solved = solveSimilarity(pairs) {
                model = solved
            }
        }
        return model
    }

    private static func matchReferenceStarsToImage(
        referenceLuma: [Float],
        currentLuma: [Float],
        referencePoints: [(tx: Float, ty: Float)],
        width: Int,
        height: Int,
        model: SimilarityTransform,
        searchRadius: Int,
        minPeak: Float
    ) -> [(sx: Float, sy: Float, tx: Float, ty: Float)] {
        var pairs: [(sx: Float, sy: Float, tx: Float, ty: Float)] = []
        pairs.reserveCapacity(min(referencePoints.count, 2500))

        let minContrast = max(minPeak * 0.18, 0.02)
        let maxCount = min(referencePoints.count, 2500)

        for idx in 0..<maxCount {
            let target = referencePoints[idx]
            let predicted = inverseTransformPoint(model, tx: target.tx, ty: target.ty)
            let cx = Int(round(predicted.sx))
            let cy = Int(round(predicted.sy))
            if cx < 1 || cy < 1 || cx >= width - 1 || cy >= height - 1 { continue }

            let x0 = max(1, cx - searchRadius)
            let x1 = min(width - 2, cx + searchRadius)
            let y0 = max(1, cy - searchRadius)
            let y1 = min(height - 2, cy + searchRadius)

            var bestContrast: Float = -.greatestFiniteMagnitude
            var bestX = -1
            var bestY = -1

            for yy in y0...y1 {
                for xx in x0...x1 {
                    let center = currentLuma[yy * width + xx]
                    if center < minPeak { continue }

                    var ring: Float = 0
                    var ringN: Float = 0
                    for ny in (yy - 1)...(yy + 1) {
                        for nx in (xx - 1)...(xx + 1) {
                            if nx == xx && ny == yy { continue }
                            ring += currentLuma[ny * width + nx]
                            ringN += 1
                        }
                    }

                    let contrast = center - ring / max(ringN, 1)
                    if contrast > bestContrast {
                        bestContrast = contrast
                        bestX = xx
                        bestY = yy
                    }
                }
            }

            if bestContrast < minContrast || bestX < 0 || bestY < 0 { continue }

            let refX = Int(min(max(round(target.tx), 0), Float(width - 1)))
            let refY = Int(min(max(round(target.ty), 0), Float(height - 1)))
            let refValue = referenceLuma[refY * width + refX]
            if refValue < minPeak * 0.5 { continue }

            let refined = refinePeakSubpixel(currentLuma: currentLuma, width: width, height: height, x: bestX, y: bestY)
            pairs.append((sx: refined.sx, sy: refined.sy, tx: target.tx, ty: target.ty))
        }

        return pairs
    }

    private static func refinePeakSubpixel(
        currentLuma: [Float],
        width: Int,
        height: Int,
        x: Int,
        y: Int
    ) -> (sx: Float, sy: Float) {
        guard x > 0, y > 0, x < width - 1, y < height - 1 else {
            return (Float(x), Float(y))
        }

        var minValue: Float = 1
        for ny in (y - 1)...(y + 1) {
            for nx in (x - 1)...(x + 1) {
                minValue = min(minValue, currentLuma[ny * width + nx])
            }
        }

        var weightSum: Float = 0
        var sumX: Float = 0
        var sumY: Float = 0

        for ny in (y - 1)...(y + 1) {
            for nx in (x - 1)...(x + 1) {
                let value = currentLuma[ny * width + nx]
                let weight = max(value - minValue, 0)
                weightSum += weight
                sumX += weight * Float(nx)
                sumY += weight * Float(ny)
            }
        }

        if weightSum <= 1e-8 {
            return (Float(x), Float(y))
        }
        return (sumX / weightSum, sumY / weightSum)
    }

    private static func solveSimilarity(_ pairs: [(sx: Float, sy: Float, tx: Float, ty: Float)]) -> SimilarityTransform? {
        guard pairs.count >= 3 else { return nil }

        let n = Float(pairs.count)
        var mx: Float = 0
        var my: Float = 0
        var mu: Float = 0
        var mv: Float = 0
        for pair in pairs {
            mx += pair.sx
            my += pair.sy
            mu += pair.tx
            mv += pair.ty
        }
        mx /= n
        my /= n
        mu /= n
        mv /= n

        var sxx: Float = 0
        var sxy: Float = 0
        var denom: Float = 0
        for pair in pairs {
            let xc = pair.sx - mx
            let yc = pair.sy - my
            let uc = pair.tx - mu
            let vc = pair.ty - mv
            sxx += xc * uc + yc * vc
            sxy += xc * vc - yc * uc
            denom += xc * xc + yc * yc
        }
        if denom <= 1e-6 { return nil }

        let a = sxx / denom
        let b = sxy / denom
        let tx = mu - (a * mx - b * my)
        let ty = mv - (b * mx + a * my)
        return SimilarityTransform(a: a, b: b, tx: tx, ty: ty)
    }

    private static func inverseTransformPoint(_ transform: SimilarityTransform, tx: Float, ty: Float) -> (sx: Float, sy: Float) {
        let det = transform.a * transform.a + transform.b * transform.b
        if det <= 1e-8 {
            return (tx, ty)
        }

        let vx = tx - transform.tx
        let vy = ty - transform.ty
        let sx = (transform.a * vx + transform.b * vy) / det
        let sy = (-transform.b * vx + transform.a * vy) / det
        return (sx, sy)
    }

    private static func meanComposite(_ images: [CIImage], extent: CGRect) -> CIImage? {
        guard let first = images.first else { return nil }
        var sumImage = first

        for image in images.dropFirst() {
            let addFilter = CIFilter.additionCompositing()
            addFilter.inputImage = image
            addFilter.backgroundImage = sumImage
            guard let output = addFilter.outputImage else { return nil }
            sumImage = output.cropped(to: extent)
        }

        let divisor = CGFloat(max(images.count, 1))
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = sumImage
        matrix.rVector = CIVector(x: 1.0 / divisor, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: 1.0 / divisor, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: 1.0 / divisor, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return matrix.outputImage?.cropped(to: extent)
    }

    private static func maximumComposite(_ images: [CIImage], extent: CGRect) -> CIImage? {
        guard let first = images.first else { return nil }
        var stacked = first
        for image in images.dropFirst() {
            let filter = CIFilter.maximumCompositing()
            filter.inputImage = image
            filter.backgroundImage = stacked
            guard let output = filter.outputImage else { return nil }
            stacked = output.cropped(to: extent)
        }
        return stacked
    }

    private static func weightedMeanComposite(images: [CIImage], weights: [Float], extent: CGRect) -> CIImage? {
        guard images.count == weights.count, let first = images.first else { return nil }
        var weightedSum: CIImage?

        for (index, image) in images.enumerated() {
            let w = max(weights[index], 0.0001)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            matrix.rVector = CIVector(x: CGFloat(w), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(w), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(w), w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            guard let weighted = matrix.outputImage?.cropped(to: extent) else { continue }

            if let current = weightedSum {
                let addFilter = CIFilter.additionCompositing()
                addFilter.inputImage = weighted
                addFilter.backgroundImage = current
                weightedSum = addFilter.outputImage?.cropped(to: extent)
            } else {
                weightedSum = weighted
            }
        }

        guard let sum = weightedSum else { return first }
        let totalWeight = max(weights.reduce(0, +), 0.0001)
        let inv = 1.0 / CGFloat(totalWeight)
        let normalize = CIFilter.colorMatrix()
        normalize.inputImage = sum
        normalize.rVector = CIVector(x: inv, y: 0, z: 0, w: 0)
        normalize.gVector = CIVector(x: 0, y: inv, z: 0, w: 0)
        normalize.bVector = CIVector(x: 0, y: 0, z: inv, w: 0)
        normalize.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return normalize.outputImage?.cropped(to: extent)
    }

    private static func mixImages(base: CIImage, accent: CIImage, factor: Double, extent: CGRect) -> CIImage {
        let t = CGFloat(min(max(factor, 0), 1))

        let baseScale = CIFilter.colorMatrix()
        baseScale.inputImage = base
        baseScale.rVector = CIVector(x: 1 - t, y: 0, z: 0, w: 0)
        baseScale.gVector = CIVector(x: 0, y: 1 - t, z: 0, w: 0)
        baseScale.bVector = CIVector(x: 0, y: 0, z: 1 - t, w: 0)
        baseScale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let accentScale = CIFilter.colorMatrix()
        accentScale.inputImage = accent
        accentScale.rVector = CIVector(x: t, y: 0, z: 0, w: 0)
        accentScale.gVector = CIVector(x: 0, y: t, z: 0, w: 0)
        accentScale.bVector = CIVector(x: 0, y: 0, z: t, w: 0)
        accentScale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let addFilter = CIFilter.additionCompositing()
        addFilter.inputImage = accentScale.outputImage
        addFilter.backgroundImage = baseScale.outputImage
        return (addFilter.outputImage ?? base).cropped(to: extent)
    }

    private static func maskedLuminanceScores(
        images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> [(index: Int, score: Float)] {
        images.enumerated().map { index, image in
            let prepared: CIImage
            if let mask {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = image
                blend.backgroundImage = CIImage(color: .black).cropped(to: extent)
                blend.maskImage = mask
                prepared = (blend.outputImage ?? image).cropped(to: extent)
            } else {
                prepared = image
            }

            let gray = CIFilter.colorControls()
            gray.inputImage = prepared
            gray.saturation = 0
            let average = CIFilter.areaAverage()
            average.inputImage = gray.outputImage ?? prepared
            average.extent = extent

            guard let output = average.outputImage else { return (index, 0) }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(
                output,
                toBitmap: &pixel,
                rowBytes: 4,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
            return (index, Float(pixel[0]) / 255.0)
        }
    }

    private static func trimmedImages(
        images: [CIImage],
        scores: [(index: Int, score: Float)],
        lower: Double,
        upper: Double
    ) -> [CIImage] {
        guard images.count >= 4, scores.count == images.count else { return images }
        let sorted = scores.sorted(by: { $0.score < $1.score })
        let dropLow = Int(Double(sorted.count) * min(max(lower, 0), 0.45))
        let dropHigh = Int(Double(sorted.count) * min(max(upper, 0), 0.45))
        let start = min(max(0, dropLow), sorted.count - 1)
        let end = max(start, sorted.count - 1 - dropHigh)
        let indices = sorted[start...end].map(\.index)
        let selected = indices.map { images[$0] }
        return selected.isEmpty ? images : selected
    }

    /// マスク領域の平均輝度を基準フレームへ寄せる露出正規化。
    private static func normalizeExposure(
        _ images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> [CIImage] {
        guard !images.isEmpty else { return images }
        let scores = maskedLuminanceScores(images: images, mask: mask, extent: extent, context: context)
        guard let ref = scores.first?.score else { return images }

        return images.enumerated().map { index, image in
            let score = max(scores.first(where: { $0.index == index })?.score ?? ref, 0.001)
            let ratio = ref / score
            let gain = min(max(ratio, 0.68), 1.28)
            return applyGain(image, gain: gain, extent: extent)
        }
    }

    private static func matchLuminanceToReference(
        image: CIImage,
        reference: CIImage,
        extent: CGRect,
        context: CIContext
    ) -> CIImage {
        let current = max(averageLuminance(image: image, extent: extent, context: context), 0.001)
        let target = max(averageLuminance(image: reference, extent: extent, context: context), 0.001)
        let ratio = target / current
        let clamped = min(max(ratio, 0.58), 1.02)
        return applyGain(image, gain: clamped, extent: extent)
    }

    private static func limitPeakHighlightIfNeeded(image: CIImage, extent: CGRect, context: CIContext) -> CIImage {
        let areaMax = CIFilter.areaMaximum()
        areaMax.inputImage = image
        areaMax.extent = extent
        guard let maxPixel = areaMax.outputImage else { return image }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            maxPixel,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )

        let peak = Float(max(pixel[0], max(pixel[1], pixel[2]))) / 255.0
        if peak <= 0.90 { return image }

        let targetPeak: Float = 0.86
        let gain = max(min(targetPeak / max(peak, 0.001), 1.0), 0.18)
        return applyGain(image, gain: gain, extent: extent)
    }

    private static func reduceSkyNoise(
        image: CIImage,
        skyMask: CIImage?,
        starMask: CIImage?,
        frameCount: Int,
        extent: CGRect
    ) -> CIImage {
        let count = max(frameCount, 1)
        let t = min(max(Float(count - 2) / 8.0, 0), 1)

        let denoise = CIFilter.noiseReduction()
        denoise.inputImage = image
        // 枚数が少ないケースで体感できるよう、ノイズ低減を一段強める。
        denoise.noiseLevel = 0.060 - t * 0.020
        denoise.sharpness = 0.28 + t * 0.12
        let denoisedPass1 = (denoise.outputImage ?? image).cropped(to: extent)

        let denoise2 = CIFilter.noiseReduction()
        denoise2.inputImage = denoisedPass1
        denoise2.noiseLevel = 0.020 - t * 0.006
        denoise2.sharpness = 0.20
        let denoised = (denoise2.outputImage ?? denoisedPass1).cropped(to: extent)

        var applyMask: CIImage
        if let skyMask {
            applyMask = softenedMask(skyMask, radius: 1.8, extent: extent)
        } else {
            applyMask = CIImage(color: .white).cropped(to: extent)
        }

        if let starMask {
            // 星近傍を保護しつつ、周辺空のノイズ低減は効かせる。
            let starProtect = invertMask(softenedMask(starMask, radius: 2.6, extent: extent), extent: extent)
            let multiply = CIFilter.multiplyCompositing()
            multiply.inputImage = applyMask
            multiply.backgroundImage = starProtect
            applyMask = (multiply.outputImage ?? applyMask).cropped(to: extent)
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = denoised
        blend.backgroundImage = image
        blend.maskImage = applyMask
        let denoisedSky = (blend.outputImage ?? image).cropped(to: extent)
        return recoverStarDetail(image: denoisedSky, starMask: starMask, frameCount: count, extent: extent)
    }

    private static func recoverStarDetail(image: CIImage, starMask: CIImage?, frameCount: Int, extent: CGRect) -> CIImage {
        guard let starMask else { return image }
        // ノイズ再増幅を防ぐため、シャープ復元は控えめにする。
        let sharpenAmount: Float = frameCount >= 8 ? 0.20 : (frameCount >= 4 ? 0.12 : 0.05)

        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = image
        sharpen.sharpness = sharpenAmount
        let sharpened = (sharpen.outputImage ?? image).cropped(to: extent)

        let starRegion = softenedMask(starMask, radius: 1.6, extent: extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = sharpened
        blend.backgroundImage = image
        blend.maskImage = starRegion
        return (blend.outputImage ?? image).cropped(to: extent)
    }

    private static func makeDenoiseAnchorImage(
        images: [CIImage],
        mask: CIImage?,
        extent: CGRect,
        context: CIContext
    ) -> CIImage? {
        guard !images.isEmpty else { return nil }
        let scores = maskedLuminanceScores(images: images, mask: mask, extent: extent, context: context)
        let candidates = trimmedImages(images: images, scores: scores, lower: 0.15, upper: 0.20)
        return meanComposite(candidates, extent: extent)
    }

    private static func blendWithDenoiseAnchor(
        image: CIImage,
        anchor: CIImage?,
        mode: StackMode,
        frameCount: Int,
        extent: CGRect
    ) -> CIImage {
        guard let anchor else { return image }

        let modeFactor: Double
        switch mode {
        case .average:
            modeFactor = 0.14
        case .sigmaClip:
            modeFactor = 0.16
        case .max:
            modeFactor = 0.46
        case .percentile:
            modeFactor = 0.38
        case .weightedMean:
            modeFactor = 0.30
        case .median:
            modeFactor = 0.20
        case .mean:
            modeFactor = 0.14
        case .sigmaClipMean:
            modeFactor = 0.10
        }

        let count = max(frameCount, 1)
        let frameT = min(max(Double(count - 2) / 10.0, 0), 1)
        let factor = modeFactor * (1.0 - 0.45 * frameT)
        return mixImages(base: image, accent: anchor, factor: factor, extent: extent)
    }

    private static func applyGain(_ image: CIImage, gain: Float, extent: CGRect) -> CIImage {
        let g = CGFloat(max(gain, 0.0001))
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: g, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: g, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return (matrix.outputImage ?? image).cropped(to: extent)
    }

    private static func averageLuminance(image: CIImage, extent: CGRect, context: CIContext) -> Float {
        let gray = CIFilter.colorControls()
        gray.inputImage = image
        gray.saturation = 0

        let average = CIFilter.areaAverage()
        average.inputImage = gray.outputImage ?? image
        average.extent = extent
        guard let output = average.outputImage else { return 0 }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return Float(pixel[0]) / 255.0
    }

    nonisolated static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) -> UIImage? {
        guard resolution > 0, mask.count == resolution * resolution else { return nil }

        let maxValue = mask.max() ?? 0
        if maxValue == 0 { return nil }

        var rgba = [UInt8](repeating: 0, count: resolution * resolution * 4)
        for i in 0..<(resolution * resolution) {
            let strength = mask[i]
            let alpha = UInt8(Double(strength) * 0.42)
            rgba[i * 4 + 3] = alpha

            // premultiplied alpha to avoid edge color bleed.
            rgba[i * 4] = UInt8((Int(alpha) * 255) / 255)
            rgba[i * 4 + 1] = UInt8((Int(alpha) * 90) / 255)
            rgba[i * 4 + 2] = UInt8((Int(alpha) * 40) / 255)
        }

        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cgImage = CGImage(
                width: resolution,
                height: resolution,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: resolution * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }

    private static func normalizedCIImage(from image: UIImage) -> CIImage? {
        if let cgImage = image.cgImage {
            return CIImage(cgImage: cgImage)
                .oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        if let ciImage = image.ciImage {
            return ciImage.oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        }
        return nil
    }

    private static func fitToExtent(_ image: CIImage, target: CGRect) -> CIImage {
        let sx = target.width / image.extent.width
        let sy = target.height / image.extent.height
        let scale = max(sx, sy)

        let scaled: CIImage
        if abs(scale - 1) < 0.001 {
            scaled = image
        } else {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = image
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1
            scaled = (lanczos.outputImage ?? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        }

        let tx = target.midX - scaled.extent.midX
        let ty = target.midY - scaled.extent.midY

        return scaled
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .cropped(to: target)
    }

    /// 選択されたBlendPolicyに従って空と地上を合成する。
    private static func blendSkyAndGround(
        sky: CIImage,
        ground: CIImage,
        skyMask: CIImage,
        groundMask: CIImage,
        starMask: CIImage?,
        policy: BlendPolicy,
        featherRadius: Double,
        exposureCompensation: Double,
        extent: CGRect
    ) -> CIImage {
        let clampedFeather = max(0.0001, min(featherRadius, 0.08))
        let featherPixels = max(1.0, extent.width * clampedFeather)

        switch policy {
        case .hardMask:
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = skyMask
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .alphaBlend:
            return rustStyleComposite(sky: sky, ground: ground, groundMask: groundMask, featherRadius: 2, extent: extent)

        case .featherBlend:
            let radius = max(1, Int(featherPixels.rounded()))
            return rustStyleComposite(sky: sky, ground: ground, groundMask: groundMask, featherRadius: radius, extent: extent)

        case .exposureMerge:
            let ev = CGFloat(-0.4 + min(max(exposureCompensation, 0), 1) * 1.2)
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = ground
            exposure.ev = Float(ev)
            let adjustedGround = (exposure.outputImage ?? ground).cropped(to: extent)
            let soft = softenedMask(skyMask, radius: featherPixels, extent: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = adjustedGround
            blend.maskImage = soft
            return (blend.outputImage ?? sky).cropped(to: extent)

        case .luminanceGuidedBlend:
            let grayscale = CIFilter.colorControls()
            grayscale.inputImage = sky
            grayscale.saturation = 0

            let boosted = CIFilter.gammaAdjust()
            boosted.inputImage = grayscale.outputImage
            boosted.power = 0.72
            let luminanceMask = (boosted.outputImage ?? grayscale.outputImage ?? sky).cropped(to: extent)

            let starPriorityMask: CIImage
            if let starMask {
                let merge = CIFilter.maximumCompositing()
                merge.inputImage = luminanceMask
                merge.backgroundImage = softenedMask(starMask, radius: 2.0, extent: extent)
                starPriorityMask = (merge.outputImage ?? luminanceMask).cropped(to: extent)
            } else {
                starPriorityMask = luminanceMask
            }

            let gate = CIFilter.minimumCompositing()
            gate.inputImage = softenedMask(skyMask, radius: featherPixels, extent: extent)
            gate.backgroundImage = starPriorityMask
            let finalMask = (gate.outputImage ?? skyMask).cropped(to: extent)

            let blend = CIFilter.blendWithMask()
            blend.inputImage = sky
            blend.backgroundImage = ground
            blend.maskImage = finalMask
            return (blend.outputImage ?? sky).cropped(to: extent)
        }
    }

    /// Rust実装に合わせたマスクぼかし＋2層ブレンド。
    private static func rustStyleComposite(
        sky: CIImage,
        ground: CIImage,
        groundMask: CIImage,
        featherRadius: Int,
        extent: CGRect
    ) -> CIImage {
        let maskForBlend: CIImage
        if featherRadius <= 0 {
            maskForBlend = groundMask.cropped(to: extent)
        } else {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = groundMask
            blur.radius = Float(featherRadius)
            maskForBlend = (blur.outputImage ?? groundMask).cropped(to: extent)
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = ground
        blend.backgroundImage = sky
        blend.maskImage = maskForBlend
        return (blend.outputImage ?? sky).cropped(to: extent)
    }

    private static func softenedMask(_ mask: CIImage, radius: CGFloat, extent: CGRect) -> CIImage {
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mask
        blur.radius = Float(max(radius, 0.001))
        return (blur.outputImage ?? mask).cropped(to: extent)
    }

    private static func invertMask(_ mask: CIImage, extent: CGRect) -> CIImage {
        let invert = CIFilter.colorInvert()
        invert.inputImage = mask
        return (invert.outputImage ?? mask).cropped(to: extent)
    }

    private static func latestGroundMaskPNGURL() -> URL {
        let baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("StarStacker", isDirectory: true)
            .appendingPathComponent("detection", isDirectory: true)
            .appendingPathComponent("latest_ground_mask.png", isDirectory: false)
    }

    private static func loadDetectedStarsFromJSON() -> [DetectedStarState] {
        let url = StarDetectProcessor.latestDetectionsJSONURL()
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StarDetectionsFile.self, from: data),
              !decoded.stars.isEmpty else {
            return []
        }

        let widthDenom = max(1, decoded.width - 1)
        let heightDenom = max(1, decoded.height - 1)

        return decoded.stars.map { star in
            let nx = Double(star.x) / Double(widthDenom)
            let ny = Double(star.y) / Double(heightDenom)
            return DetectedStarState(
                x: min(max(nx, 0), 1),
                y: min(max(ny, 0), 1),
                brightness: Double(star.response),
                isSelected: true
            )
        }
    }

    private static func loadGroundMaskPNG(extent: CGRect) -> CIImage? {
        let url = latestGroundMaskPNGURL()
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data),
              let ci = normalizedCIImage(from: image) else {
            return nil
        }

        let fitted = fitToExtent(ci, target: extent)
        let gray = CIFilter.colorControls()
        gray.inputImage = fitted
        gray.saturation = 0
        return (gray.outputImage ?? fitted).cropped(to: extent)
    }

    private static func makeStarRegionMask(
        reference: CIImage,
        selectedDetectedStars: [DetectedStarState],
        extent: CGRect,
        context: CIContext
    ) -> CIImage? {

        let maskWidth = 1024
        let ratio = Double(extent.height / max(extent.width, 1))
        let maskHeight = max(Int(Double(maskWidth) * ratio), 64)
        var bytes = [UInt8](repeating: 0, count: maskWidth * maskHeight)

        let radius = 2

        guard !selectedDetectedStars.isEmpty else {
            return nil
        }

        for star in selectedDetectedStars {
            let normalizedX = min(max(star.x, 0), 1)
            let normalizedY = min(max(star.y, 0), 1)
            let cx = Int(normalizedX * Double(maskWidth - 1))
            let cy = Int(normalizedY * Double(maskHeight - 1))
            let minX = max(0, cx - radius)
            let maxX = min(maskWidth - 1, cx + radius)
            let minY = max(0, cy - radius)
            let maxY = min(maskHeight - 1, cy + radius)

            for y in minY...maxY {
                for x in minX...maxX {
                    let dx = x - cx
                    let dy = y - cy
                    if dx * dx + dy * dy <= radius * radius {
                        bytes[y * maskWidth + x] = 255
                    }
                }
            }
        }

        guard bytes.contains(where: { $0 > 0 }) else { return nil }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgMask = CGImage(
                width: maskWidth,
                height: maskHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: maskWidth,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        let mask = CIImage(cgImage: cgMask)
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(maskWidth), y: extent.height / CGFloat(maskHeight)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        return softenedMask(mask, radius: 1.8, extent: extent)
    }

}
