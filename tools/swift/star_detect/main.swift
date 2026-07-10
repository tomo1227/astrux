#!/usr/bin/env swift

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct DogParams {
	// 小さい方のガウシアンの標準偏差
	var sigmaSmall: Float = 1.0
	// 大きい方のガウシアンの標準偏差
	var sigmaLarge: Float = 2.2
	// 星として採用するDoG応答の閾値
	var threshold: Float = 0.03
	// 検出点同士の最小距離（近い点は1つにまとめる）
	var minDistance: UInt32 = 4
}

struct Cli {
	// 入力画像のパス（単一画像）
	let input: String
	// 出力画像のパス
	let output: String
	// 検出結果をJSONで保存するパス（任意）
	let outputJson: String?
	// 出力画像に描画する点の半径
	let dotRadius: UInt32
	// 検出時のみ画像を縮小する最大サイズ（描画は元画像に対して行う）
	let maxDimension: UInt32?
	let dog: DogParams
}

struct GrayImageF32 {
	let width: UInt32
	let height: UInt32
	let data: [Float]

	static func fromLuma8(width: UInt32, height: UInt32, luma: [UInt8]) -> Self {
		let expectedCount = Int(width * height)
		precondition(luma.count == expectedCount, "luma count must match width * height")

		let data = luma.map { Float($0) / 255.0 }
		return Self(width: width, height: height, data: data)
	}

	func index(_ x: UInt32, _ y: UInt32) -> Int {
		Int(y * width + x)
	}

	// 指定座標が範囲外なら最も近い有効座標へクランプして値を返す
	func getClamped(_ x: Int32, _ y: Int32) -> Float {
		let cx = UInt32(Swift.max(0, Swift.min(Int32(width) - 1, x)))
		let cy = UInt32(Swift.max(0, Swift.min(Int32(height) - 1, y)))
		return data[index(cx, cy)]
	}
}

struct StarDetection {
	let x: Float
	let y: Float
	let response: Float
}

