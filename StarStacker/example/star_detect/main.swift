import Accelerate
import Foundation
import ImageIO
import UniformTypeIdentifiers

import Processing


struct StarDetectionJson: Codable {
	let x: Float
	let y: Float
	let response: Float
}

struct StarDetectionsFile: Codable {
	let stars: [StarDetectionJson]
}

struct DogParams {
	var sigmaSmall: Float = 1.0
	var sigmaLarge: Float = 2.2
	var threshold: Float = 0.03
	var minDistance: UInt32 = 4
}

struct Cli {
	let input: String
	let output: String
	let outputJson: String?
	let dotRadius: UInt32
	let maxDimension: UInt32?
	let dog: DogParams
}

enum StarDetectError: Error, LocalizedError {
	case invalidArguments(String)
	case imageLoadFailed(String)
	case imageDecodeFailed(String)
	case imageSaveFailed(String)
	case jsonSaveFailed(String)
	case notImplemented(String)

	var errorDescription: String? {
		switch self {
		case .invalidArguments(let msg):
			return "Invalid arguments: \(msg)"
		case .imageLoadFailed(let path):
			return "Failed to load image: \(path)"
		case .imageDecodeFailed(let path):
			return "Failed to decode image: \(path)"
		case .imageSaveFailed(let path):
			return "Failed to save image: \(path)"
		case .jsonSaveFailed(let path):
			return "Failed to save detections json: \(path)"
		case .notImplemented(let symbol):
			return "not implemented: \(symbol)"
		}
	}
}

enum CliParser {
	static func parse() throws -> Cli {
		var args = Array(CommandLine.arguments.dropFirst())
		if args.isEmpty || args.contains("--help") || args.contains("-h") {
			printUsage()
			throw StarDetectError.invalidArguments("help requested")
		}

		guard args.count >= 2 else {
			printUsage()
			throw StarDetectError.invalidArguments("input/output are required")
		}

		let input = args.removeFirst()
		let output = args.removeFirst()

		var dotRadius: UInt32 = 2
		var maxDimension: UInt32?
		var outputJson: String?
		var dog = DogParams()

		var i = 0
		while i < args.count {
			let arg = args[i]
			switch arg {
			case "--dot-radius":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = UInt32(value) else {
					throw StarDetectError.invalidArguments("--dot-radius must be UInt32")
				}
				dotRadius = parsed

			case "--max-dimension":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = UInt32(value), parsed > 0 else {
					throw StarDetectError.invalidArguments("--max-dimension must be positive UInt32")
				}
				maxDimension = parsed

			case "--output-json":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard !value.isEmpty else {
					throw StarDetectError.invalidArguments("--output-json must be non-empty path")
				}
				outputJson = value

			case "--sigma-small":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = Float(value), parsed > 0 else {
					throw StarDetectError.invalidArguments("--sigma-small must be positive Float")
				}
				dog.sigmaSmall = parsed

			case "--sigma-large":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = Float(value), parsed > 0 else {
					throw StarDetectError.invalidArguments("--sigma-large must be positive Float")
				}
				dog.sigmaLarge = parsed

			case "--threshold":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = Float(value) else {
					throw StarDetectError.invalidArguments("--threshold must be Float")
				}
				dog.threshold = parsed

			case "--min-distance":
				let value = try valueAfter(flag: arg, args: args, index: &i)
				guard let parsed = UInt32(value) else {
					throw StarDetectError.invalidArguments("--min-distance must be UInt32")
				}
				dog.minDistance = parsed

			default:
				throw StarDetectError.invalidArguments("Unknown option: \(arg)")
			}
			i += 1
		}

		return Cli(
			input: input,
			output: output,
			outputJson: outputJson,
			dotRadius: dotRadius,
			maxDimension: maxDimension,
			dog: dog
		)
	}

	private static func valueAfter(flag: String, args: [String], index: inout Int) throws -> String {
		let next = index + 1
		guard next < args.count else {
			throw StarDetectError.invalidArguments("Missing value after \(flag)")
		}
		index = next
		return args[next]
	}

