#!/usr/bin/env swift
import Accelerate
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct GrayImage {
    let width: Int
    let height: Int
    let pixels: [Float]  // 0...1

    @inline(__always)
    func index(_ x: Int, _ y: Int) -> Int {
        y * width + x
    }
}

struct StarPoint {
    let x: Float
    let y: Float
    let brightness: Float
}

struct DetectorConfig {
    var sigmaSmall: Float
    var sigmaLarge: Float
    var absoluteThreshold: Float
    var localStdRadius: Int
    var minSNR: Float
    var edgeRatioMax: Float
    var prominenceFactor: Float
    var minDistance: Float
    var bottomExclusionRatio: Float
    var maxCandidateCount: Int
}

func boxSum(_ integral: [Double], stride: Int, x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
    let a = integral[y0 * stride + x0]
    let b = integral[y0 * stride + (x1 + 1)]
    let c = integral[(y1 + 1) * stride + x0]
    let d = integral[(y1 + 1) * stride + (x1 + 1)]
    return d - b - c + a
}

func localStdMap(data: [Float], width: Int, height: Int, radius: Int) -> [Float] {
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

func gaussianKernel1D(sigma: Float) -> [Float] {
    let s = max(0.5, sigma)
    let radius = max(1, Int(ceil(3 * s)))
    let twoSigma2 = 2 * s * s

    var kernel: [Float] = []
    kernel.reserveCapacity(radius * 2 + 1)
    var sum: Float = 0
    for i in -radius...radius {
        let v = exp(-(Float(i * i)) / twoSigma2)
        kernel.append(v)
        sum += v
    }
    if sum > 0 {
        var inv = 1 / sum
        vDSP_vsmul(kernel, 1, &inv, &kernel, 1, vDSP_Length(kernel.count))
    }
    return kernel
}

func gaussianBlur(_ image: GrayImage, sigma: Float) -> [Float] {
    if sigma <= 0 { return image.pixels }

    let kernel = gaussianKernel1D(sigma: sigma)
    let width = image.width
    let height = image.height
    let count = width * height

    var horizontal = [Float](repeating: 0, count: count)
    var output = [Float](repeating: 0, count: count)

    var srcPixels = image.pixels
    srcPixels.withUnsafeMutableBufferPointer { srcBP in
        var src = vImage_Buffer(
            data: srcBP.baseAddress,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.size
        )

        var dstH = horizontal.withUnsafeMutableBufferPointer {
            vImage_Buffer(
                data: $0.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width * MemoryLayout<Float>.size
            )
        }

        var dstV = output.withUnsafeMutableBufferPointer {
            vImage_Buffer(
                data: $0.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width * MemoryLayout<Float>.size
            )
        }

        var k = kernel
        _ = vImageConvolve_PlanarF(
            &src,
            &dstH,
            nil,
            0,
            0,
            &k,
            1,
            UInt32(kernel.count),
            0,
            vImage_Flags(kvImageEdgeExtend)
        )

        _ = vImageConvolve_PlanarF(
            &dstH,
            &dstV,
            nil,
            0,
            0,
            &k,
            UInt32(kernel.count),
            1,
            0,
            vImage_Flags(kvImageEdgeExtend)
        )
    }

    return output
}

func subtractRaw(_ a: [Float], _ b: [Float]) -> [Float] {
    var out = [Float](repeating: 0, count: a.count)
    vDSP_vsub(b, 1, a, 1, &out, 1, vDSP_Length(a.count))
    return out
}

func passesEdgeRejection(dog: [Float], width: Int, x: Int, y: Int, ratioMax: Float) -> Bool {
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

func localProminence(dog: [Float], width: Int, x: Int, y: Int) -> Float {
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
    if count <= 0 { return 0 }
    return center - (sum / count)
}

func nonMaximumSuppression(stars: [StarPoint], minDistance: Float) -> [StarPoint] {
    let minD2 = max(0.5, minDistance) * max(0.5, minDistance)
    var selected: [StarPoint] = []
    selected.reserveCapacity(2048)

    candidateLoop: for c in stars {
        for s in selected {
            let dx = c.x - s.x
            let dy = c.y - s.y
            if dx * dx + dy * dy <= minD2 {
                continue candidateLoop
            }
        }
        selected.append(c)
    }

    return selected
}

func detectStarsRustLike(in image: GrayImage, config: DetectorConfig) -> [StarPoint] {
    let width = image.width
    let height = image.height
    if width < 3 || height < 3 { return [] }

    let blurredSmall = gaussianBlur(image, sigma: config.sigmaSmall)
    let blurredLarge = gaussianBlur(image, sigma: config.sigmaLarge)
    let dog = subtractRaw(blurredSmall, blurredLarge)
    let localStd = localStdMap(data: dog, width: width, height: height, radius: max(config.localStdRadius, 1))
    let threshold = max(1e-6, config.absoluteThreshold)

    var candidates: [StarPoint] = []
    candidates.reserveCapacity((width * height) / 64)

    for y in 1..<(height - 1) {
        for x in 1..<(width - 1) {
            let idx = y * width + x
            let value = dog[idx]
            if value < threshold { continue }
            let snr = value / (localStd[idx] + 1e-6)
            if snr < config.minSNR { continue }
            if !passesEdgeRejection(dog: dog, width: width, x: x, y: y, ratioMax: config.edgeRatioMax) { continue }
            if localProminence(dog: dog, width: width, x: x, y: y) < threshold * config.prominenceFactor { continue }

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

            candidates.append(StarPoint(x: Float(x), y: Float(y), brightness: value))
        }
    }

    let sorted = candidates.sorted { $0.brightness > $1.brightness }
    if config.maxCandidateCount > 0 {
        return nonMaximumSuppression(
            stars: Array(sorted.prefix(max(config.maxCandidateCount, 2000))),
            minDistance: config.minDistance
        )
    }
    return nonMaximumSuppression(stars: sorted, minDistance: config.minDistance)
}

func makeGrayImage(from cgImage: CGImage, detectMaxSide: CGFloat) -> (GrayImage, CGFloat)? {
    let width = cgImage.width
    let height = cgImage.height
    if width <= 0 || height <= 0 { return nil }

    let maxSide = CGFloat(max(width, height))
    let downScale: CGFloat = maxSide > detectMaxSide ? (detectMaxSide / maxSide) : 1
    let dw = max(1, Int((CGFloat(width) * downScale).rounded()))
    let dh = max(1, Int((CGFloat(height) * downScale).rounded()))

    var rgba = [UInt8](repeating: 0, count: dw * dh * 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
            data: &rgba,
            width: dw,
            height: dh,
            bitsPerComponent: 8,
            bytesPerRow: dw * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        return nil
    }

    ctx.interpolationQuality = .high
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dw, height: dh))

    let count = dw * dh
    var gray = [Float](repeating: 0, count: count)
    for i in 0..<count {
        let base = i * 4
        let r = Float(rgba[base]) / 255
        let g = Float(rgba[base + 1]) / 255
        let b = Float(rgba[base + 2]) / 255
        // Rust image crate の to_luma8() に近い BT.601 係数。
        gray[i] = 0.299 * r + 0.587 * g + 0.114 * b
    }

    return (GrayImage(width: dw, height: dh, pixels: gray), downScale)
}

