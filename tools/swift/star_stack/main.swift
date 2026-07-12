#!/usr/bin/env swift

import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

struct GrayImage {
	let width: Int
	let height: Int
	let luma: [UInt8]

	func save(_ path: String) throws {
		guard width > 0, height > 0 else {
			throw StarStackError.runtimeError("Invalid gray image size")
		}
		guard luma.count == width * height else {
			throw StarStackError.runtimeError("Gray buffer size mismatch")
		}

		let data = Data(luma)
		guard let provider = CGDataProvider(data: data as CFData) else {
			throw StarStackError.runtimeError("Failed to create gray data provider")
		}

		guard let cgImage = CGImage(
			width: width,
			height: height,
			bitsPerComponent: 8,
			bitsPerPixel: 8,
			bytesPerRow: width,
			space: CGColorSpaceCreateDeviceGray(),
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
			provider: provider,
			decode: nil,
			shouldInterpolate: false,
			intent: .defaultIntent
		) else {
			throw StarStackError.runtimeError("Failed to create gray CGImage")
		}

		let url = URL(fileURLWithPath: path)
		let ext = url.pathExtension.lowercased()
		let uti: CFString
		switch ext {
		case "jpg", "jpeg":
			uti = UTType.jpeg.identifier as CFString
		default:
			uti = UTType.png.identifier as CFString
		}

		let parent = url.deletingLastPathComponent()
		if !parent.path.isEmpty {
			try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
		}

		guard let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
			throw StarStackError.runtimeError("Failed to create image destination: \(path)")
		}

		CGImageDestinationAddImage(dest, cgImage, nil)
		if !CGImageDestinationFinalize(dest) {
			throw StarStackError.runtimeError("Failed to write image: \(path)")
		}
	}
}

struct SimilarityTransform {
	let a: Float
	let b: Float
	let tx: Float
	let ty: Float

	// 恒等変換を返す。
	static func identity() -> SimilarityTransform {
		SimilarityTransform(a: 1.0, b: 0.0, tx: 0.0, ty: 0.0)
	}
}

struct StarDetection: Decodable {
	let x: UInt32
	let y: UInt32
	let response: Float
}
struct FrameMetrics {
	let score: Float
	let starScore: Float
}

struct ReferenceStar: Decodable {
	let x: Float
	let y: Float
	let brightness: Float?
}

struct StarDetectionJson: Decodable {
	let x: UInt32
	let y: UInt32
	let response: Float?
}

enum ReferenceStarsFile: Decodable {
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

enum StackMode: String, CaseIterable {
	case average = "average"
	case sigmaClip = "sigma-clip"
	case mean = "mean"
	case median = "median"
	case max = "max"
	case percentile = "percentile"
	case sigmaClipMean = "sigma-clip-mean"
	case weightedMean = "weighted-mean"
}

func stackModeUsesMetrics(_ mode: StackMode) -> Bool {
	switch mode {
	case .mean, .median, .percentile, .sigmaClipMean, .weightedMean:
		return true
	default:
		return false
	}
}

struct Args {
	let inputDir: String
	let output: String
	let maxImages: Int
	let searchRadius: UInt32
	let matchMinPeak: Float
	let sigmaClipK: Float
	let sigmaClipIters: UInt32
	let trimRatio: Float
	let middleRatio: Float
	let percentileP: Float
	let sigmaScoreK: Float
	let weightBeta: Float
	let weightGamma: Float
	let stackMode: StackMode
	let groundStackMode: StackMode
	let referenceImage: String
	let referenceStars: String
	let groundFeather: UInt32
	let groundMask: String
}

enum StarStackError: Error, LocalizedError {
	case invalidArguments(String)
	case fileReadFailed(String)
	case jsonDecodeFailed(String)
	case runtimeError(String)
	case notImplemented(String)

	var errorDescription: String? {
		switch self {
		case .invalidArguments(let message):
			return "Invalid arguments: \(message)"
		case .fileReadFailed(let path):
			return "Failed to read file: \(path)"
		case .jsonDecodeFailed(let path):
			return "Failed to decode json: \(path)"
		case .runtimeError(let message):
			return message
		case .notImplemented(let symbol):
			return "not implemented: \(symbol)"
		}
	}
}

enum CliParser {
	static func parse() throws -> Args {
		var argv = Array(CommandLine.arguments.dropFirst())

		if argv.isEmpty || argv.contains("--help") || argv.contains("-h") {
			printUsage()
			throw StarStackError.invalidArguments("help requested")
		}

		guard argv.count >= 2 else {
			printUsage()
			throw StarStackError.invalidArguments("input_dir and output are required")
		}

		let inputDir = argv.removeFirst()
		let output = argv.removeFirst()

		var maxImages = 10
		var searchRadius: UInt32 = 14
		var matchMinPeak: Float = 0.15
		var sigmaClipK: Float = 2.5
		var sigmaClipIters: UInt32 = 2
		var trimRatio: Float = 0.1
		var middleRatio: Float = 0.5
		var percentileP: Float = 0.9
		var sigmaScoreK: Float = 2.5
		var weightBeta: Float = 2.0
		var weightGamma: Float = 0.5
		var stackMode: StackMode = .sigmaClip
		var groundStackMode: StackMode = .mean
		var referenceImage: String?
		var referenceStars: String?
		var groundFeather: UInt32 = 5
		var groundMask: String?

		var i = 0
		while i < argv.count {
			let arg = argv[i]
			switch arg {
			case "--max-images":
				maxImages = try parseInt(after: arg, from: argv, index: &i)
			case "--search-radius":
				searchRadius = try parseUInt32(after: arg, from: argv, index: &i)
			case "--match-min-peak":
				matchMinPeak = try parseFloat(after: arg, from: argv, index: &i)
			case "--sigma-clip-k":
				sigmaClipK = try parseFloat(after: arg, from: argv, index: &i)
			case "--sigma-clip-iters":
				sigmaClipIters = try parseUInt32(after: arg, from: argv, index: &i)
			case "--trim-ratio":
				trimRatio = try parseFloat(after: arg, from: argv, index: &i)
			case "--middle-ratio":
				middleRatio = try parseFloat(after: arg, from: argv, index: &i)
			case "--percentile-p":
				percentileP = try parseFloat(after: arg, from: argv, index: &i)
			case "--sigma-score-k":
				sigmaScoreK = try parseFloat(after: arg, from: argv, index: &i)
			case "--weight-beta":
				weightBeta = try parseFloat(after: arg, from: argv, index: &i)
			case "--weight-gamma":
				weightGamma = try parseFloat(after: arg, from: argv, index: &i)
			case "--stack-mode":
				stackMode = try parseStackMode(after: arg, from: argv, index: &i)
			case "--ground-stack-mode":
				groundStackMode = try parseStackMode(after: arg, from: argv, index: &i)
			case "--reference-image":
				referenceImage = try valueAfter(flag: arg, from: argv, index: &i)
			case "--reference-stars":
				referenceStars = try valueAfter(flag: arg, from: argv, index: &i)
			case "--ground-feather":
				groundFeather = try parseUInt32(after: arg, from: argv, index: &i)
			case "--ground-mask":
				groundMask = try valueAfter(flag: arg, from: argv, index: &i)
			default:
				throw StarStackError.invalidArguments("unknown option: \(arg)")
			}
			i += 1
		}

		guard let referenceImage else {
			throw StarStackError.invalidArguments("--reference-image is required")
		}
		guard let referenceStars else {
			throw StarStackError.invalidArguments("--reference-stars is required")
		}
		guard let groundMask else {
			throw StarStackError.invalidArguments("--ground-mask is required")
		}

		return Args(
			inputDir: inputDir,
			output: output,
			maxImages: maxImages,
			searchRadius: searchRadius,
			matchMinPeak: matchMinPeak,
			sigmaClipK: sigmaClipK,
			sigmaClipIters: sigmaClipIters,
			trimRatio: trimRatio,
			middleRatio: middleRatio,
			percentileP: percentileP,
			sigmaScoreK: sigmaScoreK,
			weightBeta: weightBeta,
			weightGamma: weightGamma,
			stackMode: stackMode,
			groundStackMode: groundStackMode,
			referenceImage: referenceImage,
			referenceStars: referenceStars,
			groundFeather: groundFeather,
			groundMask: groundMask
		)
	}

