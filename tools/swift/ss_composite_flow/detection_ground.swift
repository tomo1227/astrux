#!/usr/bin/env swift
import Accelerate
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct GrayImageF32 {
    let width: Int
    let height: Int
    let pixels: [Float]  // 0...1
}

struct RGBImageF32 {
    let width: Int
    let height: Int
    let rgb: [Float]  // interleaved 0...1
}

struct StarPoint {
    let x: Int
    let y: Int
    let response: Float
}

struct DetectorConfig {
    var sigmaSmall: Float = 1.0
    var sigmaLarge: Float = 2.2
    var threshold: Float = 0.03
    var localStdRadius: Int = 3
    var minSNR: Float = 2.8
    var edgeRatioMax: Float = 8.0
    var prominenceFactor: Float = 0.6
    var minDistance: Float = 4.0
}

struct Options {
    var analysisMaxDimension: Int = 1280
    var extraInputs: [String] = []
}

struct GridFeatures {
    var starDensity: [Float]
    var edgeDensity: [Float]
    var brightness: [Float]
    var textureVariance: [Float]
    var blueScore: [Float]
    var gw: Int
    var gh: Int
}

func usage() {
    let text = """
        Usage:
          ./detection_ground.swift <input-image> <output-mask.png> [options]

        Options:
          --extra-input <path>             Additional image path (repeatable)
          --analysis-max-dimension <int>   Analysis max dimension (default: 1280)
          --help                           Show help

        Output:
          Sky mask PNG (255=sky, 0=ground)
        """
    print(text)
}

func parseArgs() -> (String, String, Options) {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty || args.contains("--help") || args.contains("-h") {
        usage()
        exit(args.isEmpty ? 1 : 0)
    }
    if args.count < 2 {
        usage()
        exit(1)
    }

    let input = args[0]
    let output = args[1]
    var opts = Options()

    var i = 2
    while i < args.count {
        let a = args[i]
        switch a {
        case "--extra-input":
            guard i + 1 < args.count else {
                fputs("Missing value for --extra-input\n", stderr)
                exit(2)
            }
            opts.extraInputs.append(args[i + 1])
            i += 1
        case "--analysis-max-dimension":
            guard i + 1 < args.count else {
                fputs("Missing value for --analysis-max-dimension\n", stderr)
                exit(2)
            }
            opts.analysisMaxDimension = max(256, min(4096, Int(args[i + 1]) ?? 1280))
            i += 1
        default:
            fputs("Unknown argument: \(a)\n", stderr)
            usage()
            exit(2)
        }
        i += 1
    }

    if input.isEmpty || output.isEmpty {
        fputs("Input or output is empty\n", stderr)
        exit(2)
    }

    return (input, output, opts)
}

func loadCGImage(from path: String) -> CGImage? {
    guard let nsImage = NSImage(contentsOfFile: path) else { return nil }
    var rect = CGRect(origin: .zero, size: nsImage.size)
    return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

func toRGBImage(_ cg: CGImage) -> RGBImageF32? {
    let w = cg.width
    let h = cg.height
    if w <= 0 || h <= 0 { return nil }

    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        return nil
    }

    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

    var rgb = [Float](repeating: 0, count: w * h * 3)
    for i in 0..<(w * h) {
        let b = i * 4
        let o = i * 3
        rgb[o + 0] = Float(rgba[b + 0]) / 255.0
        rgb[o + 1] = Float(rgba[b + 1]) / 255.0
        rgb[o + 2] = Float(rgba[b + 2]) / 255.0
    }

    return RGBImageF32(width: w, height: h, rgb: rgb)
}

func toGray(_ rgb: RGBImageF32) -> GrayImageF32 {
    var p = [Float](repeating: 0, count: rgb.width * rgb.height)
    for i in 0..<p.count {
        let b = i * 3
        let r = rgb.rgb[b + 0]
        let g = rgb.rgb[b + 1]
        let bl = rgb.rgb[b + 2]
        p[i] = 0.299 * r + 0.587 * g + 0.114 * bl
    }
    return GrayImageF32(width: rgb.width, height: rgb.height, pixels: p)
}

