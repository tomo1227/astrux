import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct StarPoint {
    let x: UInt32
    let y: UInt32
    let intensity: Float
}

func loadCGImage(from path: String) -> CGImage? {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func drawDetections(on image: CGImage, stars: [StarPoint]) -> CGImage? {
    let w = image.width
    let h = image.height
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setStrokeColor(CGColor(red: 1, green: 0.92, blue: 0.2, alpha: 1))
    ctx.setLineWidth(1.2)

    for s in stars {
        let x = CGFloat(Int(s.x))
        let y = CGFloat(h) - CGFloat(Int(s.y))
        let r: CGFloat = 5.0
        ctx.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    return ctx.makeImage()
}

func saveJPEG(_ image: CGImage, to path: String, quality: CGFloat = 0.92) throws {
    let url = URL(fileURLWithPath: path)
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw NSError(domain: "run_processing_star_detect", code: 1, userInfo: [NSLocalizedDescriptionKey: "failed to create image destination"])
    }
    CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else {
        throw NSError(domain: "run_processing_star_detect", code: 2, userInfo: [NSLocalizedDescriptionKey: "failed to finalize jpeg"])
    }
}

func copyLatestJSON(to targetPath: String) throws {
    let src = StarDetectProcessor.latestDetectionsJSONURL()
    let dst = URL(fileURLWithPath: targetPath)
    try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: dst.path) {
        try FileManager.default.removeItem(at: dst)
    }
    try FileManager.default.copyItem(at: src, to: dst)
}

@main
struct ProcessingStarDetectRunner {
    static func main() {
        let args = CommandLine.arguments
        if args.count < 4 {
            fputs("usage: run <input.jpg> <output.jpg> <output.json> [maxDimension]\n", stderr)
            exit(2)
        }

        let inputPath = args[1]
        let outputJPG = args[2]
        let outputJSON = args[3]
        let maxDimension = args.count >= 5 ? Int(args[4]) ?? 1536 : 1536

        guard let cg = loadCGImage(from: inputPath) else {
            fputs("failed to load image: \(inputPath)\n", stderr)
            exit(1)
        }

        let stars = StarDetectProcessor.detectStarsDoG(from: cg, maxDimension: maxDimension)
        guard let vis = drawDetections(on: cg, stars: stars) else {
            fputs("failed to draw detections\n", stderr)
            exit(1)
        }

        do {
            try saveJPEG(vis, to: outputJPG)
            try copyLatestJSON(to: outputJSON)
            print("Detected \(stars.count) stars")
            print("Saved output jpg: \(outputJPG)")
            print("Saved output json: \(outputJSON)")
        } catch {
            fputs("error: \(error)\n", stderr)
            exit(1)
        }
    }
}