	private static func printUsage() {
		let usage = """
		Usage:
		  star-detection <input> <output> [options]

		Options:
		  --dot-radius <u32>     出力画像に描画する点の半径 (default: 2)
		  --max-dimension <u32>  検出時のみ画像を縮小する最大サイズ
		  --output-json <path>   検出結果をJSONで保存するパス
		  --sigma-small <f32>    小さい方のガウシアンの標準偏差 (default: 1.0)
		  --sigma-large <f32>    大きい方のガウシアンの標準偏差 (default: 2.2)
		  --threshold <f32>      星として採用するDoG応答の閾値 (default: 0.03)
		  --min-distance <u32>   検出点同士の最小距離 (default: 4)
		  --help                 ヘルプ表示
		"""
		print(usage)
	}
}

func loadImage(path: String) throws -> CGImage {
	let url = URL(fileURLWithPath: path)
	guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
		throw StarDetectError.imageLoadFailed(path)
	}
	guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
		throw StarDetectError.imageDecodeFailed(path)
	}
	return cg
}

func resizeIfNeeded(image: CGImage, maxDimension: UInt32?) throws -> (image: CGImage, scaleX: Float, scaleY: Float) {
	guard let maxDimension else {
		return (image, 1.0, 1.0)
	}

	let w = image.width
	let h = image.height
	let maxDim = Int(maxDimension)
	guard w > 0, h > 0 else {
		return (image, 1.0, 1.0)
	}
	if w <= maxDim && h <= maxDim {
		return (image, 1.0, 1.0)
	}

	let scale = Float(maxDim) / Float(max(w, h))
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
		  ) else {
		throw StarDetectError.imageDecodeFailed("resize")
	}

	ctx.interpolationQuality = .high
	ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))

	guard let out = ctx.makeImage() else {
		throw StarDetectError.imageDecodeFailed("resize")
	}

	return (out, Float(w) / Float(nw), Float(h) / Float(nh))
}

func cgImageToRGBImage(_ cg: CGImage) throws -> RGBImage {
	let w = cg.width
	let h = cg.height
	guard w > 0, h > 0 else {
		throw StarDetectError.imageDecodeFailed("invalid size")
	}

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
		throw StarDetectError.imageDecodeFailed("rgb conversion")
	}

	ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
	return RGBImage(width: w, height: h, rgba: rgba)
}

func rgbImageToCGImage(_ image: RGBImage) throws -> CGImage {
	let w = image.width
	let h = image.height
	let bytesPerRow = w * 4
	let data = Data(image.rgba)

	guard let provider = CGDataProvider(data: data as CFData),
		  let cs = CGColorSpace(name: CGColorSpace.sRGB),
		  let cg = CGImage(
			width: w,
			height: h,
			bitsPerComponent: 8,
			bitsPerPixel: 32,
			bytesPerRow: bytesPerRow,
			space: cs,
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
			provider: provider,
			decode: nil,
			shouldInterpolate: true,
			intent: .defaultIntent
		  ) else {
		throw StarDetectError.imageDecodeFailed("rgb to cgimage")
	}

	return cg
}

func saveImage(_ cg: CGImage, to outputPath: String) throws {
	let outputURL = URL(fileURLWithPath: outputPath)
	let ext = outputURL.pathExtension.lowercased()

	let uti: CFString
	if ext == "png" {
		uti = UTType.png.identifier as CFString
	} else {
		uti = UTType.jpeg.identifier as CFString
	}

	guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, uti, 1, nil) else {
		throw StarDetectError.imageSaveFailed(outputPath)
	}

	CGImageDestinationAddImage(dest, cg, nil)
	if !CGImageDestinationFinalize(dest) {
		throw StarDetectError.imageSaveFailed(outputPath)
	}
}

func saveDetectionsJSON(path: String, detections: [Processing.StarPoint]) throws {
	let stars = detections.map {
		StarDetectionJson(x: Float($0.x), y: Float($0.y), response: $0.intensity)
	}

	let payload = StarDetectionsFile(stars: stars)
	let encoder = JSONEncoder()
	encoder.outputFormatting = [.prettyPrinted]
	let data = try encoder.encode(payload)

	do {
		try data.write(to: URL(fileURLWithPath: path))
	} catch {
		throw StarDetectError.jsonSaveFailed(path)
	}
}