func resized(_ cg: CGImage, maxDimension: Int) -> CGImage? {
    let w = cg.width
    let h = cg.height
    if w <= maxDimension && h <= maxDimension { return cg }

    let scale = Float(maxDimension) / Float(max(w, h))
    let nw = max(1, Int((Float(w) * scale).rounded()))
    let nh = max(1, Int((Float(h) * scale).rounded()))

    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
            data: nil,
            width: nw,
            height: nh,
            bitsPerComponent: 8,
            bytesPerRow: nw * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        return nil
    }

    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
    return ctx.makeImage()
}

func gaussianKernel1D(_ sigma: Float) -> [Float] {
    let s = max(0.5, sigma)
    let radius = max(1, Int(ceil(3.0 * s)))
    let denom = 2.0 * s * s
    var k: [Float] = []
    k.reserveCapacity(radius * 2 + 1)
    var sum: Float = 0
    for i in -radius...radius {
        let v = exp(-(Float(i * i)) / denom)
        k.append(v)
        sum += v
    }
    if sum > 0 {
        var inv = 1.0 / sum
        vDSP_vsmul(k, 1, &inv, &k, 1, vDSP_Length(k.count))
    }
    return k
}

func gaussianBlur(_ src: GrayImageF32, sigma: Float) -> [Float] {
    if sigma <= 0 { return src.pixels }

    let kernel = gaussianKernel1D(sigma)
    let w = src.width
    let h = src.height
    let count = w * h

    var horizontal = [Float](repeating: 0, count: count)
    var output = [Float](repeating: 0, count: count)
    var source = src.pixels

    source.withUnsafeMutableBufferPointer { sbp in
        var srcBuffer = vImage_Buffer(
            data: sbp.baseAddress,
            height: vImagePixelCount(h),
            width: vImagePixelCount(w),
            rowBytes: w * MemoryLayout<Float>.size
        )

        var dstH = horizontal.withUnsafeMutableBufferPointer {
            vImage_Buffer(
                data: $0.baseAddress,
                height: vImagePixelCount(h),
                width: vImagePixelCount(w),
                rowBytes: w * MemoryLayout<Float>.size
            )
        }

        var dstV = output.withUnsafeMutableBufferPointer {
            vImage_Buffer(
                data: $0.baseAddress,
                height: vImagePixelCount(h),
                width: vImagePixelCount(w),
                rowBytes: w * MemoryLayout<Float>.size
            )
        }

        var k = kernel
        _ = vImageConvolve_PlanarF(
            &srcBuffer, &dstH, nil, 0, 0, &k, 1, UInt32(k.count), 0, vImage_Flags(kvImageEdgeExtend))
        _ = vImageConvolve_PlanarF(&dstH, &dstV, nil, 0, 0, &k, UInt32(k.count), 1, 0, vImage_Flags(kvImageEdgeExtend))
    }

    return output
}

func localStdMap(_ data: [Float], width: Int, height: Int, radius: Int) -> [Float] {
    let iw = width + 1
    var integral = [Double](repeating: 0, count: (height + 1) * (width + 1))
    var integralSq = [Double](repeating: 0, count: (height + 1) * (width + 1))

    for y in 0..<height {
        var row = 0.0
        var rowSq = 0.0
        for x in 0..<width {
            let v = Double(data[y * width + x])
            row += v
            rowSq += v * v
            integral[(y + 1) * iw + (x + 1)] = integral[y * iw + (x + 1)] + row
            integralSq[(y + 1) * iw + (x + 1)] = integralSq[y * iw + (x + 1)] + rowSq
        }
    }

    func box(_ ii: [Double], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
        let a = ii[y0 * iw + x0]
        let b = ii[y0 * iw + (x1 + 1)]
        let c = ii[(y1 + 1) * iw + x0]
        let d = ii[(y1 + 1) * iw + (x1 + 1)]
        return d - b - c + a
    }

    var out = [Float](repeating: 0, count: data.count)
    let r = max(1, radius)
    for y in 0..<height {
        let y0 = max(0, y - r)
        let y1 = min(height - 1, y + r)
        for x in 0..<width {
            let x0 = max(0, x - r)
            let x1 = min(width - 1, x + r)
            let n = Double((x1 - x0 + 1) * (y1 - y0 + 1))
            let sum = box(integral, x0, y0, x1, y1)
            let sumSq = box(integralSq, x0, y0, x1, y1)
            let mean = sum / n
            out[y * width + x] = Float(max(0.0, sumSq / n - mean * mean).squareRoot())
        }
    }

    return out
}

