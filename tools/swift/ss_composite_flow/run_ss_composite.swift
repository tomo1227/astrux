#!/usr/bin/env swift

import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Config {
    var inputDir = "testdata"
    var outputPath = "tmp/stacked-composite.jpg"
    var maxDimension = 1536
    var maxImages = 5
    var saveGroundMask = "tmp/ground-mask.png"
    var groundFeather = 5
    var dryRun = false
}

func usage() {
    let text = """
    Usage:
      swift run_ss_composite.swift [options]

    Options:
      --input-dir <path>           Input directory (default: testdata)
      --output <path>              Output image path (default: tmp/stacked-composite.jpg)
      --max-dimension <int>        Max dimension (default: 1536)
      --max-images <int>           Max images (default: 5)
      --save-ground-mask <path>    Ground mask output (default: tmp/ground-mask.png)
            --ground-feather <int>       Feather radius (default: 5)
      --dry-run                    Print commands without running
      --help                       Show this help

        Swift-only flow:
            1) detection_ground.swift で空マスク生成
            2) 空: max stack / 地上: mean stack
            3) マスク合成して出力
    """
    print(text)
}

func parseArgs() -> Config {
    var cfg = Config()
    let args = CommandLine.arguments.dropFirst()
    var i = 0
    let arr = Array(args)

    func nextValue(_ name: String) -> String {
        let idx = i + 1
        guard idx < arr.count else {
            fputs("Missing value for \(name)\n", stderr)
            exit(2)
        }
        return arr[idx]
    }

    while i < arr.count {
        let a = arr[i]
        switch a {
        case "--input-dir":
            cfg.inputDir = nextValue(a)
            i += 1
        case "--output":
            cfg.outputPath = nextValue(a)
            i += 1
        case "--max-dimension":
            cfg.maxDimension = max(256, min(4096, Int(nextValue(a)) ?? 1536))
            i += 1
        case "--max-images":
            cfg.maxImages = max(2, Int(nextValue(a)) ?? 5)
            i += 1
        case "--save-ground-mask":
            cfg.saveGroundMask = nextValue(a)
            i += 1
        case "--ground-feather":
            cfg.groundFeather = max(0, Int(nextValue(a)) ?? 5)
            i += 1
        case "--dry-run":
            cfg.dryRun = true
        case "--help", "-h":
            usage()
            exit(0)
        default:
            fputs("Unknown argument: \(a)\n", stderr)
            usage()
            exit(2)
        }
        i += 1
    }

    return cfg
}

@discardableResult
func run(_ launchPath: String, _ arguments: [String], dryRun: Bool = false) -> Int32 {
    let cmd = ([launchPath] + arguments).joined(separator: " ")
    print("$ \(cmd)")

    if dryRun {
        return 0
    }

    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = arguments
    p.standardOutput = FileHandle.standardOutput
    p.standardError = FileHandle.standardError

    do {
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    } catch {
        fputs("Failed to run command: \(cmd)\n", stderr)
        fputs("Error: \(error)\n", stderr)
        return 1
    }
}

func ensureDirectory(_ path: String, dryRun: Bool) {
    if dryRun {
        print("[dry-run] ensure directory: \(path)")
        return
    }

    let fm = FileManager.default
    if !fm.fileExists(atPath: path) {
        do {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create directory \(path): \(error)\n", stderr)
            exit(1)
        }
    }
}

func listImagePaths(in dir: String, maxImages: Int) -> [String] {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
    let exts = Set(["jpg", "jpeg", "png"])
    var out = items
        .filter { name in
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            return exts.contains(ext)
        }
        .map { "\(dir)/\($0)" }
    out.sort()
    if out.count > maxImages {
        out = Array(out.prefix(maxImages))
    }
    return out
}

func loadCGImage(_ path: String) -> CGImage? {
    guard let ns = NSImage(contentsOfFile: path) else { return nil }
    var rect = CGRect(origin: .zero, size: ns.size)
    return ns.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

func toRGBA8(_ cg: CGImage) -> (Int, Int, [UInt8])? {
    let w = cg.width
    let h = cg.height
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
          ) else {
        return nil
    }

    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, rgba)
}

func loadGrayMask(_ path: String, width: Int, height: Int) -> [UInt8]? {
    guard let cg = loadCGImage(path), cg.width == width, cg.height == height else {
        return nil
    }

    var gray = [UInt8](repeating: 0, count: width * height)
    guard let cs = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
          let ctx = CGContext(
            data: &gray,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
          ) else {
        return nil
    }

    ctx.interpolationQuality = .none
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    return gray
}

func featherMask(_ mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
    if radius <= 0 { return mask }
    var out = [UInt8](repeating: 0, count: mask.count)
    let r = radius
    for y in 0..<height {
        for x in 0..<width {
            var sum = 0
            var n = 0
            let y0 = max(0, y - r)
            let y1 = min(height - 1, y + r)
            let x0 = max(0, x - r)
            let x1 = min(width - 1, x + r)
            for yy in y0...y1 {
                for xx in x0...x1 {
                    sum += Int(mask[yy * width + xx])
                    n += 1
                }
            }
            out[y * width + x] = UInt8(sum / max(1, n))
        }
    }
    return out
}