func drawStarPoints(on image: inout RGBImage, detections: [Processing.StarPoint], radius: UInt32) throws {
	let w = image.width
	let h = image.height
	let r = Int(radius)

	func putPixel(_ x: Int, _ y: Int, _ red: UInt8, _ green: UInt8, _ blue: UInt8) {
		guard x >= 0, x < w, y >= 0, y < h else {
			return
		}
		let idx = (y * w + x) * 4
		image.rgba[idx + 0] = red
		image.rgba[idx + 1] = green
		image.rgba[idx + 2] = blue
		image.rgba[idx + 3] = 255
	}

	for star in detections {
		let cx = Int(star.x)
		let cy = Int(star.y)

		for d in (-r)...r {
			let x = cx + d
			putPixel(x, cy, 255, 255, 0)

			let y = cy + d
			putPixel(cx, y, 255, 255, 0)
		}

		putPixel(cx, cy, 255, 220, 0)
	}
}

func convertCGImageToGrayImageF32(_ cg: CGImage) throws -> GrayImageF32 {
	let w = cg.width
	let h = cg.height
	guard w > 0, h > 0 else {
		throw StarDetectError.imageDecodeFailed("invalid size")
	}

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
		throw StarDetectError.imageDecodeFailed("grayscale conversion")
	}

	ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

	var luma = [UInt8](repeating: 0, count: w * h)
	for i in 0..<(w * h) {
		let base = i * 4
		let r = Float(rgba[base + 0]) / 255.0
		let g = Float(rgba[base + 1]) / 255.0
		let b = Float(rgba[base + 2]) / 255.0
		let y = (0.299 * r + 0.587 * g + 0.114 * b) * 255.0
		luma[i] = UInt8(Swift.max(0, Swift.min(255, Int(y.rounded()))))
	}

	return GrayImageF32.fromLuma8(width: w, height: h, luma: luma)
}

func dog(image: CGImage, params: DogParams, maxDimension: UInt32?) throws -> [Processing.StarPoint] {
	if params.sigmaSmall >= params.sigmaLarge {
		throw StarDetectError.invalidArguments("sigma_small must be less than sigma_large")
	}

	let sourceWidth = image.width
	let sourceHeight = image.height

	let detectImage: CGImage
	let downScale: Float
	let clampedMaxDimension: Int

	if let maxDim = maxDimension,
	   maxDim > 0,
	   sourceWidth > Int(maxDim) || sourceHeight > Int(maxDim) {
		let resized = try resizeIfNeeded(image: image, maxDimension: maxDim)
		detectImage = resized.image
		downScale = 1.0 / max(resized.scaleX, resized.scaleY)
		clampedMaxDimension = Int(maxDim)
	} else {
		detectImage = image
		downScale = 1.0
		clampedMaxDimension = max(sourceWidth, sourceHeight)
	}

	let grayF32 = try convertCGImageToGrayImageF32(detectImage)

	let input = StarDetectProcessor.DetectionInput(
		image: grayF32,
		sourceWidth: sourceWidth,
		sourceHeight: sourceHeight,
		downScale: downScale,
		clampedMaxDimension: clampedMaxDimension
	)

	let points = StarDetectProcessor.detectStars(
		from: input,
		algorithm: .dog(
			sigmaSmall: params.sigmaSmall,
			sigmaLarge: params.sigmaLarge,
			threshold: params.threshold,
			minDistance: params.minDistance
		)
	)

	return points
}

func run() {
	do {
		let cli = try CliParser.parse()
		let inputImage = try loadImage(path: cli.input)
		let detections = try dog(
			image: inputImage,
			params: cli.dog,
			maxDimension: cli.maxDimension
		)

		var outputImage = try cgImageToRGBImage(inputImage)
		try drawStarPoints(on: &outputImage, detections: detections, radius: cli.dotRadius)

		let outputCG = try rgbImageToCGImage(outputImage)
		try saveImage(outputCG, to: cli.output)

		if let path = cli.outputJson {
			try saveDetectionsJSON(path: path, detections: detections)
			print("Saved detections json to \(path)")
		}

		print("Detected \(detections.count) stars")
		print("Saved output to ../../\(cli.output)")
	} catch StarDetectError.invalidArguments(let message) where message == "help requested" {
		exit(0)
	} catch {
		fputs("Error: \(error.localizedDescription)\n", stderr)
		exit(1)
	}
}

run()