func detectStars(_ gray: GrayImageF32, cfg: DetectorConfig) -> [StarPoint] {
    let w = gray.width
    let h = gray.height
    if w < 3 || h < 3 { return [] }

    let b1 = gaussianBlur(gray, sigma: cfg.sigmaSmall)
    let b2 = gaussianBlur(gray, sigma: cfg.sigmaLarge)
    var dog = [Float](repeating: 0, count: b1.count)
    vDSP_vsub(b2, 1, b1, 1, &dog, 1, vDSP_Length(dog.count))

    let localStd = localStdMap(dog, width: w, height: h, radius: cfg.localStdRadius)
    let th = max(1e-6, cfg.threshold)

    @inline(__always) func idx(_ x: Int, _ y: Int) -> Int { y * w + x }

    func edgeOk(_ x: Int, _ y: Int) -> Bool {
        let c = dog[idx(x, y)]
        let dxx = dog[idx(x + 1, y)] - 2 * c + dog[idx(x - 1, y)]
        let dyy = dog[idx(x, y + 1)] - 2 * c + dog[idx(x, y - 1)]
        let dxy =
            (dog[idx(x + 1, y + 1)] - dog[idx(x + 1, y - 1)] - dog[idx(x - 1, y + 1)] + dog[idx(x - 1, y - 1)]) * 0.25
        let tr = dxx + dyy
        let det = dxx * dyy - dxy * dxy
        if det <= 1e-12 { return false }
        let score = (tr * tr) / det
        let maxScore = ((cfg.edgeRatioMax + 1) * (cfg.edgeRatioMax + 1)) / cfg.edgeRatioMax
        return score <= maxScore
    }

    func prominence(_ x: Int, _ y: Int) -> Float {
        let c = dog[idx(x, y)]
        var sum: Float = 0
        var n: Float = 0
        for oy in -1...1 {
            for ox in -1...1 where !(ox == 0 && oy == 0) {
                sum += dog[idx(x + ox, y + oy)]
                n += 1
            }
        }
        if n <= 0 { return 0 }
        return c - sum / n
    }

    var cand: [StarPoint] = []
    cand.reserveCapacity((w * h) / 64)

    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let i = idx(x, y)
            let v = dog[i]
            if v < th { continue }
            if v / (localStd[i] + 1e-6) < cfg.minSNR { continue }
            if !edgeOk(x, y) { continue }
            if prominence(x, y) < th * cfg.prominenceFactor { continue }

            var localMax = true
            for oy in -1...1 {
                for ox in -1...1 where !(ox == 0 && oy == 0) {
                    if dog[idx(x + ox, y + oy)] >= v {
                        localMax = false
                        break
                    }
                }
                if !localMax { break }
            }
            if !localMax { continue }

            cand.append(StarPoint(x: x, y: y, response: v))
        }
    }

    cand.sort { $0.response > $1.response }
    let minD2 = cfg.minDistance * cfg.minDistance
    var out: [StarPoint] = []
    out.reserveCapacity(cand.count)

    outer: for c in cand {
        for s in out {
            let dx = Float(c.x - s.x)
            let dy = Float(c.y - s.y)
            if dx * dx + dy * dy <= minD2 {
                continue outer
            }
        }
        out.append(c)
    }

    return out
}

@inline(__always)
func gidx(_ gw: Int, _ x: Int, _ y: Int) -> Int { y * gw + x }

func percentile(_ data: [Float], _ p: Float) -> Float {
    if data.isEmpty { return 0 }
    var v = data
    v.sort()
    let clamped = max(0, min(1, p))
    let i = Int(round((Float(v.count) - 1) * clamped))
    return v[max(0, min(v.count - 1, i))]
}

func normalizeMinMax(_ data: [Float]) -> [Float] {
    if data.isEmpty { return [] }
    guard let mn = data.min(), let mx = data.max() else { return data }
    let span = max(1e-6, mx - mn)
    return data.map { ($0 - mn) / span }
}

func normalizeRobust(_ data: [Float], lo: Float, hi: Float) -> [Float] {
    if data.isEmpty { return [] }
    let a = percentile(data, lo)
    let b = max(a + 1e-6, percentile(data, hi))
    return data.map { min(1, max(0, ($0 - a) / (b - a))) }
}