	private static func parseInt(after flag: String, from args: [String], index: inout Int) throws -> Int {
		let raw = try valueAfter(flag: flag, from: args, index: &index)
		guard let value = Int(raw) else {
			throw StarStackError.invalidArguments("\(flag) must be Int")
		}
		return value
	}

	private static func parseUInt32(after flag: String, from args: [String], index: inout Int) throws -> UInt32 {
		let raw = try valueAfter(flag: flag, from: args, index: &index)
		guard let value = UInt32(raw) else {
			throw StarStackError.invalidArguments("\(flag) must be UInt32")
		}
		return value
	}

	private static func parseFloat(after flag: String, from args: [String], index: inout Int) throws -> Float {
		let raw = try valueAfter(flag: flag, from: args, index: &index)
		guard let value = Float(raw) else {
			throw StarStackError.invalidArguments("\(flag) must be Float")
		}
		return value
	}

	private static func parseStackMode(after flag: String, from args: [String], index: inout Int) throws -> StackMode {
		let raw = try valueAfter(flag: flag, from: args, index: &index)
		guard let mode = StackMode(rawValue: raw) else {
			let available = StackMode.allCases.map(\.rawValue).joined(separator: ", ")
			throw StarStackError.invalidArguments("\(flag) must be one of [\(available)]")
		}
		return mode
	}

	private static func valueAfter(flag: String, from args: [String], index: inout Int) throws -> String {
		let next = index + 1
		guard next < args.count else {
			throw StarStackError.invalidArguments("missing value after \(flag)")
		}
		index = next
		return args[next]
	}

	private static func printUsage() {
		let modes = StackMode.allCases.map(\.rawValue).joined(separator: ", ")
		let usage = """
		Usage:
		  star-stack <input_dir> <output> [options]

		Required options:
		  --reference-image <path>
		  --reference-stars <json>
		  --ground-mask <path>

		Options:
		  --max-images <int>             default: 10
		  --search-radius <u32>          default: 14
		  --match-min-peak <f32>         default: 0.15
		  --sigma-clip-k <f32>           default: 2.5
		  --sigma-clip-iters <u32>       default: 2
		  --trim-ratio <f32>             default: 0.1
		  --middle-ratio <f32>           default: 0.5
		  --percentile-p <f32>           default: 0.9
		  --sigma-score-k <f32>          default: 2.5
		  --weight-beta <f32>            default: 2.0
		  --weight-gamma <f32>           default: 0.5
		  --stack-mode <mode>            default: sigma-clip
		  --ground-stack-mode <mode>     default: mean
		  --ground-feather <u32>         default: 5
		  --help                         show this message

		Stack modes:
		  \(modes)
		"""
		print(usage)
	}
}

func loadReferenceStarsJson(
	_ path: String,
	_ referenceWidth: Int,
	_ referenceHeight: Int
) throws -> [StarDetection] {
	let url = URL(fileURLWithPath: path)
	guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
		throw StarStackError.fileReadFailed(path)
	}
	guard let data = raw.data(using: .utf8) else {
		throw StarStackError.jsonDecodeFailed(path)
	}
	guard let parsed = try? JSONDecoder().decode(ReferenceStarsFile.self, from: data) else {
		throw StarStackError.jsonDecodeFailed(path)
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
		StarDetection(
			x: min(s.x, maxX),
			y: min(s.y, maxY),
			response: s.response ?? 1.0
		)
	}
}

func collectImages(_ inputDir: String, _ maxImages: Int) throws -> [String] {
	// 一般的な写真形式のみを対象にし、順序を安定化するためにソートする。
	let names: [String]
	do {
		names = try FileManager.default.contentsOfDirectory(atPath: inputDir)
	} catch {
		throw StarStackError.runtimeError("Failed to read directory: \(inputDir)")
	}

	let baseURL = URL(fileURLWithPath: inputDir, isDirectory: true)
	var files = names.compactMap { name -> String? in
		let path = baseURL.appendingPathComponent(name).path
		let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
		guard ext == "jpg" || ext == "jpeg" || ext == "png" else {
			return nil
		}
		return path
	}

	files.sort()
	if maxImages > 0 && files.count > maxImages {
		files.removeSubrange(maxImages...)
	}

	return files
}

func findReferenceIndex(_ paths: [String], _ referenceImage: String) throws -> Int {
	let targetURL = URL(fileURLWithPath: referenceImage)
	let target = targetURL.resolvingSymlinksInPath().standardizedFileURL.path

	for (idx, p) in paths.enumerated() {
		let candidate = URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path
		if candidate == target {
			return idx
		}
	}

	throw StarStackError.runtimeError("reference_image not found in selected input set: \(referenceImage)")
}

