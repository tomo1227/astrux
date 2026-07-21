import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit

typealias UIImage = NSImage

extension NSImage {
    var cgImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

struct StarPoint {
    let x: UInt32
    let y: UInt32
    let intensity: Float
}

// processing/ground_detect.swift 内の未使用参照を満たすための最小ダミー実装。
struct StarDetectProcessor {
    nonisolated static func latestDetectionsJSONURL() -> URL {
        URL(fileURLWithPath: "/tmp/latest_stars.json")
    }
}

private struct Args {
    let input: String
    let output: String
    let stars: String
    let analysisMaxDimension: UInt32
}

private enum CliError: Error, LocalizedError {
    case invalidArguments(String)
    case runtimeError(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message):
            return "Invalid arguments: \(message)"
        case .runtimeError(let message):
            return message
        }
    }
}

private enum CliParser {
    static func parse() throws -> Args {
        var argv = Array(CommandLine.arguments.dropFirst())

        if argv.isEmpty || argv.contains("--help") || argv.contains("-h") {
            printUsage()
            throw CliError.invalidArguments("help requested")
        }

        guard argv.count >= 2 else {
            printUsage()
            throw CliError.invalidArguments("input and output are required")
        }

        let input = argv.removeFirst()
        let output = argv.removeFirst()
        var stars: String?
        var analysisMaxDimension: UInt32 = 1280

        var i = 0
        while i < argv.count {
            let arg = argv[i]
            switch arg {
            case "--stars":
                stars = try valueAfter(flag: arg, from: argv, index: &i)
            case "--analysis-max-dimension":
                analysisMaxDimension = try parseUInt32(after: arg, from: argv, index: &i)
            default:
                throw CliError.invalidArguments("unknown option: \(arg)")
            }
            i += 1
        }

        guard let starsPath = stars else {
            throw CliError.invalidArguments("--stars is required and must be star_detect JSON")
        }

        return Args(
            input: input,
            output: output,
            stars: starsPath,
            analysisMaxDimension: analysisMaxDimension
        )
    }

    private static func parseUInt32(after flag: String, from args: [String], index: inout Int) throws -> UInt32 {
        let raw = try valueAfter(flag: flag, from: args, index: &index)
        guard let value = UInt32(raw) else {
            throw CliError.invalidArguments("\(flag) must be UInt32")
        }
        return value
    }

    private static func valueAfter(flag: String, from args: [String], index: inout Int) throws -> String {
        let next = index + 1
        guard next < args.count else {
            throw CliError.invalidArguments("missing value after \(flag)")
        }
        index = next
        return args[next]
    }

    private static func printUsage() {
        let usage = """
        Usage:
          run <input.jpg> <output.png> [options]

        Options:
          --analysis-max-dimension <u32>   Max dimension used for analysis (default: 1280)
          --stars <path>                   Required star_detect JSON file
          --help                           show this message
        """
        print(usage)
    }
}

private func decodeLumaImage(path: String) throws -> GrayImage {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw CliError.runtimeError("failed to load image source: \(path)")
    }
    guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw CliError.runtimeError("failed to decode image: \(path)")
    }

    let width = cgImage.width
    let height = cgImage.height
    let pixelCount = width * height

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw CliError.runtimeError("Failed to prepare color space")
    }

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
        throw CliError.runtimeError("Failed to create bitmap context")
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

private func savePNG(_ image: GrayImage, to path: String) throws {
    if image.width <= 0 || image.height <= 0 {
        throw CliError.runtimeError("invalid image size")
    }
    if image.luma.count != image.width * image.height {
        throw CliError.runtimeError("invalid luma buffer length")
    }

    let url = URL(fileURLWithPath: path)
    let parentDir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

    let data = Data(image.luma)
    guard let provider = CGDataProvider(data: data as CFData) else {
        throw CliError.runtimeError("failed to create data provider")
    }

    let colorSpace = CGColorSpaceCreateDeviceGray()
    guard let cgImage = CGImage(
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bitsPerPixel: 8,
        bytesPerRow: image.width,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    ) else {
        throw CliError.runtimeError("failed to create grayscale image")
    }

    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CliError.runtimeError("failed to create image destination")
    }

    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw CliError.runtimeError("failed to write image: \(path)")
    }
}

private func run(_ args: Args) throws {
    let image = try decodeLumaImage(path: args.input)
    let stars = try parseStarsFile(args.stars)
    let opts = GroundMaskOptions(analysisMaxDimension: args.analysisMaxDimension)
    let groundMask = try detectGroundMaskWithOptions(image, stars, opts)
    try savePNG(groundMask, to: args.output)
    print("Saved ground mask to \(args.output)")
}

@main
struct ProcessingGroundDetectRunner {
    static func main() {
        do {
            let args = try CliParser.parse()
            try run(args)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