func gaussianBlurGridInPlace(_ data: inout [Float], gw: Int, gh: Int, sigma: Float) {
    if data.isEmpty || sigma <= 0 { return }
    let k = gaussianKernel1D(sigma)
    let r = k.count / 2
    var tmp = [Float](repeating: 0, count: data.count)

    for y in 0..<gh {
        for x in 0..<gw {
            var s: Float = 0
            for i in 0..<k.count {
                let dx = i - r
                let sx = max(0, min(gw - 1, x + dx))
                s += data[gidx(gw, sx, y)] * k[i]
            }
            tmp[gidx(gw, x, y)] = s
        }
    }

    for y in 0..<gh {
        for x in 0..<gw {
            var s: Float = 0
            for i in 0..<k.count {
                let dy = i - r
                let sy = max(0, min(gh - 1, y + dy))
                s += tmp[gidx(gw, x, sy)] * k[i]
            }
            data[gidx(gw, x, y)] = s
        }
    }
}

func computeGridFeatures(_ rgb: RGBImageF32, _ gray: GrayImageF32, stars: [StarPoint], cell: Int) -> GridFeatures {
    let w = rgb.width
    let h = rgb.height
    let gw = (w + cell - 1) / cell
    let gh = (h + cell - 1) / cell
    let n = gw * gh

    var starDensity = [Float](repeating: 0, count: n)
    var edgeSum = [Float](repeating: 0, count: n)
    var edgeCount = [Float](repeating: 0, count: n)
    var lumSum = [Float](repeating: 0, count: n)
    var lumSqSum = [Float](repeating: 0, count: n)
    var lumCount = [Float](repeating: 0, count: n)
    var blueSum = [Float](repeating: 0, count: n)

    if !stars.isEmpty {
        var weights = stars.map { max(0, $0.response) }
        let p95 = max(1e-6, percentile(weights, 0.95))
        for i in 0..<weights.count {
            weights[i] = min(2, max(0, weights[i] / p95))
        }

        for (s, wv) in zip(stars, weights) {
            let cx = min(gw - 1, max(0, s.x / cell))
            let cy = min(gh - 1, max(0, s.y / cell))
            starDensity[gidx(gw, cx, cy)] += 0.40 + 0.60 * wv
        }
    }

    for y in 0..<h {
        let cy = min(gh - 1, y / cell)
        for x in 0..<w {
            let cx = min(gw - 1, x / cell)
            let gi = gidx(gw, cx, cy)
            let pi = y * w + x
            let base = pi * 3
            let r = rgb.rgb[base + 0]
            let g = rgb.rgb[base + 1]
            let b = rgb.rgb[base + 2]
            let l = gray.pixels[pi]

            lumSum[gi] += l
            lumSqSum[gi] += l * l
            lumCount[gi] += 1
            blueSum[gi] += max(0, b - max(r, g))
        }
    }

    if w >= 3 && h >= 3 {
        for y in 1..<(h - 1) {
            let cy = min(gh - 1, y / cell)
            for x in 1..<(w - 1) {
                let cx = min(gw - 1, x / cell)
                let gi = gidx(gw, cx, cy)
                let p: (Int, Int) -> Float = { xx, yy in gray.pixels[yy * w + xx] }

                let gx =
                    -p(x - 1, y - 1) + p(x + 1, y - 1) - 2 * p(x - 1, y) + 2 * p(x + 1, y) - p(x - 1, y + 1)
                    + p(x + 1, y + 1)
                let gy =
                    -p(x - 1, y - 1) - 2 * p(x, y - 1) - p(x + 1, y - 1) + p(x - 1, y + 1) + 2 * p(x, y + 1)
                    + p(x + 1, y + 1)
                let mag = min(1, (abs(gx) + abs(gy)) / 8.0)
                edgeSum[gi] += mag
                edgeCount[gi] += 1
            }
        }
    }

    var edgeDensity = [Float](repeating: 0, count: n)
    var brightness = [Float](repeating: 0, count: n)
    var textureVariance = [Float](repeating: 0, count: n)
    var blueScore = [Float](repeating: 0, count: n)

    for i in 0..<n {
        if edgeCount[i] > 0 {
            edgeDensity[i] = edgeSum[i] / edgeCount[i]
        }
        if lumCount[i] > 0 {
            let mean = lumSum[i] / lumCount[i]
            let variance = max(0, lumSqSum[i] / lumCount[i] - mean * mean)
            brightness[i] = mean
            textureVariance[i] = sqrt(variance)
            blueScore[i] = blueSum[i] / lumCount[i]
        }
    }

    gaussianBlurGridInPlace(&starDensity, gw: gw, gh: gh, sigma: 1.0)
    gaussianBlurGridInPlace(&edgeDensity, gw: gw, gh: gh, sigma: 1.0)
    gaussianBlurGridInPlace(&textureVariance, gw: gw, gh: gh, sigma: 0.7)
    gaussianBlurGridInPlace(&blueScore, gw: gw, gh: gh, sigma: 0.7)

    return GridFeatures(
        starDensity: starDensity,
        edgeDensity: edgeDensity,
        brightness: brightness,
        textureVariance: textureVariance,
        blueScore: blueScore,
        gw: gw,
        gh: gh
    )
}