struct RGBImage {
	let width: Int
	let height: Int
	var rgba: [UInt8]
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
	guard let nsImage = NSImage(contentsOfFile: path) else {
		throw StarDetectError.imageLoadFailed(path)
	}
	var rect = CGRect(origin: .zero, size: nsImage.size)
	guard let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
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

struct StarDetectionJson: Codable {
	let x: Float
	let y: Float
	let response: Float
}

struct StarDetectionsFile: Codable {
	let stars: [StarDetectionJson]
}

func saveDetectionsJSON(path: String, detections: [StarDetection]) throws {
	let stars = detections.map {
		StarDetectionJson(x: $0.x, y: $0.y, response: $0.response)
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

func gaussianKernel1D(_ sigma: Float) throws -> [Float] {
	if sigma <= 0 {
		throw StarDetectError.invalidArguments("sigma must be positive")
	}

	let radius = max(1, Int((sigma * 3.0).rounded(.up)))
	let kernelSize = radius * 2 + 1
	var kernel: [Float] = []
	kernel.reserveCapacity(kernelSize)
	var norm: Float = 0.0

	for i in (-radius)...radius {
		let x = Float(i)
		// ガウス関数
		let v = exp(-x * x / (2.0 * sigma * sigma))
		kernel.append(v)
		norm += v
	}

	for i in 0..<kernel.count {
		kernel[i] /= norm
	}

	return kernel
}

func gaussianBlur(_ image: GrayImageF32, sigma: Float) throws -> [Float] {
	if sigma <= 0.0 {
		return image.data
	}

	let kernel = try gaussianKernel1D(sigma)
	let radius = Int32(kernel.count / 2)

	var temp = [Float](repeating: 0.0, count: image.data.count)
	var out = [Float](repeating: 0.0, count: image.data.count)

	for y in 0..<image.height {
		for x in 0..<image.width {
			var sum: Float = 0.0
			for (kIdx, k) in kernel.enumerated() {
				let dx = Int32(kIdx) - radius
				sum += image.getClamped(Int32(x) + dx, Int32(y)) * k
			}
			temp[image.index(x, y)] = sum
		}
	}

	for y in 0..<image.height {
		for x in 0..<image.width {
			var sum: Float = 0.0
			for (kIdx, k) in kernel.enumerated() {
				let dy = Int32(kIdx) - radius
				let sy = UInt32(Swift.max(0, Swift.min(Int32(image.height) - 1, Int32(y) + dy)))
				sum += temp[image.index(x, sy)] * k
			}
			out[image.index(x, y)] = sum
		}
	}

	return out
}

func localStdMap(_ dog: [Float], width: UInt32, height: UInt32, radius: UInt32) throws -> [Float] {
	let w = Int(width)
	let h = Int(height)
	guard w > 0, h > 0, dog.count == w * h else {
		throw StarDetectError.invalidArguments("localStdMap: invalid input size")
	}

	let iw = w + 1
	var integral = [Double](repeating: 0.0, count: (h + 1) * (w + 1))
	var integralSq = [Double](repeating: 0.0, count: (h + 1) * (w + 1))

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

	var out = [Float](repeating: 0.0, count: dog.count)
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
			out[y * w + x] = Float(sqrt(max(0.0, variance)))
		}
	}

	return out
}

func passesEdgeRejection(_ dog: [Float], width: UInt32, x: UInt32, y: UInt32, edgeRatioMax: Float) throws -> Bool {
	guard width > 0, edgeRatioMax > 0 else {
		return false
	}

	let idx: (UInt32, UInt32) -> Int = { xx, yy in
		Int(yy * width + xx)
	}

	let c = dog[idx(x, y)]
	let dxx = dog[idx(x + 1, y)] - 2.0 * c + dog[idx(x - 1, y)]
	let dyy = dog[idx(x, y + 1)] - 2.0 * c + dog[idx(x, y - 1)]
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
	let maxScore = ((edgeRatioMax + 1.0) * (edgeRatioMax + 1.0)) / edgeRatioMax
	return score <= maxScore
}

func localProminence(_ dog: [Float], width: UInt32, x: UInt32, y: UInt32) throws -> Float {
	let idx: (UInt32, UInt32) -> Int = { xx, yy in
		Int(yy * width + xx)
	}
	let center = dog[idx(x, y)]

	var sum: Float = 0.0
	var n: Float = 0.0
	for ny in (y - 1)...(y + 1) {
		for nx in (x - 1)...(x + 1) {
			if nx == x && ny == y {
				continue
			}
			sum += dog[idx(nx, ny)]
			n += 1.0
		}
	}

	return center - (sum / n)
}

func nonMaximumSuppression(_ candidates: [StarDetection], minDistance: UInt32) throws -> [StarDetection] {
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

func filterIsolatedDetections(_ detections: [StarDetection], isolationRadius: UInt32, minNeighborStars: Int) throws -> [StarDetection] {
	if detections.isEmpty || minNeighborStars == 0 {
		return detections
	}

	let r2 = Int64(isolationRadius) * Int64(isolationRadius)
	var keep = [Bool](repeating: false, count: detections.count)

	for i in 0..<detections.count {
		var neighbors = 0
		for j in 0..<detections.count {
			if i == j {
				continue
			}

			let ix = Int64(detections[i].x.rounded())
			let iy = Int64(detections[i].y.rounded())
			let jx = Int64(detections[j].x.rounded())
			let jy = Int64(detections[j].y.rounded())
			let dx = ix - jx
			let dy = iy - jy
			if dx * dx + dy * dy <= r2 {
				neighbors += 1
				if neighbors >= minNeighborStars {
					keep[i] = true
					break
				}
			}
		}
	}

	return detections.enumerated().compactMap { i, d in
		keep[i] ? d : nil
	}
}

func detectStarsDoG(in image: GrayImageF32, params: DogParams) throws -> [StarDetection] {
	let sigmaSmall = params.sigmaSmall
	let sigmaLarge = params.sigmaLarge
	let threshold = params.threshold
	let minDistance = params.minDistance

	let width = image.width
	let height = image.height

	let EDGE_RATIO_MAX: Float = 8.0
	let PROMINENCE_FACTOR: Float = 0.6
	let LOCAL_STD_RADIUS: UInt32 = 3
	let MIN_SNR: Float = 2.8
	// 孤立点除去の半径
	let ISOLATION_RADIUS: UInt32 = 28
	// 孤立点とみなすための最小近傍星数
	let MIN_NEIGHBOR_STARS = 3
	// フィルタが強すぎて星がほぼ消える場合に残す最小数
	let MIN_FILTERED_KEEP = 3

	let blurredSmall = try gaussianBlur(image, sigma: sigmaSmall)
	let blurredLarge = try gaussianBlur(image, sigma: sigmaLarge)

	let dog = zip(blurredSmall, blurredLarge).map { s, l in s - l }

	// DoG画像の各画素について、周辺の局所標準偏差(ノイズ量)を前計算しておく
	let localStd = try localStdMap(dog, width: width, height: height, radius: LOCAL_STD_RADIUS)

	// 条件を満たした星候補を一時的に貯める
	var candidates: [StarDetection] = []

	// 3x3近傍を使うため、画像が小さすぎる場合は検出不能として空で返す
	if width < 3 || height < 3 {
		return candidates
	}

	// 境界1pxを除いた内部画素を走査
	for y in 1..<(height - 1) {
		for x in 1..<(width - 1) {
			let idx = Int(y * width + x)
			let value = dog[idx]

			// DoGの値がしきい値未満なら候補外
			if value < threshold {
				continue
			}

			// 局所標準偏差で正規化したSNRを計算（ゼロ割防止で微小値を加算）
			let snr = value / (localStd[idx] + 1e-6)
			if snr < MIN_SNR {
				continue
			}

			// 線状エッジ上の反応を除去（角/点状ピークを優先）
			if !(try passesEdgeRejection(dog, width: width, x: x, y: y, edgeRatioMax: EDGE_RATIO_MAX)) {
				continue
			}

			// 周囲8近傍平均との差（prominence）が小さい弱いピークを除外
			if try localProminence(dog, width: width, x: x, y: y) < threshold * PROMINENCE_FACTOR {
				continue
			}

			// 3x3近傍で厳密な局所最大かを確認
			var isLocalMax = true
			for ny in (y - 1)...(y + 1) {
				for nx in (x - 1)...(x + 1) {
					if nx == x && ny == y {
						continue
					}

					let nIdx = Int(ny * width + nx)
					if dog[nIdx] >= value {
						isLocalMax = false
						break
					}
				}
				if !isLocalMax {
					break
				}
			}

			// 条件を全通過した点を候補として追加
			if isLocalMax {
				candidates.append(StarDetection(x: Float(x), y: Float(y), response: value))
			}
		}
	}

	// 候補同士が近すぎる場合は応答の強い方を残す（NMS）
	let selected = try nonMaximumSuppression(candidates, minDistance: minDistance)

	// 孤立点を誤検知として除外する（周辺に一定数の星候補がある点を優先）
	let filtered = try filterIsolatedDetections(
		selected,
		isolationRadius: ISOLATION_RADIUS,
		minNeighborStars: MIN_NEIGHBOR_STARS
	)

	// フィルタが強すぎて星がほぼ消える場合はNMS結果を採用する
	if filtered.count >= MIN_FILTERED_KEEP {
		return filtered
	} else {
		return selected
	}
}

func drawStarPoints(on image: inout RGBImage, detections: [StarDetection], radius: UInt32) throws {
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

func dog(image: CGImage, params: DogParams, maxDimension: UInt32?) throws -> [StarDetection] {
	// DoGのパラメータを検証
	if params.sigmaSmall >= params.sigmaLarge {
		throw StarDetectError.invalidArguments("sigma_small must be less than sigma_large")
	}

	// 必要なら検出用画像だけ縮小
	let detectImage: CGImage
	if let maxDim = maxDimension,
	   maxDim > 0,
	   (image.width > Int(maxDim) || image.height > Int(maxDim)) {
		detectImage = try resizeIfNeeded(image: image, maxDimension: maxDim).image
	} else {
		detectImage = image
	}

	// グレースケール画像へ変換し、DoG入力用のf32画像を組み立てる
	let w = detectImage.width
	let h = detectImage.height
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

	ctx.draw(detectImage, in: CGRect(x: 0, y: 0, width: w, height: h))

	var luma = [UInt8](repeating: 0, count: w * h)
	for i in 0..<(w * h) {
		let base = i * 4
		let r = Float(rgba[base + 0]) / 255.0
		let g = Float(rgba[base + 1]) / 255.0
		let b = Float(rgba[base + 2]) / 255.0
		let y = (0.299 * r + 0.587 * g + 0.114 * b) * 255.0
		luma[i] = UInt8(Swift.max(0, Swift.min(255, Int(y.rounded()))))
	}

	let grayF32 = GrayImageF32.fromLuma8(width: UInt32(w), height: UInt32(h), luma: luma)

	// DoGによる星検出
	var detections = try detectStarsDoG(in: grayF32, params: params)

	// 元画像座標へ変換
	if detectImage.width != image.width || detectImage.height != image.height {
		let sx = Float(image.width) / Float(detectImage.width)
		let sy = Float(image.height) / Float(detectImage.height)
		let maxX = Float(max(0, image.width - 1))
		let maxY = Float(max(0, image.height - 1))

		detections = detections.map { s in
			let mappedX = min(max((s.x * sx).rounded(), 0), maxX)
			let mappedY = min(max((s.y * sy).rounded(), 0), maxY)
			return StarDetection(x: mappedX, y: mappedY, response: s.response)
		}
	}

	return detections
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
		print("Saved output to \(cli.output)")
	} catch StarDetectError.invalidArguments(let message) where message == "help requested" {
		exit(0)
	} catch {
		fputs("Error: \(error.localizedDescription)\n", stderr)
		exit(1)
	}
}

run()