func stackMax(_ frames: [[UInt8]]) -> [UInt8] {
    guard let first = frames.first else { return [] }
    var out = first
    for f in frames.dropFirst() {
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 0] = max(out[i + 0], f[i + 0])
            out[i + 1] = max(out[i + 1], f[i + 1])
            out[i + 2] = max(out[i + 2], f[i + 2])
            out[i + 3] = 255
        }
    }
    return out
}

func stackMean(_ frames: [[UInt8]]) -> [UInt8] {
    guard let first = frames.first else { return [] }
    var sum = [UInt32](repeating: 0, count: first.count)
    for f in frames {
        for i in 0..<f.count {
            sum[i] += UInt32(f[i])
        }
    }
    let n = UInt32(frames.count)
    return sum.enumerated().map { idx, v in
        if idx % 4 == 3 { return 255 }
        return UInt8(v / max(1, n))
    }
}

func composite(sky: [UInt8], ground: [UInt8], mask: [UInt8]) -> [UInt8] {
    var out = sky
    let pixels = mask.count
    for i in 0..<pixels {
        let a = Float(mask[i]) / 255.0
        let b = i * 4
        for c in 0..<3 {
            let s = Float(sky[b + c])
            let g = Float(ground[b + c])
            out[b + c] = UInt8(max(0, min(255, Int(round((1 - a) * s + a * g)))))
        }
        out[b + 3] = 255
    }
    return out
}

func saveJPG(rgba: [UInt8], width: Int, height: Int, path: String, quality: CGFloat = 0.95) -> Bool {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                    let provider = CGDataProvider(data: Data(rgba) as CFData),
                    let cg = CGImage(
                        width: width,
                        height: height,
                        bitsPerComponent: 8,
                        bitsPerPixel: 32,
                        bytesPerRow: width * 4,
                        space: cs,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                    ) else {
        return false
    }

    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return false
    }
    let opt: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, cg, opt as CFDictionary)
    return CGImageDestinationFinalize(dest)
}

func main() {
    let cfg = parseArgs()
    let fm = FileManager.default

    if !fm.fileExists(atPath: "Cargo.toml") {
        fputs("Run this script from the workspace root (Cargo.toml not found).\n", stderr)
        exit(1)
    }

    if !fm.fileExists(atPath: cfg.inputDir) {
        fputs("Input directory not found: \(cfg.inputDir)\n", stderr)
        exit(1)
    }

    ensureDirectory("tmp", dryRun: cfg.dryRun)

    let imagePaths = listImagePaths(in: cfg.inputDir, maxImages: cfg.maxImages)
    if imagePaths.count < 2 {
        fputs("Need at least 2 images in \(cfg.inputDir)\n", stderr)
        exit(1)
    }

    let firstInput = imagePaths[0]

    print("=== Step 1: Build sky mask by detection_ground.swift ===")
    var dgArgs = [
        "swift", "tools/swift/ss_composite_flow/detection_ground.swift",
        firstInput,
        cfg.saveGroundMask,
        "--analysis-max-dimension", String(cfg.maxDimension)
    ]
    for p in imagePaths.dropFirst() {
        dgArgs.append(contentsOf: ["--extra-input", p])
    }
    let dgStatus = run("/usr/bin/env", dgArgs, dryRun: cfg.dryRun)
    if dgStatus != 0 { exit(dgStatus) }

    if cfg.dryRun {
        print("Done (dry-run).")
        exit(0)
    }

    print("=== Step 2: Load frames ===")
    var frames: [[UInt8]] = []
    var width = 0
    var height = 0
    for p in imagePaths {
        guard let cg = loadCGImage(p), let (w, h, rgba) = toRGBA8(cg) else {
            fputs("Failed to load frame: \(p)\n", stderr)
            exit(2)
        }
        if frames.isEmpty {
            width = w
            height = h
        } else if w != width || h != height {
            fputs("All frames must have same dimensions\n", stderr)
            exit(2)
        }
        frames.append(rgba)
    }

    guard let rawMask = loadGrayMask(cfg.saveGroundMask, width: width, height: height) else {
        fputs("Failed to load mask: \(cfg.saveGroundMask)\n", stderr)
        exit(3)
    }

    print("=== Step 3: Stack and composite (Swift-only) ===")
    let sky = stackMax(frames)
    let ground = stackMean(frames)
    let softMask = featherMask(rawMask, width: width, height: height, radius: cfg.groundFeather)
    let out = composite(sky: sky, ground: ground, mask: softMask)

    if !saveJPG(rgba: out, width: width, height: height, path: cfg.outputPath) {
        fputs("Failed to save output: \(cfg.outputPath)\n", stderr)
        exit(4)
    }

    print("Done.")
    print("Output image: \(cfg.outputPath)")
    print("Ground mask : \(cfg.saveGroundMask)")
}

main()