func scoreFromFeatures(
    starDensity: [Float],
    edgeDensity: [Float],
    edgeTemporalStd: [Float]?,
    starConsensus: [Float]?,
    brightness: [Float],
    textureVariance: [Float],
    blueScore: [Float]
) -> [Float] {
    let n = starDensity.count
    let starN = normalizeRobust(starDensity, lo: 0.05, hi: 0.95)
    let edgeN = normalizeRobust(edgeDensity, lo: 0.05, hi: 0.95)
    let texN = normalizeRobust(textureVariance, lo: 0.05, hi: 0.95)
    let blueN = normalizeRobust(blueScore, lo: 0.05, hi: 0.95)

    var brightPenalty = [Float](repeating: 0, count: n)
    for i in 0..<n {
        brightPenalty[i] = min(1, max(0, (brightness[i] - 0.82) / 0.18))
    }

    var staticGround = [Float](repeating: 0, count: n)
    if let stdMap = edgeTemporalStd {
        let stdN = normalizeRobust(stdMap, lo: 0.05, hi: 0.95)
        for i in 0..<n {
            staticGround[i] = min(1, max(0, edgeN[i] * (1 - stdN[i])))
        }
    }

    var consensusN = [Float](repeating: 0, count: n)
    if let c = starConsensus {
        consensusN = normalizeRobust(c, lo: 0.05, hi: 0.95)
    }

    var score = [Float](repeating: 0, count: n)
    for i in 0..<n {
        score[i] =
            1.25 * starN[i]
            + 0.25 * blueN[i]
            + 0.85 * consensusN[i]
            - 1.05 * edgeN[i]
            - 0.40 * texN[i]
            - 0.25 * brightPenalty[i]
            - 0.45 * staticGround[i]
    }
    return normalizeMinMax(score)
}

func borderIndices(_ w: Int, _ h: Int) -> [Int] {
    if w <= 0 || h <= 0 { return [] }
    var out: [Int] = []
    out.reserveCapacity(2 * (w + h))
    for x in 0..<w {
        out.append(x)
        if h > 1 { out.append((h - 1) * w + x) }
    }
    if h > 2 {
        for y in 1..<(h - 1) {
            out.append(y * w)
            if w > 1 { out.append(y * w + (w - 1)) }
        }
    }
    return out
}

