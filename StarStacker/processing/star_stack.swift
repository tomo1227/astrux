//
//  star_stack.swift
//  StarStacker
//

import UIKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation

struct StarStackProcessor {
    private struct GrayImage {
        let width: Int
        let height: Int
        let luma: [UInt8]
    }

    private struct RgbImage {
        let width: Int
        let height: Int
        let raw: [UInt8]
    }

    private struct SimilarityTransform {
        let a: Float
        let b: Float
        let tx: Float
        let ty: Float

        static func identity() -> SimilarityTransform {
            SimilarityTransform(a: 1, b: 0, tx: 0, ty: 0)
        }
    }

    private struct StarDetection {
        let x: UInt32
        let y: UInt32
        let response: Float
    }

    private struct FrameMetrics {
        let score: Float
        let starScore: Float
    }

    private struct StarDetectionJson: Decodable {
        let x: Float
        let y: Float
        let response: Float?
    }

    private enum ReferenceStarsFile: Decodable {
        case array([StarDetectionJson])
        case wrapped(stars: [StarDetectionJson])

        private enum CodingKeys: String, CodingKey {
            case stars
        }

        init(from decoder: Decoder) throws {
            if let arr = try? [StarDetectionJson](from: decoder) {
                self = .array(arr)
                return
            }

            let container = try decoder.container(keyedBy: CodingKeys.self)
            let stars = try container.decode([StarDetectionJson].self, forKey: .stars)
            self = .wrapped(stars: stars)
        }
    }

    private struct StarMatchPair {
        let sx: Float
        let sy: Float
        let tx: Float
        let ty: Float
    }

    private struct WarpSample {
        let x0: UInt32
        let y0: UInt32
        let fx: Float
        let fy: Float
    }

    private nonisolated static let invalidWarpX: UInt32 = .max

    private struct InverseWarpParams {
        let dsxDx: Float
        let dsyDx: Float
        let dsxDy: Float
        let dsyDy: Float
        let rowSx0: Float
        let rowSy0: Float
    }

    nonisolated static func detectStarsDoG(from image: UIImage, maxDimension: Int) -> [StarPoint] {
        _ = image
        _ = maxDimension

        let url = StarDetectProcessor.latestDetectionsJSONURL()
        guard let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(ReferenceStarsFile.self, from: data) else {
            return []
        }

        let stars: [StarDetectionJson]
        switch parsed {
        case .array(let v):
            stars = v
        case .wrapped(let wrapped):
            stars = wrapped
        }

        return stars.map { s in
            StarPoint(
                x: UInt32(max(0, Int(s.x.rounded()))),
                y: UInt32(max(0, Int(s.y.rounded()))),
                intensity: s.response ?? 1.0
            )
        }
    }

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
        _ = exposureCompensation
        _ = selectedDetectedStars
        _ = groundBrushMask
        _ = brushMaskResolution

        guard uiImages.count >= 2 else { return nil }
        guard uiImages.indices.contains(referenceIndex) else { return nil }

        guard let rgbImages = loadRgbImages(uiImages),
              let lumaImages = loadLumaImages(uiImages) else {
            return nil
        }

        let width = rgbImages[referenceIndex].width
        let height = rgbImages[referenceIndex].height
        guard width > 1, height > 1 else { return nil }

        for img in rgbImages where img.width != width || img.height != height {
            return nil
        }

        let referenceStars = loadReferenceStarsJson(referenceWidth: width, referenceHeight: height)
        guard !referenceStars.isEmpty else { return nil }

        let referenceLuma = lumaImages[referenceIndex]

        var transforms = Array(repeating: SimilarityTransform.identity(), count: lumaImages.count)
        var prior = SimilarityTransform.identity()

        if referenceIndex + 1 < lumaImages.count {
            for i in (referenceIndex + 1)..<lumaImages.count {
                let t = estimateSimilarityFromReferenceStars(
                    referenceLuma,
                    lumaImages[i],
                    referenceStars: referenceStars,
                    prior: prior,
                    searchRadius: 14,
                    matchMinPeak: 0.15
                )
                transforms[i] = t
                prior = t
            }
        }

        prior = .identity()
        if referenceIndex > 0 {
            for i in stride(from: referenceIndex - 1, through: 0, by: -1) {
                let t = estimateSimilarityFromReferenceStars(
                    referenceLuma,
                    lumaImages[i],
                    referenceStars: referenceStars,
                    prior: prior,
                    searchRadius: 14,
                    matchMinPeak: 0.15
                )
                transforms[i] = t
                prior = t
            }
        }

        let skyMetrics: [FrameMetrics]? = stackModeUsesMetrics(skyMode)
            ? estimateFrameMetricsFromLuma(lumaImages, transforms, referenceStars)
            : nil

        let groundTransforms = Array(repeating: SimilarityTransform.identity(), count: lumaImages.count)
        let groundMetrics: [FrameMetrics]? = stackModeUsesMetrics(groundMode)
            ? estimateFrameMetricsFromLuma(lumaImages, groundTransforms, referenceStars)
            : nil

        let percentileP = Float(min(max(percentile, 0.5), 0.98))
        let sigmaK = Float(max(sigmaClipSigma, 0.1))
        let sigmaScoreK = sigmaK
        let weightBeta: Float = 2.0
        let weightGamma: Float = Float(max(weightedStarBoost - 1.0, 0.0))

        guard let skyStack = stackByMode(
            mode: skyMode,
            rgbImages: rgbImages,
            transforms: transforms,
            metrics: skyMetrics,
            sigmaClipK: sigmaK,
            sigmaClipIters: 2,
            trimRatio: 0.1,
            middleRatio: 0.5,
            percentileP: percentileP,
            sigmaScoreK: sigmaScoreK,
            weightBeta: weightBeta,
            weightGamma: weightGamma
        ) else {
            return nil
        }