func drawStars(on cgImage: CGImage, stars: [StarPoint], detectScale: CGFloat, radius: Int = 2) -> CGImage? {
    let width = cgImage.width
    let height = cgImage.height

    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        return nil
    }

    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    let invScale = 1.0 / max(detectScale, 1e-6)

    for s in stars {
        let cx = Int((CGFloat(s.x) * invScale).rounded())
        let cy = Int((CGFloat(s.y) * invScale).rounded())

        for d in -radius...radius {
            let x = cx + d
            if x >= 0, x < width, cy >= 0, cy < height {
                let idx = (cy * width + x) * 4
                rgba[idx + 0] = 255
                rgba[idx + 1] = 255
                rgba[idx + 2] = 0
                rgba[idx + 3] = 255
            }

            let y = cy + d
            if cx >= 0, cx < width, y >= 0, y < height {
                let idx = (y * width + cx) * 4
                rgba[idx + 0] = 255
                rgba[idx + 1] = 255
                rgba[idx + 2] = 0
                rgba[idx + 3] = 255
            }
        }
    }

    return ctx.makeImage()
}

func saveJPG(_ image: CGImage, to url: URL, quality: CGFloat = 0.95) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return false
    }
    let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, image, options as CFDictionary)
    return CGImageDestinationFinalize(dest)
}

func loadCGImage(from path: String) -> CGImage? {
    guard let nsImage = NSImage(contentsOfFile: path) else { return nil }
    var rect = CGRect(origin: .zero, size: nsImage.size)
    return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

let args = CommandLine.arguments
if args.count < 3 {
    fputs("Usage: swift_star_detect.swift <input.jpg> <output.jpg> [max-dimension]\n", stderr)
    exit(1)
}

let inputPath = args[1]
let outputPath = args[2]
let maxDimension = max(512, min(4096, Int((args.count >= 4 ? Int(args[3]) : 1536) ?? 1536)))

let config = DetectorConfig(
    sigmaSmall: 1.0,
    sigmaLarge: 2.2,
    absoluteThreshold: 0.03,
    localStdRadius: 3,
    minSNR: 2.8,
    edgeRatioMax: 8.0,
    prominenceFactor: 0.6,
    minDistance: 4.0,
    bottomExclusionRatio: 0,
    maxCandidateCount: 0
)

guard let cg = loadCGImage(from: inputPath) else {
    fputs("Failed to load input image: \(inputPath)\n", stderr)
    exit(2)
}

guard let (gray, scale) = makeGrayImage(from: cg, detectMaxSide: CGFloat(maxDimension)) else {
    fputs("Failed to build grayscale image\n", stderr)
    exit(3)
}

let stars = detectStarsRustLike(in: gray, config: config)
print("Detected \(stars.count) stars for \((inputPath as NSString).lastPathComponent)")

guard let rendered = drawStars(on: cg, stars: stars, detectScale: scale) else {
    fputs("Failed to render output image\n", stderr)
    exit(4)
}

let outURL = URL(fileURLWithPath: outputPath)
try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
if !saveJPG(rendered, to: outURL) {
    fputs("Failed to save output image: \(outputPath)\n", stderr)
    exit(5)
}

print("Saved output to \(outputPath)")