func segmentSkyFloodFill(_ score: [Float], gw: Int, gh: Int) -> [UInt8] {
    let n = gw * gh
    if n == 0 { return [] }
    let border = borderIndices(gw, gh)
    let borderScores = border.map { score[$0] }

    let high = percentile(borderScores, 0.72)
    let low = min(percentile(score, 0.50), high - 0.02)

    var seeds = border.filter { score[$0] >= high }
    if seeds.isEmpty, let best = border.max(by: { score[$0] < score[$1] }) {
        seeds = [best]
    }

    var out = [UInt8](repeating: 0, count: n)
    var visited = [Bool](repeating: false, count: n)
    var q: [Int] = []
    q.reserveCapacity(n)
    var qi = 0

    for s in seeds {
        visited[s] = true
        q.append(s)
    }

    while qi < q.count {
        let idx = q[qi]
        qi += 1

        if score[idx] < low { continue }
        out[idx] = 1

        let x = idx % gw
        let y = idx / gw

        if x > 0 {
            let ni = idx - 1
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if x + 1 < gw {
            let ni = idx + 1
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if y > 0 {
            let ni = idx - gw
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if y + 1 < gh {
            let ni = idx + gw
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
    }

    return out
}

func majorityFilter(_ mask: inout [UInt8], w: Int, h: Int, passes: Int) {
    if w < 3 || h < 3 || mask.isEmpty { return }
    var cur = mask
    var next = cur

    for _ in 0..<max(1, passes) {
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                var on = 0
                for yy in (y - 1)...(y + 1) {
                    for xx in (x - 1)...(x + 1) {
                        on += Int(cur[yy * w + xx])
                    }
                }
                next[y * w + x] = on >= 5 ? 1 : 0
            }
        }
        cur = next
    }

    mask = cur
}

func keepLargestComponent(_ mask: inout [UInt8], w: Int, h: Int) {
    if mask.isEmpty { return }
    var visited = [Bool](repeating: false, count: mask.count)
    var best: [Int] = []

    for start in 0..<mask.count {
        if mask[start] == 0 || visited[start] { continue }

        var comp: [Int] = []
        var q: [Int] = [start]
        var qi = 0
        visited[start] = true

        while qi < q.count {
            let idx = q[qi]
            qi += 1
            comp.append(idx)

            let x = idx % w
            let y = idx / w

            if x > 0 {
                let ni = idx - 1
                if mask[ni] == 1 && !visited[ni] {
                    visited[ni] = true
                    q.append(ni)
                }
            }
            if x + 1 < w {
                let ni = idx + 1
                if mask[ni] == 1 && !visited[ni] {
                    visited[ni] = true
                    q.append(ni)
                }
            }
            if y > 0 {
                let ni = idx - w
                if mask[ni] == 1 && !visited[ni] {
                    visited[ni] = true
                    q.append(ni)
                }
            }
            if y + 1 < h {
                let ni = idx + w
                if mask[ni] == 1 && !visited[ni] {
                    visited[ni] = true
                    q.append(ni)
                }
            }
        }

        if comp.count > best.count {
            best = comp
        }
    }

    if best.isEmpty { return }
    var keep = [UInt8](repeating: 0, count: mask.count)
    for i in best { keep[i] = 1 }
    mask = keep
}

func interpolateGrid(_ grid: [Float], gw: Int, gh: Int, gx: Float, gy: Float) -> Float {
    if gw == 0 || gh == 0 { return 0 }

    let x0 = max(0, min(gw - 1, Int(floor(gx))))
    let y0 = max(0, min(gh - 1, Int(floor(gy))))
    let x1 = min(gw - 1, x0 + 1)
    let y1 = min(gh - 1, y0 + 1)

    let fx = min(1, max(0, gx - Float(x0)))
    let fy = min(1, max(0, gy - Float(y0)))

    let v00 = grid[gidx(gw, x0, y0)]
    let v10 = grid[gidx(gw, x1, y0)]
    let v01 = grid[gidx(gw, x0, y1)]
    let v11 = grid[gidx(gw, x1, y1)]

    let v0 = v00 * (1 - fx) + v10 * fx
    let v1 = v01 * (1 - fx) + v11 * fx
    return v0 * (1 - fy) + v1 * fy
}

func otsuThreshold01(_ values: [Float]) -> Float {
    if values.isEmpty { return 0.5 }
    var hist = [UInt32](repeating: 0, count: 256)
    for v in values {
        let i = max(0, min(255, Int(round(v * 255))))
        hist[i] += 1
    }

    let total = Float(values.count)
    var sum: Float = 0
    for i in 0..<256 { sum += Float(i) * Float(hist[i]) }

    var sumB: Float = 0
    var wB: Float = 0
    var bestVar: Float = -1
    var bestT: Int = 127

    for t in 0..<256 {
        wB += Float(hist[t])
        if wB <= 0 { continue }
        let wF = total - wB
        if wF <= 0 { break }

        sumB += Float(t) * Float(hist[t])
        let mB = sumB / wB
        let mF = (sum - sumB) / wF
        let between = wB * wF * (mB - mF) * (mB - mF)
        if between > bestVar {
            bestVar = between
            bestT = t
        }
    }

    return Float(bestT) / 255.0
}

func renderGridMask(_ gridMask: [UInt8], gw: Int, gh: Int, w: Int, h: Int, cell: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
        let cy = min(gh - 1, y / max(1, cell))
        for x in 0..<w {
            let cx = min(gw - 1, x / max(1, cell))
            out[y * w + x] = gridMask[gidx(gw, cx, cy)] > 0 ? 255 : 0
        }
    }
    return out
}

func refineMask(
    rgb: RGBImageF32,
    gray: GrayImageF32,
    gridScore: [Float],
    gw: Int,
    gh: Int,
    cell: Int
) -> [UInt8] {
    let base = segmentSkyFloodFill(gridScore, gw: gw, gh: gh)
    let w = rgb.width
    let h = rgb.height
    if w == 0 || h == 0 { return [] }

    var score = [Float](repeating: 0, count: w * h)
    let cellF = Float(max(1, cell))

    for y in 0..<h {
        for x in 0..<w {
            let i = y * w + x
            let prior = interpolateGrid(gridScore, gw: gw, gh: gh, gx: Float(x) / cellF, gy: Float(y) / cellF)

            let l = gray.pixels[i]
            let b = i * 3
            let r = rgb.rgb[b + 0]
            let g = rgb.rgb[b + 1]
            let bl = rgb.rgb[b + 2]
            let blue = min(1, max(0, bl - max(r, g)))

            let xr = min(w - 1, x + 1)
            let yd = min(h - 1, y + 1)
            let edgeX = abs(gray.pixels[y * w + xr] - gray.pixels[i])
            let edgeY = abs(gray.pixels[yd * w + x] - gray.pixels[i])
            let edge = min(1, edgeX + edgeY)

            let brightPenalty = min(1, max(0, (l - 0.86) / 0.14))
            score[i] = 0.72 * prior + 0.24 * blue - 0.30 * edge - 0.16 * brightPenalty
        }
    }

    score = normalizeMinMax(score)
    let border = borderIndices(w, h)
    let borderScores = border.map { score[$0] }
    let otsu = min(0.80, max(0.30, otsuThreshold01(score)))
    let high = min(0.90, max(0.35, max(otsu, percentile(borderScores, 0.62) + 0.03)))
    let low = max(0.20, min(high - 0.02, otsu - 0.08))

    var mask = [UInt8](repeating: 0, count: w * h)
    var visited = [Bool](repeating: false, count: w * h)
    var q: [Int] = []
    q.reserveCapacity(w * h)
    var qi = 0

    for i in border where score[i] >= high {
        visited[i] = true
        q.append(i)
    }

    if q.isEmpty {
        return renderGridMask(base, gw: gw, gh: gh, w: w, h: h, cell: cell)
    }

    while qi < q.count {
        let idx = q[qi]
        qi += 1

        if score[idx] < low { continue }
        mask[idx] = 1

        let x = idx % w
        let y = idx / w

        if x > 0 {
            let ni = idx - 1
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if x + 1 < w {
            let ni = idx + 1
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if y > 0 {
            let ni = idx - w
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
        if y + 1 < h {
            let ni = idx + w
            if !visited[ni] {
                visited[ni] = true
                q.append(ni)
            }
        }
    }

    majorityFilter(&mask, w: w, h: h, passes: 1)
    keepLargestComponent(&mask, w: w, h: h)
    return mask.map { $0 > 0 ? 255 : 0 }
}

func chooseGridCellSize(_ w: Int, _ h: Int) -> Int {
    let longest = max(w, h)
    let target = 48
    return min(56, max(24, longest / target))
}

func detectSkyMaskMulti(_ images: [RGBImageF32]) -> [UInt8] {
    if images.isEmpty { return [] }

    let cfg = DetectorConfig()
    let w = images[0].width
    let h = images[0].height
    let cell = chooseGridCellSize(w, h)
    let gw = (w + cell - 1) / cell
    let gh = (h + cell - 1) / cell
    let n = gw * gh

    var starAcc = [Float](repeating: 0, count: n)
    var edgeAcc = [Float](repeating: 0, count: n)
    var edgeSqAcc = [Float](repeating: 0, count: n)
    var brightAcc = [Float](repeating: 0, count: n)
    var texAcc = [Float](repeating: 0, count: n)
    var blueAcc = [Float](repeating: 0, count: n)
    var consensusAcc = [Float](repeating: 0, count: n)

    var firstGray: GrayImageF32?

    for rgb in images {
        let gray = toGray(rgb)
        if firstGray == nil { firstGray = gray }
        let stars = detectStars(gray, cfg: cfg)

        var starHit = [UInt8](repeating: 0, count: n)
        for s in stars {
            let cx = min(gw - 1, max(0, s.x / cell))
            let cy = min(gh - 1, max(0, s.y / cell))
            starHit[gidx(gw, cx, cy)] = 1
        }

        let f = computeGridFeatures(rgb, gray, stars: stars, cell: cell)
        for i in 0..<n {
            starAcc[i] += f.starDensity[i]
            edgeAcc[i] += f.edgeDensity[i]
            edgeSqAcc[i] += f.edgeDensity[i] * f.edgeDensity[i]
            brightAcc[i] += f.brightness[i]
            texAcc[i] += f.textureVariance[i]
            blueAcc[i] += f.blueScore[i]
            consensusAcc[i] += Float(starHit[i])
        }
    }

    let k = Float(images.count)
    var starDensity = [Float](repeating: 0, count: n)
    var edgeDensity = [Float](repeating: 0, count: n)
    var edgeStd = [Float](repeating: 0, count: n)
    var bright = [Float](repeating: 0, count: n)
    var tex = [Float](repeating: 0, count: n)
    var blue = [Float](repeating: 0, count: n)
    var consensus = [Float](repeating: 0, count: n)

    for i in 0..<n {
        starDensity[i] = starAcc[i] / k
        edgeDensity[i] = edgeAcc[i] / k
        let varEdge = edgeSqAcc[i] / k - edgeDensity[i] * edgeDensity[i]
        edgeStd[i] = sqrt(max(0, varEdge))
        bright[i] = brightAcc[i] / k
        tex[i] = texAcc[i] / k
        blue[i] = blueAcc[i] / k
        consensus[i] = consensusAcc[i] / k
    }

    let gridScore = scoreFromFeatures(
        starDensity: starDensity,
        edgeDensity: edgeDensity,
        edgeTemporalStd: images.count > 1 ? edgeStd : nil,
        starConsensus: images.count > 1 ? consensus : nil,
        brightness: bright,
        textureVariance: tex,
        blueScore: blue
    )

    guard let gray0 = firstGray else { return [] }
    return refineMask(rgb: images[0], gray: gray0, gridScore: gridScore, gw: gw, gh: gh, cell: cell)
}

func resizeMaskNearest(_ mask: [UInt8], fromW: Int, fromH: Int, toW: Int, toH: Int) -> [UInt8] {
    if fromW == toW && fromH == toH { return mask }
    var out = [UInt8](repeating: 0, count: toW * toH)
    for y in 0..<toH {
        let sy = min(fromH - 1, Int(round(Float(y) * Float(fromH - 1) / Float(max(1, toH - 1)))))
        for x in 0..<toW {
            let sx = min(fromW - 1, Int(round(Float(x) * Float(fromW - 1) / Float(max(1, toW - 1)))))
            out[y * toW + x] = mask[sy * fromW + sx]
        }
    }
    return out
}

func saveMaskPNG(_ mask: [UInt8], width: Int, height: Int, path: String) -> Bool {
    guard let cs = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
        let provider = CGDataProvider(data: Data(mask) as CFData),
        let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    else {
        return false
    }

    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return false
    }
    CGImageDestinationAddImage(dest, cg, nil)
    return CGImageDestinationFinalize(dest)
}

func main() {
    let (inputPath, outputPath, opts) = parseArgs()

    var paths = [inputPath]
    paths.append(contentsOf: opts.extraInputs)

    var originalWH: (Int, Int)?
    var analysisImages: [RGBImageF32] = []

    for p in paths {
        guard let cg = loadCGImage(from: p) else {
            fputs("Failed to load image: \(p)\n", stderr)
            exit(2)
        }

        if originalWH == nil {
            originalWH = (cg.width, cg.height)
        }

        let analysisCG = resized(cg, maxDimension: opts.analysisMaxDimension) ?? cg
        guard let rgb = toRGBImage(analysisCG) else {
            fputs("Failed to convert image: \(p)\n", stderr)
            exit(3)
        }
        analysisImages.append(rgb)
    }

    guard let (ow, oh) = originalWH, let first = analysisImages.first else {
        fputs("No valid images\n", stderr)
        exit(4)
    }

    let maskSmall = detectSkyMaskMulti(analysisImages)
    if maskSmall.isEmpty {
        fputs("Failed to generate mask\n", stderr)
        exit(5)
    }

    let maskOut = resizeMaskNearest(maskSmall, fromW: first.width, fromH: first.height, toW: ow, toH: oh)
    if !saveMaskPNG(maskOut, width: ow, height: oh, path: outputPath) {
        fputs("Failed to save mask: \(outputPath)\n", stderr)
        exit(6)
    }

    print("Saved sky mask to \(outputPath)")
}

main()