        if !preserveForeground {
            return makeUIImage(from: skyStack)
        }

        guard let groundStack = stackByMode(
            mode: groundMode,
            rgbImages: rgbImages,
            transforms: groundTransforms,
            metrics: groundMetrics,
            sigmaClipK: sigmaK,
            sigmaClipIters: 2,
            trimRatio: 0.1,
            middleRatio: 0.5,
            percentileP: percentileP,
            sigmaScoreK: sigmaScoreK,
            weightBeta: weightBeta,
            weightGamma: weightGamma
        ) else {
            return nil
        }

        guard let groundMask = loadGroundMask(expectedWidth: width, expectedHeight: height) else {
            return makeUIImage(from: skyStack)
        }

        let autoFeather = UInt32(max(0, Int((Double(width) * max(featherRadius, 0)).rounded())))
        let groundFeather: UInt32
        switch blendPolicy {
        case .hardMask:
            groundFeather = 0
        case .alphaBlend:
            groundFeather = max(2, min(autoFeather, 8))
        case .featherBlend, .exposureMerge, .luminanceGuidedBlend:
            groundFeather = max(1, autoFeather)
        }

        guard let composited = compositeSkyAndGround(skyStack, groundStack, groundMask, groundFeather) else {
            return nil
        }

        return makeUIImage(from: composited)
    }

    nonisolated static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) -> UIImage? {
        guard resolution > 0, mask.count == resolution * resolution else { return nil }
        guard (mask.max() ?? 0) > 0 else { return nil }

        var rgba = [UInt8](repeating: 0, count: resolution * resolution * 4)
        for i in 0..<(resolution * resolution) {
            let strength = mask[i]
            let alpha = UInt8(Double(strength) * 0.42)
            rgba[i * 4 + 3] = alpha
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

    private static func appDetectionDirectoryURL() -> URL {
        let baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("StarStacker", isDirectory: true)
            .appendingPathComponent("detection", isDirectory: true)
    }

    private static func latestGroundMaskPNGURL() -> URL {
        appDetectionDirectoryURL().appendingPathComponent("latest_ground_mask.png", isDirectory: false)
    }

    private static func loadReferenceStarsJson(referenceWidth: Int, referenceHeight: Int) -> [StarDetection] {
        let path = StarDetectProcessor.latestDetectionsJSONURL().path
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(ReferenceStarsFile.self, from: data) else {
            return []
        }

        let stars: [StarDetectionJson]
        switch parsed {
        case .array(let v):
            stars = v
        case .wrapped(let wrapped):
            stars = wrapped
        }

        let maxX = UInt32(max(referenceWidth - 1, 0))
        let maxY = UInt32(max(referenceHeight - 1, 0))

        return stars.map { s in
            let sx = UInt32(max(0, Int(s.x.rounded())))
            let sy = UInt32(max(0, Int(s.y.rounded())))
            return StarDetection(
                x: min(sx, maxX),
                y: min(sy, maxY),
                response: s.response ?? 1.0
            )
        }
    }

    private static func loadGroundMask(expectedWidth: Int, expectedHeight: Int) -> GrayImage? {
        let url = latestGroundMaskPNGURL()
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        let pixelCount = expectedWidth * expectedHeight
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rgba,
                width: expectedWidth,
                height: expectedHeight,
                bitsPerComponent: 8,
                bytesPerRow: expectedWidth * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // The brush mask is stored in editor resolution; resample to frame size here.
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: expectedWidth, height: expectedHeight))

        var luma = [UInt8](repeating: 0, count: pixelCount)
        for i in 0..<pixelCount {
            let b = i * 4
            let r = Float(rgba[b])
            let g = Float(rgba[b + 1])
            let bl = Float(rgba[b + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * bl
            luma[i] = UInt8(max(0, min(255, Int(y.rounded()))))
        }

        return GrayImage(width: expectedWidth, height: expectedHeight, luma: luma)
    }

    private static func loadRgbImages(_ images: [UIImage]) -> [RgbImage]? {
        var out: [RgbImage] = []
        out.reserveCapacity(images.count)

        for image in images {
            guard let rgb = makeRgbImage(from: image) else { return nil }
            out.append(rgb)
        }
        return out
    }

    private static func loadLumaImages(_ images: [UIImage]) -> [GrayImage]? {
        var out: [GrayImage] = []
        out.reserveCapacity(images.count)

        for image in images {
            guard let luma = makeGrayImage(from: image) else { return nil }
            out.append(luma)
        }
        return out
    }

    private static func makeRgbImage(from image: UIImage) -> RgbImage? {
        guard let cgImage = normalizedCGImage(from: image) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        let pixelCount = width * height

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var raw = [UInt8](repeating: 0, count: pixelCount * 3)
        for i in 0..<pixelCount {
            let srcBase = i * 4
            let dstBase = i * 3
            raw[dstBase] = rgba[srcBase]
            raw[dstBase + 1] = rgba[srcBase + 1]
            raw[dstBase + 2] = rgba[srcBase + 2]
        }

        return RgbImage(width: width, height: height, raw: raw)
    }

    private static func makeGrayImage(from image: UIImage) -> GrayImage? {
        guard let cgImage = normalizedCGImage(from: image) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        let pixelCount = width * height

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
        guard let ctx = CGContext(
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

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var luma = [UInt8](repeating: 0, count: pixelCount)
        for i in 0..<pixelCount {
            let base = i * 4
            let r = Float(rgba[base])
            let g = Float(rgba[base + 1])
            let b = Float(rgba[base + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            luma[i] = UInt8(max(0, min(255, Int(y.rounded()))))
        }

        return GrayImage(width: width, height: height, luma: luma)
    }

    private static func normalizedCGImage(from image: UIImage) -> CGImage? {
        let context = CIContext()
        let ci: CIImage?
        if let cg = image.cgImage {
            ci = CIImage(cgImage: cg).oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        } else if let src = image.ciImage {
            ci = src.oriented(forExifOrientation: Int32(image.imageOrientation.exifOrientation))
        } else {
            ci = nil
        }

        guard let ci else { return nil }
        let extent = ci.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return context.createCGImage(ci, from: extent)
    }

    private static func makeUIImage(from rgb: RgbImage) -> UIImage? {
        guard rgb.width > 0, rgb.height > 0,
              rgb.raw.count == rgb.width * rgb.height * 3,
              let provider = CGDataProvider(data: Data(rgb.raw) as CFData),
              let cgImage = CGImage(
                width: rgb.width,
                height: rgb.height,
                bitsPerComponent: 8,
                bitsPerPixel: 24,
                bytesPerRow: rgb.width * 3,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }

    private static func stackModeUsesMetrics(_ mode: StackMode) -> Bool {
        switch mode {
        case .mean, .median, .percentile, .sigmaClipMean, .weightedMean:
            return true
        default:
            return false
        }
    }

    private static func stackByMode(
        mode: StackMode,
        rgbImages: [RgbImage],
        transforms: [SimilarityTransform],
        metrics: [FrameMetrics]?,
        sigmaClipK: Float,
        sigmaClipIters: UInt32,
        trimRatio: Float,
        middleRatio: Float,
        percentileP: Float,
        sigmaScoreK: Float,
        weightBeta: Float,
        weightGamma: Float
    ) -> RgbImage? {
        switch mode {
        case .average:
            return stackImagesAverage(rgbImages, transforms)
        case .sigmaClip:
            return stackImagesSigmaClip(rgbImages, transforms, sigmaClipK, sigmaClipIters)
        case .mean:
            guard let metrics else { return nil }
            return stackImagesTrimmedMean(rgbImages, transforms, metrics, trimRatio)
        case .median:
            guard let metrics else { return nil }
            return stackImagesMedianApprox(rgbImages, transforms, metrics, middleRatio)
        case .max:
            return stackImagesMax(rgbImages, transforms)
        case .percentile:
            guard let metrics else { return nil }
            return stackImagesPercentileMix(rgbImages, transforms, metrics, percentileP, trimRatio)
        case .sigmaClipMean:
            guard let metrics else { return nil }
            return stackImagesSigmaClipMean(rgbImages, transforms, metrics, sigmaScoreK)
        case .weightedMean:
            guard let metrics else { return nil }
            return stackImagesWeightedMean(rgbImages, transforms, metrics, weightBeta, weightGamma)
        }
    }

    private static func estimateFrameMetricsFromLuma(
        _ lumaImages: [GrayImage],
        _ transforms: [SimilarityTransform],
        _ referenceStars: [StarDetection]
    ) -> [FrameMetrics]? {
        if lumaImages.isEmpty || lumaImages.count != transforms.count {
            return nil
        }

        guard let first = lumaImages.first else { return nil }
        let width = first.width
        let height = first.height

        for img in lumaImages.dropFirst() where img.width != width || img.height != height {
            return nil
        }

        func inverseTransformPoint(_ t: SimilarityTransform, _ x: Float, _ y: Float) -> (Float, Float) {
            let det = t.a * t.a + t.b * t.b
            if det <= 1e-8 {
                return (x, y)
            }

            let dx = x - t.tx
            let dy = y - t.ty
            let sx = (t.a * dx + t.b * dy) / det
            let sy = (-t.b * dx + t.a * dy) / det
            return (sx, sy)
        }

        func sampleLumaBilinear(_ luma: GrayImage, _ x: Float, _ y: Float) -> Float? {
            if luma.width < 2 || luma.height < 2 { return nil }
            let w = luma.width
            let h = luma.height
            if x < 0.0 || y < 0.0 || x >= Float(w - 1) || y >= Float(h - 1) { return nil }

            let x0 = Int(x.rounded(.down))
            let y0 = Int(y.rounded(.down))
            let x1 = x0 + 1
            let y1 = y0 + 1
            let fx = x - Float(x0)
            let fy = y - Float(y0)

            let idx00 = y0 * w + x0
            let idx10 = y0 * w + x1
            let idx01 = y1 * w + x0
            let idx11 = y1 * w + x1

            let p00 = Float(luma.luma[idx00]) / 255.0
            let p10 = Float(luma.luma[idx10]) / 255.0
            let p01 = Float(luma.luma[idx01]) / 255.0
            let p11 = Float(luma.luma[idx11]) / 255.0

            let v0 = p00 * (1.0 - fx) + p10 * fx
            let v1 = p01 * (1.0 - fx) + p11 * fx
            return v0 * (1.0 - fy) + v1 * fy
        }

        var out: [FrameMetrics] = []
        out.reserveCapacity(lumaImages.count)

        for (luma, t) in zip(lumaImages, transforms) {
            let stepX = max(luma.width / 128, 1)
            let stepY = max(luma.height / 128, 1)

            var sum: Float = 0
            var n: UInt32 = 0
            var y = 0
            while y < luma.height {
                var x = 0
                while x < luma.width {
                    sum += Float(luma.luma[y * luma.width + x]) / 255.0
                    n += 1
                    x += stepX
                }
                y += stepY
            }
            let score: Float = n > 0 ? (sum / Float(n)) : 0

            var starSum: Float = 0
            var starN: UInt32 = 0
            for s in referenceStars.prefix(3000) {
                let (sx, sy) = inverseTransformPoint(t, Float(s.x), Float(s.y))
                if let v = sampleLumaBilinear(luma, sx, sy) {
                    starSum += v
                    starN += 1
                }
            }

            let starScore: Float = starN > 0 ? (starSum / Float(starN)) : 0.0
            out.append(FrameMetrics(score: score, starScore: starScore))
        }

        return out
    }

    private static func matchReferenceStarsToImage(
        _ referenceLuma: GrayImage,
        _ currentLuma: GrayImage,
        _ referenceStars: [StarDetection],
        _ model: SimilarityTransform,
        _ searchRadius: UInt32,
        _ minPeak: Float
    ) -> [StarMatchPair] {
        var pairs: [StarMatchPair] = []
        let w = currentLuma.width
        let h = currentLuma.height
        let r = Int(searchRadius)
        let minContrast = max(minPeak * 0.18, 0.02)

        func inverseTransformPoint(_ t: SimilarityTransform, _ x: Float, _ y: Float) -> (Float, Float) {
            let det = t.a * t.a + t.b * t.b
            if det <= 1e-8 {
                return (x, y)
            }

            let dx = x - t.tx
            let dy = y - t.ty
            let sx = (t.a * dx + t.b * dy) / det
            let sy = (-t.b * dx + t.a * dy) / det
            return (sx, sy)
        }

        func pixel(_ img: GrayImage, _ x: Int, _ y: Int) -> Float {
            Float(img.luma[y * img.width + x]) / 255.0
        }

        func refinePeakSubpixel(_ img: GrayImage, _ x: Int, _ y: Int) -> (Float, Float) {
            var minV: Float = 1.0
            for ny in (y - 1)...(y + 1) {
                for nx in (x - 1)...(x + 1) {
                    minV = min(minV, pixel(img, nx, ny))
                }
            }

            var wsum: Float = 0
            var xs: Float = 0
            var ys: Float = 0
            for ny in (y - 1)...(y + 1) {
                for nx in (x - 1)...(x + 1) {
                    let v = pixel(img, nx, ny)
                    let ww = max(v - minV, 0.0)
                    wsum += ww
                    xs += ww * Float(nx)
                    ys += ww * Float(ny)
                }
            }
            if wsum <= 1e-8 {
                return (Float(x), Float(y))
            }
            return (xs / wsum, ys / wsum)
        }

        for star in referenceStars.prefix(2500) {
            let tx = Float(star.x)
            let ty = Float(star.y)
            let (px, py) = inverseTransformPoint(model, tx, ty)

            let cx = Int(px.rounded())
            let cy = Int(py.rounded())
            if cx < 1 || cy < 1 || cx >= w - 1 || cy >= h - 1 { continue }

            var best: (Int, Int, Float)?
            var bestContrast: Float = -1

            let y0 = max(cy - r, 1)
            let y1 = min(cy + r, h - 2)
            let x0 = max(cx - r, 1)
            let x1 = min(cx + r, w - 2)

            for yy in y0...y1 {
                for xx in x0...x1 {
                    let c = pixel(currentLuma, xx, yy)
                    if c < minPeak { continue }

                    var ringSum: Float = 0
                    var ringN: Float = 0
                    for ny in (yy - 1)...(yy + 1) {
                        for nx in (xx - 1)...(xx + 1) {
                            if nx == xx && ny == yy { continue }
                            ringSum += pixel(currentLuma, nx, ny)
                            ringN += 1
                        }
                    }

                    let contrast = c - ringSum / ringN
                    if contrast > bestContrast {
                        bestContrast = contrast
                        best = (xx, yy, c)
                    }
                }
            }

            if bestContrast < minContrast { continue }
            if let (bx, by, _) = best {
                let (sx, sy) = refinePeakSubpixel(currentLuma, bx, by)
                if Int(star.x) < referenceLuma.width && Int(star.y) < referenceLuma.height {
                    let refV = pixel(referenceLuma, Int(star.x), Int(star.y))
                    if refV >= minPeak * 0.5 {
                        pairs.append(StarMatchPair(sx: sx, sy: sy, tx: tx, ty: ty))
                    }
                }
            }
        }

        return pairs
    }

    private static func solveSimilarity(_ pairs: [StarMatchPair]) -> SimilarityTransform? {
        if pairs.count < 3 { return nil }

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

        var sXX: Float = 0
        var sXY: Float = 0
        var denom: Float = 0

        for pair in pairs {
            let xc = pair.sx - mx
            let yc = pair.sy - my
            let uc = pair.tx - mu
            let vc = pair.ty - mv

            sXX += xc * uc + yc * vc
            sXY += xc * vc - yc * uc
            denom += xc * xc + yc * yc
        }

        if denom <= 1e-6 { return nil }

        let a = sXX / denom
        let b = sXY / denom
        let tx = mu - (a * mx - b * my)
        let ty = mv - (b * mx + a * my)
        return SimilarityTransform(a: a, b: b, tx: tx, ty: ty)
    }

    private static func estimateSimilarityFromReferenceStars(
        _ referenceImage: GrayImage,
        _ image: GrayImage,
        referenceStars: [StarDetection],
        prior: SimilarityTransform,
        searchRadius: UInt32,
        matchMinPeak: Float
    ) -> SimilarityTransform {
        if referenceStars.count < 3 {
            return prior
        }

        var model = prior
        for _ in 0..<3 {
            let pairs = matchReferenceStarsToImage(
                referenceImage,
                image,
                referenceStars,
                model,
                searchRadius,
                matchMinPeak
            )
            if pairs.count < 3 { break }
            if let solved = solveSimilarity(pairs) {
                model = solved
            }
        }

        return model
    }

    private static func buildWarpMap(_ width: Int, _ height: Int, _ transform: SimilarityTransform) -> [WarpSample] {
        let nPix = max(width * height, 0)
        let invalid = WarpSample(x0: invalidWarpX, y0: 0, fx: 0, fy: 0)

        if width < 2 || height < 2 {
            return Array(repeating: invalid, count: nPix)
        }

        let det = transform.a * transform.a + transform.b * transform.b
        if det <= 1e-8 {
            return Array(repeating: invalid, count: nPix)
        }

        let invDet = 1.0 / det
        let dsxDx = transform.a * invDet
        let dsyDx = -transform.b * invDet
        let dsxDy = transform.b * invDet
        let dsyDy = transform.a * invDet

        var rowSx = (-transform.a * transform.tx - transform.b * transform.ty) * invDet
        var rowSy = (transform.b * transform.tx - transform.a * transform.ty) * invDet

        let maxX = Float(width - 1)
        let maxY = Float(height - 1)
        var map = Array(repeating: invalid, count: nPix)

        for y in 0..<height {
            var sx = rowSx
            var sy = rowSy
            var idx = y * width
            for _ in 0..<width {
                if sx >= 0, sy >= 0, sx < maxX, sy < maxY {
                    let x0 = UInt32(sx.rounded(.down))
                    let y0 = UInt32(sy.rounded(.down))
                    map[idx] = WarpSample(x0: x0, y0: y0, fx: sx - Float(x0), fy: sy - Float(y0))
                }
                sx += dsxDx
                sy += dsyDx
                idx += 1
            }
            rowSx += dsxDy
            rowSy += dsyDy
        }

        return map
    }

    private static func sampleBilinearFromWarp(_ buffer: [UInt8], _ stride: Int, _ sample: WarpSample) -> (Float, Float, Float) {
        let x0 = Int(sample.x0)
        let y0 = Int(sample.y0)
        let fx = sample.fx
        let fy = sample.fy

        let w00 = (1.0 - fx) * (1.0 - fy)
        let w10 = fx * (1.0 - fy)
        let w01 = (1.0 - fx) * fy
        let w11 = fx * fy

        let base = y0 * stride + x0 * 3
        let right = base + 3
        let down = base + stride
        let downRight = down + 3

        let r = Float(buffer[base]) * w00
            + Float(buffer[right]) * w10
            + Float(buffer[down]) * w01
            + Float(buffer[downRight]) * w11
        let g = Float(buffer[base + 1]) * w00
            + Float(buffer[right + 1]) * w10
            + Float(buffer[down + 1]) * w01
            + Float(buffer[downRight + 1]) * w11
        let b = Float(buffer[base + 2]) * w00
            + Float(buffer[right + 2]) * w10
            + Float(buffer[down + 2]) * w01
            + Float(buffer[downRight + 2]) * w11

        return (r, g, b)
    }

    private static func makeInverseWarpParams(_ transform: SimilarityTransform) -> InverseWarpParams? {
        let det = transform.a * transform.a + transform.b * transform.b
        if det <= 1e-8 {
            return nil
        }

        let invDet = 1.0 / det
        return InverseWarpParams(
            dsxDx: transform.a * invDet,
            dsyDx: -transform.b * invDet,
            dsxDy: transform.b * invDet,
            dsyDy: transform.a * invDet,
            rowSx0: (-transform.a * transform.tx - transform.b * transform.ty) * invDet,
            rowSy0: (transform.b * transform.tx - transform.a * transform.ty) * invDet
        )
    }

    private static func stackImagesAverage(_ images: [RgbImage], _ transforms: [SimilarityTransform]) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count { return nil }
        let width = images[0].width
        let height = images[0].height
        for img in images where img.width != width || img.height != height { return nil }

        let warpMaps = transforms.map { buildWarpMap(width, height, $0) }
        let imageBuffers = images.map { $0.raw }
        let rowStride = width * 3
        let nPix = width * height

        var outRaw = [UInt8](repeating: 0, count: nPix * 3)
        for idx in 0..<nPix {
            var sum0: Float = 0
            var sum1: Float = 0
            var sum2: Float = 0
            var cnt: UInt16 = 0

            for frameIdx in 0..<imageBuffers.count {
                let sample = warpMaps[frameIdx][idx]
                if sample.x0 == invalidWarpX { continue }
                let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], rowStride, sample)
                sum0 += p0
                sum1 += p1
                sum2 += p2
                cnt += 1
            }

            let base = idx * 3
            if cnt == 0 {
                outRaw[base] = 0
                outRaw[base + 1] = 0
                outRaw[base + 2] = 0
                continue
            }

            let c = Float(cnt)
            outRaw[base] = UInt8(max(0, min(255, Int(sum0 / c))))
            outRaw[base + 1] = UInt8(max(0, min(255, Int(sum1 / c))))
            outRaw[base + 2] = UInt8(max(0, min(255, Int(sum2 / c))))
        }

        return RgbImage(width: width, height: height, raw: outRaw)
    }

    private static func stackImagesSigmaClip(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ k: Float,
        _ iters: UInt32
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count { return nil }
        let width = images[0].width
        let height = images[0].height
        for img in images where img.width != width || img.height != height { return nil }

        if width < 2 || height < 2 {
            return nil
        }

        let inverseParams = transforms.map { makeInverseWarpParams($0) }
        let imageBuffers = images.map { $0.raw }
        let rowStride = width * 3
        let nPix = width * height
        let passes = max(iters, 1)
        let maxX = Float(width - 1)
        let maxY = Float(height - 1)
        let tileEdge = 192

        @inline(__always)
        func sampleBilinearAt(
            _ buffer: [UInt8],
            _ sx: Float,
            _ sy: Float
        ) -> (Float, Float, Float)? {
            if sx < 0 || sy < 0 || sx >= maxX || sy >= maxY {
                return nil
            }

            let x0 = Int(sx.rounded(.down))
            let y0 = Int(sy.rounded(.down))
            let fx = sx - Float(x0)
            let fy = sy - Float(y0)

            let w00 = (1.0 - fx) * (1.0 - fy)
            let w10 = fx * (1.0 - fy)
            let w01 = (1.0 - fx) * fy
            let w11 = fx * fy

            let base = y0 * rowStride + x0 * 3
            let right = base + 3
            let down = base + rowStride
            let downRight = down + 3

            let p0 = Float(buffer[base]) * w00
                + Float(buffer[right]) * w10
                + Float(buffer[down]) * w01
                + Float(buffer[downRight]) * w11
            let p1 = Float(buffer[base + 1]) * w00
                + Float(buffer[right + 1]) * w10
                + Float(buffer[down + 1]) * w01
                + Float(buffer[downRight + 1]) * w11
            let p2 = Float(buffer[base + 2]) * w00
                + Float(buffer[right + 2]) * w10
                + Float(buffer[down + 2]) * w01
                + Float(buffer[downRight + 2]) * w11
            return (p0, p1, p2)
        }

        var outRaw = [UInt8](repeating: 0, count: nPix * 3)

        for tileY in stride(from: 0, to: height, by: tileEdge) {
            let tileH = min(tileEdge, height - tileY)
            for tileX in stride(from: 0, to: width, by: tileEdge) {
                let tileW = min(tileEdge, width - tileX)
                let tilePix = tileW * tileH
                let tileVals = tilePix * 3

                var meanPrev = [Float](repeating: 0.0, count: tileVals)
                var stdPrev = [Float](repeating: 0.0, count: tileVals)
                var meanNext = [Float](repeating: 0.0, count: tileVals)
                var stdNext = [Float](repeating: 0.0, count: tileVals)

                for pass in 0..<Int(passes) {
                    for localY in 0..<tileH {
                        let y = tileY + localY
                        for localX in 0..<tileW {
                            let x = tileX + localX
                            let localIdx = localY * tileW + localX
                            let base = localIdx * 3

                            let prevMean0 = meanPrev[base]
                            let prevMean1 = meanPrev[base + 1]
                            let prevMean2 = meanPrev[base + 2]
                            let prevStd0 = stdPrev[base]
                            let prevStd1 = stdPrev[base + 1]
                            let prevStd2 = stdPrev[base + 2]

                            var sum0: Float = 0
                            var sum1: Float = 0
                            var sum2: Float = 0
                            var sumSq0: Float = 0
                            var sumSq1: Float = 0
                            var sumSq2: Float = 0
                            var cnt0: UInt16 = 0
                            var cnt1: UInt16 = 0
                            var cnt2: UInt16 = 0

                            for frameIdx in 0..<imageBuffers.count {
                                guard let params = inverseParams[frameIdx] else { continue }

                                let sx = params.rowSx0 + Float(y) * params.dsxDy + Float(x) * params.dsxDx
                                let sy = params.rowSy0 + Float(y) * params.dsyDy + Float(x) * params.dsyDx
                                guard let (p0, p1, p2) = sampleBilinearAt(imageBuffers[frameIdx], sx, sy) else {
                                    continue
                                }

                                let keep0 = pass == 0 || prevStd0 <= 1e-6 || abs(p0 - prevMean0) <= k * prevStd0
                                if keep0 {
                                    sum0 += p0
                                    sumSq0 += p0 * p0
                                    cnt0 += 1
                                }

                                let keep1 = pass == 0 || prevStd1 <= 1e-6 || abs(p1 - prevMean1) <= k * prevStd1
                                if keep1 {
                                    sum1 += p1
                                    sumSq1 += p1 * p1
                                    cnt1 += 1
                                }

                                let keep2 = pass == 0 || prevStd2 <= 1e-6 || abs(p2 - prevMean2) <= k * prevStd2
                                if keep2 {
                                    sum2 += p2
                                    sumSq2 += p2 * p2
                                    cnt2 += 1
                                }
                            }

                            if cnt0 == 0 {
                                meanNext[base] = 0
                                stdNext[base] = 0
                            } else {
                                let n0 = Float(cnt0)
                                let m0 = sum0 / n0
                                meanNext[base] = m0
                                stdNext[base] = sqrt(max(sumSq0 / n0 - m0 * m0, 0))
                            }

                            if cnt1 == 0 {
                                meanNext[base + 1] = 0
                                stdNext[base + 1] = 0
                            } else {
                                let n1 = Float(cnt1)
                                let m1 = sum1 / n1
                                meanNext[base + 1] = m1
                                stdNext[base + 1] = sqrt(max(sumSq1 / n1 - m1 * m1, 0))
                            }

                            if cnt2 == 0 {
                                meanNext[base + 2] = 0
                                stdNext[base + 2] = 0
                            } else {
                                let n2 = Float(cnt2)
                                let m2 = sum2 / n2
                                meanNext[base + 2] = m2
                                stdNext[base + 2] = sqrt(max(sumSq2 / n2 - m2 * m2, 0))
                            }
                        }
                    }

                    swap(&meanPrev, &meanNext)
                    swap(&stdPrev, &stdNext)
                }

                for localY in 0..<tileH {
                    let y = tileY + localY
                    let dstRowBase = y * width * 3
                    let srcRowBase = localY * tileW * 3
                    for localX in 0..<tileW {
                        let x = tileX + localX
                        let srcBase = srcRowBase + localX * 3
                        let dstBase = dstRowBase + x * 3

                        outRaw[dstBase] = UInt8(max(0, min(255, Int(meanPrev[srcBase]))))
                        outRaw[dstBase + 1] = UInt8(max(0, min(255, Int(meanPrev[srcBase + 1]))))
                        outRaw[dstBase + 2] = UInt8(max(0, min(255, Int(meanPrev[srcBase + 2]))))
                    }
                }
            }
        }

        return RgbImage(width: width, height: height, raw: outRaw)
    }

    private static func selectTrimmedIndices(_ metrics: [FrameMetrics], _ trimRatio: Float) -> [Int]? {
        if metrics.isEmpty { return nil }

        var pairs: [(Float, Int)] = metrics.enumerated().map { (i, m) in (m.score, i) }
        pairs.sort {
            let av = $0.0
            let bv = $1.0
            if av.isNaN || bv.isNaN { return false }
            return av < bv
        }

        let n = pairs.count
        let clampedRatio = max(0, min(0.45, trimRatio))
        let trim = Int((Float(n) * clampedRatio).rounded(.down))
        let start = min(trim, n - 1)
        let end = max(n - trim, start + 1)
        return Array(pairs[start..<end].map { $0.1 })
    }

    private static func stackImagesAverageOnIndices(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ selected: [Int]
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count || selected.isEmpty { return nil }

        let width = images[0].width
        let height = images[0].height
        for img in images where img.width != width || img.height != height { return nil }
        for i in selected where i < 0 || i >= images.count { return nil }

        let warpMaps = transforms.map { buildWarpMap(width, height, $0) }
        let imageBuffers = images.map { $0.raw }
        let stride = width * 3

        let nPix = width * height
        var outRaw = [UInt8](repeating: 0, count: nPix * 3)

        for idx in 0..<nPix {
            var sum0: Float = 0
            var sum1: Float = 0
            var sum2: Float = 0
            var cnt: UInt16 = 0

            for frameIdx in selected {
                let sample = warpMaps[frameIdx][idx]
                if sample.x0 == invalidWarpX { continue }
                let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)
                sum0 += p0
                sum1 += p1
                sum2 += p2
                cnt += 1
            }

            let base = idx * 3
            if cnt == 0 {
                outRaw[base] = 0
                outRaw[base + 1] = 0
                outRaw[base + 2] = 0
                continue
            }

            let c = Float(cnt)
            outRaw[base] = UInt8(max(0, min(255, Int(sum0 / c))))
            outRaw[base + 1] = UInt8(max(0, min(255, Int(sum1 / c))))
            outRaw[base + 2] = UInt8(max(0, min(255, Int(sum2 / c))))
        }

        return RgbImage(width: width, height: height, raw: outRaw)
    }

    private static func stackImagesTrimmedMean(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ metrics: [FrameMetrics],
        _ trimRatio: Float
    ) -> RgbImage? {
        guard let selected = selectTrimmedIndices(metrics, trimRatio) else { return nil }
        return stackImagesAverageOnIndices(images, transforms, selected)
    }

    private static func stackImagesMedianApprox(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ metrics: [FrameMetrics],
        _ middleRatio: Float
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count || images.count != metrics.count {
            return nil
        }

        var pairs: [(Float, Int)] = metrics.enumerated().map { (i, m) in (m.score, i) }
        pairs.sort {
            let av = $0.0
            let bv = $1.0
            if av.isNaN || bv.isNaN { return false }
            return av < bv
        }

        let n = pairs.count
        let ratio = max(0.1, min(1.0, middleRatio))
        let band = max(1, min(n, Int((Float(n) * ratio).rounded())))
        let start = max(n - band, 0) / 2
        let selected = Array(pairs[start..<(start + band)].map { $0.1 })
        return stackImagesAverageOnIndices(images, transforms, selected)
    }

    private static func stackImagesMax(_ images: [RgbImage], _ transforms: [SimilarityTransform]) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count { return nil }
        let width = images[0].width
        let height = images[0].height
        for img in images where img.width != width || img.height != height { return nil }

        let warpMaps = transforms.map { buildWarpMap(width, height, $0) }
        let imageBuffers = images.map { $0.raw }
        let stride = width * 3

        let nPix = width * height
        var outRaw = [UInt8](repeating: 0, count: nPix * 3)

        for idx in 0..<nPix {
            var best0: Float = 0
            var best1: Float = 0
            var best2: Float = 0

            for frameIdx in 0..<imageBuffers.count {
                let sample = warpMaps[frameIdx][idx]
                if sample.x0 == invalidWarpX { continue }
                let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)
                best0 = max(best0, p0)
                best1 = max(best1, p1)
                best2 = max(best2, p2)
            }

            let base = idx * 3
            outRaw[base] = UInt8(max(0, min(255, Int(best0))))
            outRaw[base + 1] = UInt8(max(0, min(255, Int(best1))))
            outRaw[base + 2] = UInt8(max(0, min(255, Int(best2))))
        }

        return RgbImage(width: width, height: height, raw: outRaw)
    }

    private static func stackImagesPercentileMix(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ metrics: [FrameMetrics],
        _ p: Float,
        _ trimRatio: Float
    ) -> RgbImage? {
        guard let meanImg = stackImagesTrimmedMean(images, transforms, metrics, trimRatio),
              let maxImg = stackImagesMax(images, transforms),
              meanImg.width == maxImg.width,
              meanImg.height == maxImg.height else {
            return nil
        }

        let alpha = max(0, min(0.35, (p - 0.5) / 0.48))
        let nVals = meanImg.width * meanImg.height * 3
        var out = [UInt8](repeating: 0, count: nVals)
        for i in 0..<nVals {
            let m = Float(meanImg.raw[i])
            let mx = Float(maxImg.raw[i])
            let v = m * (1.0 - alpha) + mx * alpha
            out[i] = UInt8(max(0, min(255, Int(v))))
        }

        return RgbImage(width: meanImg.width, height: meanImg.height, raw: out)
    }

    private static func stackImagesSigmaClipMean(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ metrics: [FrameMetrics],
        _ sigmaScoreK: Float
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count || images.count != metrics.count {
            return nil
        }

        let n = Float(metrics.count)
        let mu = metrics.reduce(Float(0)) { $0 + $1.score } / n
        let variance = metrics.reduce(Float(0)) {
            let d = $1.score - mu
            return $0 + d * d
        } / n
        let sigma = sqrt(variance)

        let selected: [Int]
        if sigma <= 1e-6 {
            selected = Array(0..<metrics.count)
        } else {
            selected = metrics.enumerated().filter { _, m in
                abs(m.score - mu) <= sigmaScoreK * sigma
            }.map { $0.0 }
        }

        if selected.isEmpty {
            return stackImagesAverage(images, transforms)
        }
        return stackImagesAverageOnIndices(images, transforms, selected)
    }

    private static func stackImagesWeighted(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ weights: [Float]
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count || images.count != weights.count {
            return nil
        }

        let width = images[0].width
        let height = images[0].height
        for img in images where img.width != width || img.height != height { return nil }

        let warpMaps = transforms.map { buildWarpMap(width, height, $0) }
        let imageBuffers = images.map { $0.raw }
        let stride = width * 3

        let nPix = width * height
        var outRaw = [UInt8](repeating: 0, count: nPix * 3)

        for idx in 0..<nPix {
            var sum0: Float = 0
            var sum1: Float = 0
            var sum2: Float = 0
            var wsum: Float = 0

            for frameIdx in 0..<imageBuffers.count {
                let ww = weights[frameIdx]
                if ww <= 0 { continue }

                let sample = warpMaps[frameIdx][idx]
                if sample.x0 == invalidWarpX { continue }

                let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)
                sum0 += p0 * ww
                sum1 += p1 * ww
                sum2 += p2 * ww
                wsum += ww
            }

            let base = idx * 3
            if wsum <= 1e-8 {
                outRaw[base] = 0
                outRaw[base + 1] = 0
                outRaw[base + 2] = 0
                continue
            }

            outRaw[base] = UInt8(max(0, min(255, Int(sum0 / wsum))))
            outRaw[base + 1] = UInt8(max(0, min(255, Int(sum1 / wsum))))
            outRaw[base + 2] = UInt8(max(0, min(255, Int(sum2 / wsum))))
        }

        return RgbImage(width: width, height: height, raw: outRaw)
    }

    private static func stackImagesWeightedMean(
        _ images: [RgbImage],
        _ transforms: [SimilarityTransform],
        _ metrics: [FrameMetrics],
        _ beta: Float,
        _ gamma: Float
    ) -> RgbImage? {
        if images.isEmpty || images.count != transforms.count || images.count != metrics.count {
            return nil
        }

        var scores = metrics.map { $0.score }
        scores.sort {
            if $0.isNaN || $1.isNaN { return false }
            return $0 < $1
        }
        let sMed = max(scores[scores.count / 2], 1e-6)
        let bMax = max(metrics.reduce(Float(0)) { max($0, $1.starScore) }, 1e-6)

        let weights = metrics.map { m in
            let termS = 1.0 / (1.0 + beta * abs(m.score - sMed) / sMed)
            let termB = 1.0 + gamma * min(m.starScore / bMax, 1.0)
            return max(0.0, min(4.0, termS * termB))
        }

        return stackImagesWeighted(images, transforms, weights)
    }

    private static func featherMask(_ mask: GrayImage, _ radius: UInt32) -> GrayImage {
        let w = mask.width
        let h = mask.height
        let r = Int(radius)

        if w <= 0 || h <= 0 {
            return GrayImage(width: max(w, 0), height: max(h, 0), luma: [])
        }

        var integral = [UInt32](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var rowSum: UInt32 = 0
            for x in 0..<w {
                rowSum += UInt32(mask.luma[y * w + x])
                integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + rowSum
            }
        }

        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let x0 = max(x - r, 0)
                let y0 = max(y - r, 0)
                let x1 = min(x + r + 1, w)
                let y1 = min(y + r + 1, h)

                let area = UInt32((x1 - x0) * (y1 - y0))
                let i11 = Int64(integral[y1 * (w + 1) + x1])
                let i01 = Int64(integral[y0 * (w + 1) + x1])
                let i10 = Int64(integral[y1 * (w + 1) + x0])
                let i00 = Int64(integral[y0 * (w + 1) + x0])
                let sum = i11 - i01 - i10 + i00
                let avg = sum / Int64(area)

                out[y * w + x] = UInt8(max(0, min(255, avg)))
            }
        }

        return GrayImage(width: w, height: h, luma: out)
    }

    private static func compositeSkyAndGround(
        _ sky: RgbImage,
        _ ground: RgbImage,
        _ groundMask: GrayImage,
        _ groundFeather: UInt32
    ) -> RgbImage? {
        if sky.width != ground.width || sky.height != ground.height ||
            sky.width != groundMask.width || sky.height != groundMask.height {
            return nil
        }

        let soft = groundFeather == 0 ? groundMask : featherMask(groundMask, groundFeather)

        let nPix = sky.width * sky.height
        var out = [UInt8](repeating: 0, count: nPix * 3)
        for i in 0..<nPix {
            let a = Float(soft.luma[i]) / 255.0
            let base = i * 3
            for c in 0..<3 {
                let s = Float(sky.raw[base + c])
                let g = Float(ground.raw[base + c])
                let v = (1.0 - a) * s + a * g
                out[base + c] = UInt8(max(0, min(255, Int(v))))
            }
        }

        return RgbImage(width: sky.width, height: sky.height, raw: out)
    }
}