private func decodeLumaImage(path: String) throws -> GrayImage {
	let url = URL(fileURLWithPath: path)
	guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
		throw StarStackError.runtimeError("Failed to open image: \(path)")
	}
	guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
		throw StarStackError.runtimeError("Failed to decode image: \(path)")
	}

	let width = cgImage.width
	let height = cgImage.height
	let pixelCount = width * height

	guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
		throw StarStackError.runtimeError("Failed to prepare color space")
	}
	var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
	let bytesPerRow = width * 4

	guard let ctx = CGContext(
		data: &rgba,
		width: width,
		height: height,
		bitsPerComponent: 8,
		bytesPerRow: bytesPerRow,
		space: colorSpace,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
	) else {
		throw StarStackError.runtimeError("Failed to create bitmap context")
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

func loadLumaImages(_ paths: [String]) throws -> [GrayImage] {
	return try paths.map { path in
		try decodeLumaImage(path: path)
	}
}

func imageDimensions(path: String) throws -> (width: Int, height: Int) {
	let url = URL(fileURLWithPath: path)
	guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
		throw StarStackError.runtimeError("Failed to open image: \(path)")
	}

	if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
	   let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
	   let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
	   w > 0,
	   h > 0 {
		return (w, h)
	}

	guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
		throw StarStackError.runtimeError("Failed to decode image: \(path)")
	}

	let width = cgImage.width
	let height = cgImage.height
	if width <= 0 || height <= 0 {
		throw StarStackError.runtimeError("Invalid image dimensions: \(path)")
	}

	return (width, height)
}

func estimateFrameMetricsFromLuma(
	_ lumaImages: [GrayImage],
	_ transforms: [SimilarityTransform],
	_ referenceStars: [StarDetection]
) throws -> [FrameMetrics]? {
	if lumaImages.isEmpty || lumaImages.count != transforms.count {
		return nil
	}

	guard let first = lumaImages.first else {
		return nil
	}
	let width = first.width
	let height = first.height

	for img in lumaImages.dropFirst() {
		if img.width != width || img.height != height {
			return nil
		}
	}

	// 相似変換の逆写像で、出力座標から入力座標へ戻す。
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
	
	// グレースケール画像を双線形補間でサンプリングする。
	func sampleLumaBilinear(_ luma: GrayImage, _ x: Float, _ y: Float) -> Float? {
		if luma.width < 2 || luma.height < 2 {
			return nil
		}

		let w = luma.width
		let h = luma.height
		if x < 0.0 || y < 0.0 || x >= Float(w - 1) || y >= Float(h - 1) {
			return nil
		}

		let x0 = Int(x.rounded(.down))
		let y0 = Int(y.rounded(.down))
		let x1 = x0 + 1
		let y1 = y0 + 1
		let fx = x - Float(x0)
		let fy = y - Float(y0)

		let idx00 = y0 * luma.width + x0
		let idx10 = y0 * luma.width + x1
		let idx01 = y1 * luma.width + x0
		let idx11 = y1 * luma.width + x1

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

		var sum: Float = 0.0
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

		let score: Float = n > 0 ? (sum / Float(n)) : 0.0

		var starSum: Float = 0.0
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

struct StarMatchPair {
	let sx: Float
	let sy: Float
	let tx: Float
	let ty: Float
}

struct WarpSample {
	let x0: UInt32
    let y0: UInt32
    let fx: Float
    let fy: Float
}

struct RgbImage {
	let width: Int
	let height: Int
	let raw: [UInt8]

	func save(_ path: String) throws {
		guard width > 0, height > 0 else {
			throw StarStackError.runtimeError("Invalid rgb image size")
		}
		guard raw.count == width * height * 3 else {
			throw StarStackError.runtimeError("RGB buffer size mismatch")
		}

		let data = Data(raw)
		guard let provider = CGDataProvider(data: data as CFData) else {
			throw StarStackError.runtimeError("Failed to create rgb data provider")
		}

		guard let cgImage = CGImage(
			width: width,
			height: height,
			bitsPerComponent: 8,
			bitsPerPixel: 24,
			bytesPerRow: width * 3,
			space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
			provider: provider,
			decode: nil,
			shouldInterpolate: false,
			intent: .defaultIntent
		) else {
			throw StarStackError.runtimeError("Failed to create rgb CGImage")
		}

		let url = URL(fileURLWithPath: path)
		let ext = url.pathExtension.lowercased()
		let uti: CFString
		switch ext {
		case "jpg", "jpeg":
			uti = UTType.jpeg.identifier as CFString
		default:
			uti = UTType.png.identifier as CFString
		}

		let parent = url.deletingLastPathComponent()
		if !parent.path.isEmpty {
			try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
		}

		guard let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
			throw StarStackError.runtimeError("Failed to create image destination: \(path)")
		}

		CGImageDestinationAddImage(dest, cgImage, nil)
		if !CGImageDestinationFinalize(dest) {
			throw StarStackError.runtimeError("Failed to write image: \(path)")
		}
	}
}

let INVALID_WARP_X: UInt32 = .max

// 参照星と現在画像の局所ピークを対応付けてペアを返す。
func matchReferenceStarsToImage(
	_ referenceLuma: GrayImage,
	_ currentLuma: GrayImage,
	_ referenceStars: [StarDetection],
	_ model: SimilarityTransform,
	_ searchRadius: UInt32,
	_ minPeak: Float
) throws -> [StarMatchPair] {
	var pairs: [StarMatchPair] = []
	let w = currentLuma.width
	let h = currentLuma.height
	let r = Int(searchRadius)
	let minContrast = max(minPeak * 0.18, 0.02)

	// 相似変換の逆写像で、出力座標から入力座標へ戻す。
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
	// 3x3 近傍の重心でピーク位置をサブピクセル補正する。
	func refinePeakSubpixel(_ img: GrayImage, _ x: Int, _ y: Int) -> (Float, Float) {
		var minV: Float = 1.0
		for ny in (y - 1)...(y + 1) {
			for nx in (x - 1)...(x + 1) {
				let v = pixel(img, nx, ny)
				minV = min(minV, v)
			}
		}

		var wsum: Float = 0.0
		var xs: Float = 0.0
		var ys: Float = 0.0
		for ny in (y - 1)...(y + 1) {
			for nx in (x - 1)...(x + 1) {
				let v = pixel(img, nx, ny)
				let w = max(v - minV, 0.0)
				wsum += w
				xs += w * Float(nx)
				ys += w * Float(ny)
			}
		}

		if wsum <= 1e-8 {
			return (Float(x), Float(y))
		}
		return (xs / wsum, ys / wsum)
	}

	// 参照星の予測位置周辺を探索し、局所コントラスト最大のピークを対応点にする。
	for star in referenceStars.prefix(2500) {
		let tx = Float(star.x)
		let ty = Float(star.y)

		let (px, py) = inverseTransformPoint(model, tx, ty)

		let cx = Int(px.rounded())
		let cy = Int(py.rounded())
		if cx < 1 || cy < 1 || cx >= w - 1 || cy >= h - 1 {
			continue
		}

		var best: (Int, Int, Float)? = nil
		var bestContrast: Float = -1.0

		let y0 = max(cy - r, 1)
		let y1 = min(cy + r, h - 2)
		let x0 = max(cx - r, 1)
		let x1 = min(cx + r, w - 2)

		for yy in y0...y1 {
			for xx in x0...x1 {
				let c = pixel(currentLuma, xx, yy)
				if c < minPeak {
					continue
				}

				var ringSum: Float = 0.0
				var ringN: Float = 0.0
				for ny in (yy - 1)...(yy + 1) {
					for nx in (xx - 1)...(xx + 1) {
						if nx == xx && ny == yy {
							continue
						}
						ringSum += pixel(currentLuma, nx, ny)
						ringN += 1.0
					}
				}

				let contrast = c - ringSum / ringN
				if contrast > bestContrast {
					bestContrast = contrast
					best = (xx, yy, c)
				}
			}
		}

		if bestContrast < minContrast {
			continue
		}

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

// 対応点群から最小二乗で相似変換パラメータを解く。
func solveSimilarity(_ pairs: [StarMatchPair]) throws -> SimilarityTransform? {
	if pairs.count < 3 {
		return nil
	}

	// 重心基準で相似変換（回転・拡大縮小・平行移動）を最小二乗で解く。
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

	if denom <= 1e-6 {
		return nil
	}

	let a = sXX / denom
	let b = sXY / denom
	let tx = mu - (a * mx - b * my)
	let ty = mv - (b * mx + a * my)

	return SimilarityTransform(a: a, b: b, tx: tx, ty: ty)
}

// 画像群のサイズ整合を検証し、基準サイズを返す。
func validateImageDimensions(_ paths: [String]) throws -> (width: Int, height: Int)? {
	guard let first = paths.first else {
		return nil
	}
	guard let (width, height) = try? imageDimensions(path: first) else {
		return nil
	}

	for path in paths.dropFirst() {
		guard let (w, h) = try? imageDimensions(path: path) else {
			return nil
		}
		if w != width || h != height {
			return nil
		}
	}

	return (width, height)
}

// 画像を RGB8 で読み込む。
private func openRgbImage(_ path: String) -> RgbImage? {
	let url = URL(fileURLWithPath: path)
	guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
		return nil
	}
	guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
		return nil
	}

	let width = cgImage.width
	let height = cgImage.height
	let pixelCount = width * height

	guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
		return nil
	}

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

func loadRgbImages(_ paths: [String]) throws -> [RgbImage]? {
	var out: [RgbImage] = []
	out.reserveCapacity(paths.count)
	for path in paths {
		guard let img = openRgbImage(path) else {
			return nil
		}
		out.append(img)
	}
	return out
}

func buildWarpMap(_ width: Int, _ height: Int, _ transform: SimilarityTransform) throws -> [WarpSample] {
	let nPix = max(width * height, 0)
	let invalid = WarpSample(
		x0: INVALID_WARP_X,
		y0: 0,
		fx: 0.0,
		fy: 0.0
	)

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

	// x=0,y=0 での逆変換座標を起点にし、x/y 方向の増分だけで走査する。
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
			if sx >= 0.0 && sy >= 0.0 && sx < maxX && sy < maxY {
				let x0 = UInt32(sx.rounded(.down))
				let y0 = UInt32(sy.rounded(.down))
				map[idx] = WarpSample(
					x0: x0,
					y0: y0,
					fx: sx - Float(x0),
					fy: sy - Float(y0)
				)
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

func sampleBilinearFromWarp(_ buffer: [UInt8], _ stride: Int, _ sample: WarpSample) -> (Float, Float, Float) {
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

// 参照画像の星を基準に、現在画像への相似変換を反復推定する。
func estimateSimilarityFromReferenceStars(
	_ referenceImage: GrayImage,
	_ image: GrayImage,
	referenceStars: [StarDetection],
	prior: SimilarityTransform,
	searchRadius: UInt32,
	matchMinPeak: Float
) throws -> SimilarityTransform {
	if referenceStars.count < 3 {
		return prior
	}

	let refLuma = referenceImage
	let curLuma = image

	var model = prior
	// 参照星と輝度ピークの対応付けと再推定を数回反復して収束を狙う。
	for _ in 0..<3 {
		guard let pairs = try? matchReferenceStarsToImage(
			refLuma,
			curLuma,
			referenceStars,
			model,
			searchRadius,
			matchMinPeak
		) else {
			break
		}

		if pairs.count < 3 {
			break
		}

		if let solved = try? solveSimilarity(pairs) {
			model = solved
		}
	}

	return model
}

func stackImagesAverage(_ paths: [String], _ transforms: [SimilarityTransform]) throws -> RgbImage? {
	// 画素ごとにシグマクリップして外れ値を抑えた平均スタックを行う。
	if paths.isEmpty || paths.count != transforms.count {
		return nil
	}

	guard let (width, height) = try validateImageDimensions(paths) else {
		return nil
	}
	guard let images = try loadRgbImages(paths) else {
		return nil
	}
	let warpMaps = try transforms.map { t in
		try buildWarpMap(width, height, t)
	}
	let imageBuffers = images.map { img in
		img.raw
	}
	let stride = width * 3

	let nPix = width * height
	var mean = [Float](repeating: 0.0, count: nPix * 3)
	var std = [Float](repeating: 0.0, count: nPix * 3)
	let sigmaK: Float = 2.5
	let iterations: UInt32 = 2
	let passes = max(iterations, 1)

	// 反復ごとにシグマクリップ判定を更新する。画像ロードと座標変換は事前計算済み。
	for pass in 0..<Int(passes) {
		for idx in 0..<nPix {
			let base = idx * 3
			let prevMean0 = mean[base]
			let prevMean1 = mean[base + 1]
			let prevMean2 = mean[base + 2]
			let prevStd0 = std[base]
			let prevStd1 = std[base + 1]
			let prevStd2 = std[base + 2]

			var sum0: Float = 0.0
			var sum1: Float = 0.0
			var sum2: Float = 0.0
			var sumSq0: Float = 0.0
			var sumSq1: Float = 0.0
			var sumSq2: Float = 0.0
			var cnt0: UInt16 = 0
			var cnt1: UInt16 = 0
			var cnt2: UInt16 = 0

			for frameIdx in 0..<imageBuffers.count {
				let sample = warpMaps[frameIdx][idx]
				if sample.x0 == INVALID_WARP_X {
					continue
				}

				let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)

				let keep0: Bool
				if pass == 0 {
					keep0 = true
				} else {
					keep0 = prevStd0 <= 1e-6 || abs(p0 - prevMean0) <= sigmaK * prevStd0
				}
				if keep0 {
					sum0 += p0
					sumSq0 += p0 * p0
					cnt0 += 1
				}

				let keep1: Bool
				if pass == 0 {
					keep1 = true
				} else {
					keep1 = prevStd1 <= 1e-6 || abs(p1 - prevMean1) <= sigmaK * prevStd1
				}
				if keep1 {
					sum1 += p1
					sumSq1 += p1 * p1
					cnt1 += 1
				}

				let keep2: Bool
				if pass == 0 {
					keep2 = true
				} else {
					keep2 = prevStd2 <= 1e-6 || abs(p2 - prevMean2) <= sigmaK * prevStd2
				}
				if keep2 {
					sum2 += p2
					sumSq2 += p2 * p2
					cnt2 += 1
				}
			}

			if cnt0 == 0 {
				mean[base] = 0.0
				std[base] = 0.0
			} else {
				let n0 = Float(cnt0)
				let m0 = sum0 / n0
				let v0 = max(sumSq0 / n0 - m0 * m0, 0.0)
				mean[base] = m0
				std[base] = sqrt(v0)
			}

			if cnt1 == 0 {
				mean[base + 1] = 0.0
				std[base + 1] = 0.0
			} else {
				let n1 = Float(cnt1)
				let m1 = sum1 / n1
				let v1 = max(sumSq1 / n1 - m1 * m1, 0.0)
				mean[base + 1] = m1
				std[base + 1] = sqrt(v1)
			}

			if cnt2 == 0 {
				mean[base + 2] = 0.0
				std[base + 2] = 0.0
			} else {
				let n2 = Float(cnt2)
				let m2 = sum2 / n2
				let v2 = max(sumSq2 / n2 - m2 * m2, 0.0)
				mean[base + 2] = m2
				std[base + 2] = sqrt(v2)
			}
		}
	}

	var outRaw = [UInt8](repeating: 0, count: width * height * 3)
	for idx in 0..<nPix {
		let base = idx * 3
		outRaw[base] = UInt8(max(0, min(255, Int(mean[base]))))
		outRaw[base + 1] = UInt8(max(0, min(255, Int(mean[base + 1]))))
		outRaw[base + 2] = UInt8(max(0, min(255, Int(mean[base + 2]))))
	}

	return RgbImage(width: width, height: height, raw: outRaw)
}

func stackImagesSigmaClip(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ k: Float,
	_ iters: UInt32
) throws -> RgbImage? {
	// 画素ごとにシグマクリップして外れ値を抑えた平均スタックを行う。
	if paths.isEmpty || paths.count != transforms.count {
		return nil
	}

	guard let (width, height) = try validateImageDimensions(paths) else {
		return nil
	}
	guard let images = try loadRgbImages(paths) else {
		return nil
	}
	let warpMaps = try transforms.map { t in
		try buildWarpMap(width, height, t)
	}
	let imageBuffers = images.map { img in
		img.raw
	}
	let stride = width * 3

	let nPix = width * height
	var mean = [Float](repeating: 0.0, count: nPix * 3)
	var std = [Float](repeating: 0.0, count: nPix * 3)
	let passes = max(iters, 1)

	// 反復ごとにシグマクリップ判定を更新する。画像ロードと座標変換は事前計算済み。
	for pass in 0..<Int(passes) {
		for idx in 0..<nPix {
			let base = idx * 3
			let prevMean0 = mean[base]
			let prevMean1 = mean[base + 1]
			let prevMean2 = mean[base + 2]
			let prevStd0 = std[base]
			let prevStd1 = std[base + 1]
			let prevStd2 = std[base + 2]

			var sum0: Float = 0.0
			var sum1: Float = 0.0
			var sum2: Float = 0.0
			var sumSq0: Float = 0.0
			var sumSq1: Float = 0.0
			var sumSq2: Float = 0.0
			var cnt0: UInt16 = 0
			var cnt1: UInt16 = 0
			var cnt2: UInt16 = 0

			for frameIdx in 0..<imageBuffers.count {
				let sample = warpMaps[frameIdx][idx]
				if sample.x0 == INVALID_WARP_X {
					continue
				}

				let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)

				let keep0: Bool
				if pass == 0 {
					keep0 = true
				} else {
					keep0 = prevStd0 <= 1e-6 || abs(p0 - prevMean0) <= k * prevStd0
				}
				if keep0 {
					sum0 += p0
					sumSq0 += p0 * p0
					cnt0 += 1
				}

				let keep1: Bool
				if pass == 0 {
					keep1 = true
				} else {
					keep1 = prevStd1 <= 1e-6 || abs(p1 - prevMean1) <= k * prevStd1
				}
				if keep1 {
					sum1 += p1
					sumSq1 += p1 * p1
					cnt1 += 1
				}

				let keep2: Bool
				if pass == 0 {
					keep2 = true
				} else {
					keep2 = prevStd2 <= 1e-6 || abs(p2 - prevMean2) <= k * prevStd2
				}
				if keep2 {
					sum2 += p2
					sumSq2 += p2 * p2
					cnt2 += 1
				}
			}

			if cnt0 == 0 {
				mean[base] = 0.0
				std[base] = 0.0
			} else {
				let n0 = Float(cnt0)
				let m0 = sum0 / n0
				let v0 = max(sumSq0 / n0 - m0 * m0, 0.0)
				mean[base] = m0
				std[base] = sqrt(v0)
			}

			if cnt1 == 0 {
				mean[base + 1] = 0.0
				std[base + 1] = 0.0
			} else {
				let n1 = Float(cnt1)
				let m1 = sum1 / n1
				let v1 = max(sumSq1 / n1 - m1 * m1, 0.0)
				mean[base + 1] = m1
				std[base + 1] = sqrt(v1)
			}

			if cnt2 == 0 {
				mean[base + 2] = 0.0
				std[base + 2] = 0.0
			} else {
				let n2 = Float(cnt2)
				let m2 = sum2 / n2
				let v2 = max(sumSq2 / n2 - m2 * m2, 0.0)
				mean[base + 2] = m2
				std[base + 2] = sqrt(v2)
			}
		}
	}

	var outRaw = [UInt8](repeating: 0, count: width * height * 3)
	for idx in 0..<nPix {
		let base = idx * 3
		outRaw[base] = UInt8(max(0, min(255, Int(mean[base]))))
		outRaw[base + 1] = UInt8(max(0, min(255, Int(mean[base + 1]))))
		outRaw[base + 2] = UInt8(max(0, min(255, Int(mean[base + 2]))))
	}

	return RgbImage(width: width, height: height, raw: outRaw)
}

// トリム率に基づき採用するフレームインデックスを返す。
private func selectTrimmedIndices(_ metrics: [FrameMetrics], _ trimRatio: Float) throws -> [Int]? {
	if metrics.isEmpty {
		return nil
	}

	// score の両端を trim_ratio 分だけ捨てて中央帯のインデックスを返す。
	var pairs: [(Float, Int)] = metrics.enumerated().map { i, m in
		(m.score, i)
	}
	pairs.sort(by: { a, b in
		let av = a.0
		let bv = b.0
		if av.isNaN || bv.isNaN {
			return false
		}
		return av < bv
	})

	let n = pairs.count
	let clampedRatio = max(0.0, min(0.45, trimRatio))
	let trim = Int((Float(n) * clampedRatio).rounded(.down))
	let start = min(trim, n - 1)
	let end = max(n - trim, start + 1)

	return Array(pairs[start..<end].map { $0.1 })
}

// 指定インデックスのフレームだけを使って平均スタックする。
private func stackImagesAverageOnIndices(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ selected: [Int]
) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count || selected.isEmpty {
		return nil
	}

	for i in selected {
		if i < 0 || i >= paths.count {
			return nil
		}
	}

	guard let (width, height) = try validateImageDimensions(paths) else {
		return nil
	}
	guard let images = try loadRgbImages(paths) else {
		return nil
	}
	let warpMaps = try transforms.map { t in
		try buildWarpMap(width, height, t)
	}

	let stride = width * 3
	let imageBuffers = images.map { img in
		img.raw
	}

	let nPix = width * height
	var outRaw = [UInt8](repeating: 0, count: nPix * 3)
	for idx in 0..<nPix {
		var sum0: Float = 0.0
		var sum1: Float = 0.0
		var sum2: Float = 0.0
		var cnt: UInt16 = 0

		for frameIdx in selected {
			let sample = warpMaps[frameIdx][idx]
			if sample.x0 == INVALID_WARP_X {
				continue
			}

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

func stackImagesTrimmedMean(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ metrics: [FrameMetrics],
	_ trimRatio: Float
) throws -> RgbImage? {
	/// スコア両端を除外したフレーム群で平均スタックする。
	guard let selected = try selectTrimmedIndices(metrics, trimRatio) else {
		return nil
	}
	return try stackImagesAverageOnIndices(paths, transforms, selected)
}

// スコア中央値付近の帯域を使って中央値近似スタックを行う。
func stackImagesMedianApprox(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ metrics: [FrameMetrics],
	_ middleRatio: Float
) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count || paths.count != metrics.count {
		return nil
	}

	/// スコア中央値近傍のフレーム帯を選んで平均し、中央値的な頑健性を近似する。
	var pairs: [(Float, Int)] = metrics.enumerated().map { (i, m) in
		(m.score, i)
	}
	pairs.sort { a, b in
		let av = a.0
		let bv = b.0
		if av.isNaN || bv.isNaN {
			return false
		}
		return av < bv
	}

	let n = pairs.count
	let ratio = max(0.1, min(1.0, middleRatio))
	let band = max(1, min(n, Int((Float(n) * ratio).rounded())))
	let start = max(n - band, 0) / 2
	let selected = Array(pairs[start..<(start + band)].map { $0.1 })

	return try stackImagesAverageOnIndices(paths, transforms, selected)
}

// 画素ごとの最大値を採用する最大値スタックを行う。
func stackImagesMax(_ paths: [String], _ transforms: [SimilarityTransform]) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count {
		return nil
	}

	guard let (width, height) = try validateImageDimensions(paths) else {
		return nil
	}
	guard let images = try loadRgbImages(paths) else {
		return nil
	}

	let warpMaps = try transforms.map { t in
		try buildWarpMap(width, height, t)
	}
	let imageBuffers = images.map { img in
		img.raw
	}
	let stride = width * 3

	let nPix = width * height
	var outRaw = [UInt8](repeating: 0, count: nPix * 3)
	for idx in 0..<nPix {
		var best0: Float = 0.0
		var best1: Float = 0.0
		var best2: Float = 0.0

		for frameIdx in 0..<imageBuffers.count {
			let sample = warpMaps[frameIdx][idx]
			if sample.x0 == INVALID_WARP_X {
				continue
			}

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

// トリム平均と最大値を混合してパーセンタイル風の見た目を作る。
func stackImagesPercentileMix(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ metrics: [FrameMetrics],
	_ p: Float,
	_ trimRatio: Float
) throws -> RgbImage? {
	/// 中央寄り平均画像と最大値画像を混合し、ハイライト保持を調整する。
	guard let meanImg = try stackImagesTrimmedMean(paths, transforms, metrics, trimRatio) else {
		return nil
	}
	guard let maxImg = try stackImagesMax(paths, transforms) else {
		return nil
	}

	if meanImg.width != maxImg.width || meanImg.height != maxImg.height {
		return nil
	}

	let alpha = max(0.0, min(0.35, (p - 0.5) / 0.48))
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

// スコアのシグマクリップでフレーム選別して平均スタックする。
func stackImagesSigmaClipMean(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ metrics: [FrameMetrics],
	_ sigmaScoreK: Float
) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count || paths.count != metrics.count {
		return nil
	}

	/// スコアのシグマクリップでフレーム選別して平均スタックする。
	let n = Float(metrics.count)
	let mu = metrics.reduce(Float(0.0)) { partial, m in
		partial + m.score
	} / n
	let variance = metrics.reduce(Float(0.0)) { partial, m in
		let d = m.score - mu
		return partial + d * d
	} / n
	let sigma = sqrt(variance)

	let selected: [Int]
	if sigma <= 1e-6 {
		selected = Array(0..<metrics.count)
	} else {
		selected = metrics.enumerated().filter { _, m in
			abs(m.score - mu) <= sigmaScoreK * sigma
		}.map { i, _ in
			i
		}
	}

	if selected.isEmpty {
		return try stackImagesAverage(paths, transforms)
	}

	return try stackImagesAverageOnIndices(paths, transforms, selected)
}

private func stackImagesWeighted(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ weights: [Float]
) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count || paths.count != weights.count {
		return nil
	}

	guard let (width, height) = try validateImageDimensions(paths) else {
		return nil
	}
	guard let images = try loadRgbImages(paths) else {
		return nil
	}
	let warpMaps = try transforms.map { t in
		try buildWarpMap(width, height, t)
	}

	let stride = width * 3
	let imageBuffers = images.map { img in
		img.raw
	}

	let nPix = width * height
	var outRaw = [UInt8](repeating: 0, count: nPix * 3)
	for idx in 0..<nPix {
		var sum0: Float = 0.0
		var sum1: Float = 0.0
		var sum2: Float = 0.0
		var wsum: Float = 0.0

		for frameIdx in 0..<imageBuffers.count {
			let w = weights[frameIdx]
			if w <= 0.0 {
				continue
			}

			let sample = warpMaps[frameIdx][idx]
			if sample.x0 == INVALID_WARP_X {
				continue
			}

			let (p0, p1, p2) = sampleBilinearFromWarp(imageBuffers[frameIdx], stride, sample)
			sum0 += p0 * w
			sum1 += p1 * w
			sum2 += p2 * w
			wsum += w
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

func stackImagesWeightedMean(
	_ paths: [String],
	_ transforms: [SimilarityTransform],
	_ metrics: [FrameMetrics],
	_ beta: Float,
	_ gamma: Float
) throws -> RgbImage? {
	if paths.isEmpty || paths.count != transforms.count || paths.count != metrics.count {
		return nil
	}

	var scores = metrics.map { m in
		m.score
	}
	scores.sort { a, b in
		if a.isNaN || b.isNaN {
			return false
		}
		return a < b
	}
	let sMed = max(scores[scores.count / 2], 1e-6)

	let bMax = max(metrics.reduce(Float(0.0)) { acc, m in
		max(acc, m.starScore)
	}, 1e-6)

	/// 明るさ偏差と星スコアから重みを作り、寄与度を画素合成へ反映する。
	let weights = metrics.map { m in
		let termS = 1.0 / (1.0 + beta * abs(m.score - sMed) / sMed)
		let termB = 1.0 + gamma * min(m.starScore / bMax, 1.0)
		return max(0.0, min(4.0, termS * termB))
	}

	return try stackImagesWeighted(paths, transforms, weights)
}

func loadGroundMask(_ path: String) throws -> GrayImage {
	return try decodeLumaImage(path: path)
}

// マスクを近傍平均して境界をなだらかにする。
private func featherMask(_ mask: GrayImage, _ radius: UInt32) throws -> GrayImage {
	let w = mask.width
	let h = mask.height
	let r = Int(radius)

	if w <= 0 || h <= 0 {
		return GrayImage(width: max(w, 0), height: max(h, 0), luma: [])
	}

	var integral = [UInt32](repeating: 0, count: (w + 1) * (h + 1))

	// 積分画像作成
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

func compositeSkyAndGround(
	_ sky: RgbImage,
	_ ground: RgbImage,
	_ groundMask: GrayImage,
	_ groundFeather: UInt32
) throws -> RgbImage? {
	if sky.width != ground.width
		|| sky.height != ground.height
		|| sky.width != groundMask.width
		|| sky.height != groundMask.height {
		return nil
	}

	/// 地上マスクの値をアルファとして、空スタックと地上スタックを合成する。
	let soft: GrayImage
	if groundFeather == 0 {
		soft = groundMask
	} else {
		soft = try featherMask(groundMask, groundFeather)
	}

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

func run(_ args: Args) throws {
	// 重い処理に入る前に、入力セットの条件を確認する。
	let paths = try collectImages(args.inputDir, args.maxImages)
	if paths.count < 2 {
		throw StarStackError.runtimeError("Need at least 2 images for stacking")
	}

	let referenceIndex = try findReferenceIndex(paths, args.referenceImage)

	let (w, h) = try imageDimensions(path: paths[referenceIndex])
	for p in paths {
		let (pw, ph) = try imageDimensions(path: p)
		if pw != w || ph != h {
			throw StarStackError.runtimeError("All input images must have the same dimensions")
		}
	}

	let (referenceWidth, referenceHeight) = (w, h)

	let referenceStars = try loadReferenceStarsJson(
		args.referenceStars,
		referenceWidth,
		referenceHeight
	)
	print("[\(referenceIndex)] \(referenceStars.count) reference stars")

	let lumaImages = try loadLumaImages(paths)

	// 選択した基準フレームに対する空側の位置合わせ変換を推定する。
	var transforms = Array(repeating: SimilarityTransform.identity(), count: paths.count)

	let referenceImage = lumaImages[referenceIndex]
	var prior = SimilarityTransform.identity()
	if referenceIndex + 1 < paths.count {
		for i in (referenceIndex + 1)..<paths.count {
			let img = lumaImages[i]
			let t = try estimateSimilarityFromReferenceStars(
				referenceImage,
				img,
				referenceStars: referenceStars,
				prior: prior,
				searchRadius: args.searchRadius,
				matchMinPeak: args.matchMinPeak
			)
			print("[\(i)] transform a=\(String(format: "%.6f", t.a)) b=\(String(format: "%.6f", t.b)) tx=\(String(format: "%.3f", t.tx)) ty=\(String(format: "%.3f", t.ty))")
			transforms[i] = t
			prior = t
		}
	}

	prior = SimilarityTransform.identity()
	if referenceIndex > 0 {
		for i in stride(from: referenceIndex - 1, through: 0, by: -1) {
			let img = lumaImages[i]
			let t = try estimateSimilarityFromReferenceStars(
				referenceImage,
				img,
				referenceStars: referenceStars,
				prior: prior,
				searchRadius: args.searchRadius,
				matchMinPeak: args.matchMinPeak
			)
			print("[\(i)] transform a=\(String(format: "%.6f", t.a)) b=\(String(format: "%.6f", t.b)) tx=\(String(format: "%.3f", t.tx)) ty=\(String(format: "%.3f", t.ty))")
			transforms[i] = t
			prior = t
		}
	}

	let metrics: [FrameMetrics]?
	if stackModeUsesMetrics(args.stackMode) {
		guard let computed = try estimateFrameMetricsFromLuma(lumaImages, transforms, referenceStars) else {
			throw StarStackError.runtimeError("Failed to compute frame metrics")
		}
		metrics = computed
	} else {
		metrics = nil
	}

	// 地上スタックは恒等変換を使い、地上物の安定性を保つ。
	let groundTransforms = Array(repeating: SimilarityTransform.identity(), count: paths.count)
	let groundMetrics: [FrameMetrics]?
	if stackModeUsesMetrics(args.groundStackMode) {
		guard let computed = try estimateFrameMetricsFromLuma(lumaImages, groundTransforms, referenceStars) else {
			throw StarStackError.runtimeError("Failed to compute ground frame metrics")
		}
		groundMetrics = computed
	} else {
		groundMetrics = nil
	}

	// 外部で用意した空/地上マスクを読み込む。
	let groundMask = try loadGroundMask(args.groundMask)
	if groundMask.width != referenceWidth || groundMask.height != referenceHeight {
		throw StarStackError.runtimeError(
			"Ground mask dimensions must match reference image: mask=\(groundMask.width)x\(groundMask.height), reference=\(referenceWidth)x\(referenceHeight)"
		)
	}
	print("Loaded ground mask from \(args.groundMask)")

	// 空は星合わせ後にスタックする。
	let skyStackOptional: RgbImage?
	switch args.stackMode {
	case .average:
		skyStackOptional = try stackImagesAverage(paths, transforms)
	case .sigmaClip:
		skyStackOptional = try stackImagesSigmaClip(paths, transforms, args.sigmaClipK, args.sigmaClipIters)
	case .mean:
		guard let m = metrics else {
			throw StarStackError.runtimeError("internal error: sky metrics missing for selected stack_mode")
		}
		skyStackOptional = try stackImagesTrimmedMean(paths, transforms, m, args.trimRatio)
	case .median:
		guard let m = metrics else {
			throw StarStackError.runtimeError("internal error: sky metrics missing for selected stack_mode")
		}
		skyStackOptional = try stackImagesMedianApprox(paths, transforms, m, args.middleRatio)
	case .max:
		skyStackOptional = try stackImagesMax(paths, transforms)
	case .percentile:
		guard let m = metrics else {
			throw StarStackError.runtimeError("internal error: sky metrics missing for selected stack_mode")
		}
		skyStackOptional = try stackImagesPercentileMix(paths, transforms, m, args.percentileP, args.trimRatio)
	case .sigmaClipMean:
		guard let m = metrics else {
			throw StarStackError.runtimeError("internal error: sky metrics missing for selected stack_mode")
		}
		skyStackOptional = try stackImagesSigmaClipMean(paths, transforms, m, args.sigmaScoreK)
	case .weightedMean:
		guard let m = metrics else {
			throw StarStackError.runtimeError("internal error: sky metrics missing for selected stack_mode")
		}
		skyStackOptional = try stackImagesWeightedMean(paths, transforms, m, args.weightBeta, args.weightGamma)
	}
	guard let skyStack = skyStackOptional else {
		throw StarStackError.runtimeError("Sky stacking failed due to inconsistent inputs/mode parameters")
	}

	// 地上は星合わせなしでスタックする。
	let groundStackOptional: RgbImage?
	switch args.groundStackMode {
	case .average:
		groundStackOptional = try stackImagesAverage(paths, groundTransforms)
	case .sigmaClip:
		groundStackOptional = try stackImagesSigmaClip(paths, groundTransforms, args.sigmaClipK, args.sigmaClipIters)
	case .mean:
		guard let m = groundMetrics else {
			throw StarStackError.runtimeError("internal error: ground metrics missing for selected ground_stack_mode")
		}
		groundStackOptional = try stackImagesTrimmedMean(paths, groundTransforms, m, args.trimRatio)
	case .median:
		guard let m = groundMetrics else {
			throw StarStackError.runtimeError("internal error: ground metrics missing for selected ground_stack_mode")
		}
		groundStackOptional = try stackImagesMedianApprox(paths, groundTransforms, m, args.middleRatio)
	case .max:
		groundStackOptional = try stackImagesMax(paths, groundTransforms)
	case .percentile:
		guard let m = groundMetrics else {
			throw StarStackError.runtimeError("internal error: ground metrics missing for selected ground_stack_mode")
		}
		groundStackOptional = try stackImagesPercentileMix(paths, groundTransforms, m, args.percentileP, args.trimRatio)
	case .sigmaClipMean:
		guard let m = groundMetrics else {
			throw StarStackError.runtimeError("internal error: ground metrics missing for selected ground_stack_mode")
		}
		groundStackOptional = try stackImagesSigmaClipMean(paths, groundTransforms, m, args.sigmaScoreK)
	case .weightedMean:
		guard let m = groundMetrics else {
			throw StarStackError.runtimeError("internal error: ground metrics missing for selected ground_stack_mode")
		}
		groundStackOptional = try stackImagesWeightedMean(paths, groundTransforms, m, args.weightBeta, args.weightGamma)
	}
	guard let groundStack = groundStackOptional else {
		throw StarStackError.runtimeError("Ground stacking failed due to inconsistent inputs/mode parameters")
	}

	// マスク境界をフェザーしつつ空と地上の結果を合成する。
	guard let stacked = try compositeSkyAndGround(skyStack, groundStack, groundMask, args.groundFeather) else {
		throw StarStackError.runtimeError("Failed compositing sky and ground")
	}
	let parent = URL(fileURLWithPath: args.output).deletingLastPathComponent().path
	if !parent.isEmpty {
		try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
	}

	try stacked.save(args.output)
	print("Saved composite image to \(args.output)")
}

do {
	let args = try CliParser.parse()
	try run(args)
	print("Completed")
} catch {
	fputs("\(error.localizedDescription)\n", stderr)
	exit(1)
}
