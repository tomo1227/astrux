#!/usr/bin/env swift

import Foundation
import ImageIO
import CoreGraphics

struct GrayImage {
	let width: Int
	let height: Int
	let luma: [UInt8]

	func save(_ path: String) throws {
		if width < 0 || height < 0 {
			throw GroundDetectError.runtimeError("invalid image size")
		}
		if luma.count != width * height {
			throw GroundDetectError.runtimeError("invalid luma buffer length")
		}

		let url = URL(fileURLWithPath: path)
		let parentDir = url.deletingLastPathComponent()
		do {
			try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
		} catch {
			throw GroundDetectError.runtimeError("failed to create output directory: \(parentDir.path)")
		}

		let colorSpace = CGColorSpaceCreateDeviceGray()
		let bytesPerRow = width
		let data = Data(luma)
		guard let provider = CGDataProvider(data: data as CFData) else {
			throw GroundDetectError.runtimeError("failed to create data provider")
		}

		guard let cgImage = CGImage(
			width: width,
			height: height,
			bitsPerComponent: 8,
			bitsPerPixel: 8,
			bytesPerRow: bytesPerRow,
			space: colorSpace,
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
			provider: provider,
			decode: nil,
			shouldInterpolate: false,
			intent: .defaultIntent
		) else {
			throw GroundDetectError.runtimeError("failed to create grayscale image")
		}

		guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
			throw GroundDetectError.runtimeError("failed to create image destination")
		}

		CGImageDestinationAddImage(destination, cgImage, nil)
		if !CGImageDestinationFinalize(destination) {
			throw GroundDetectError.runtimeError("failed to write image: \(path)")
		}
	}
}

struct GrayImageF32 {
	let width: Int
	let height: Int
	let pixels: [Float]

	static func fromLuma8(_ image: GrayImage) -> GrayImageF32 {
		let px = image.luma.map { Float($0) / 255.0 }
		return GrayImageF32(width: image.width, height: image.height, pixels: px)
	}
}

struct StarDetection {
	let x: UInt32
	let y: UInt32
	let response: Float
}

struct StarPoint {
	let x: UInt32
	let y: UInt32
	let intensity: Float
}

private struct StarDetectionJsonEntry: Decodable {
	let x: Float
	let y: Float
	let response: Float
}

private struct StarDetectionJsonFile: Decodable {
	let stars: [StarDetectionJsonEntry]
}

struct GroundMaskOptions {
	let analysisMaxDimension: UInt32
	let gridCellSize: UInt32?
	let sigmaSmall: Float
	let sigmaLarge: Float
	let starThreshold: Float
	let minDistance: UInt32

	init(
		analysisMaxDimension: UInt32 = 1280,
		gridCellSize: UInt32? = nil,
		sigmaSmall: Float = 1.0,
		sigmaLarge: Float = 2.2,
		starThreshold: Float = 0.03,
		minDistance: UInt32 = 4
	) {
		self.analysisMaxDimension = analysisMaxDimension
		self.gridCellSize = gridCellSize
		self.sigmaSmall = sigmaSmall
		self.sigmaLarge = sigmaLarge
		self.starThreshold = starThreshold
		self.minDistance = minDistance
	}
}

typealias SkyMaskOptions = GroundMaskOptions

struct CellFeatures {
	let starDensity: [Float]
	let nearestStarInv: [Float]
	let edge: [Float]
	let texture: [Float]
	let gw: Int
	let gh: Int
}

struct Proto {
	let starDensity: Float
	let nearestStarInv: Float
	let edge: Float
	let texture: Float
}

func detectStarsDog(
	_ image: GrayImageF32,
	_ sigmaSmall: Float,
	_ sigmaLarge: Float,
	_ threshold: Float,
	_ minDistance: UInt32
) throws -> [StarDetection] {
	_ = image
	_ = sigmaSmall
	_ = sigmaLarge
	_ = threshold
	_ = minDistance
	throw GroundDetectError.notImplemented("detectStarsDog")
}

struct Args {
	let input: String
	let output: String
	let stars: String
	let analysisMaxDimension: UInt32
}

enum GroundDetectError: Error, LocalizedError {
	case invalidArguments(String)
	case fileReadFailed(String)
	case runtimeError(String)
	case notImplemented(String)

	var errorDescription: String? {
		switch self {
		case .invalidArguments(let message):
			return "Invalid arguments: \(message)"
		case .fileReadFailed(let path):
			return "Failed to read file: \(path)"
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
			throw GroundDetectError.invalidArguments("help requested")
		}

		guard argv.count >= 2 else {
			printUsage()
			throw GroundDetectError.invalidArguments("input and output are required")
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
				throw GroundDetectError.invalidArguments("unknown option: \(arg)")
			}
			i += 1
		}

		guard let starsPath = stars else {
			throw GroundDetectError.invalidArguments("--stars is required and must be star_detect JSON")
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
			throw GroundDetectError.invalidArguments("\(flag) must be UInt32")
		}
		return value
	}

	private static func valueAfter(flag: String, from args: [String], index: inout Int) throws -> String {
		let next = index + 1
		guard next < args.count else {
			throw GroundDetectError.invalidArguments("missing value after \(flag)")
		}
		index = next
		return args[next]
	}

	private static func printUsage() {
		let usage = """
		Usage:
		  detection-ground <input> <output> [options]

		Options:
		  <output>                         Output ground mask image path
		  --stars <path>                    Required star_detect JSON file
		  --analysis-max-dimension <u32>   Max dimension used for analysis (default: 1280)
		  --help                           show this message
		"""
		print(usage)
	}
}

private func decodeLumaImage(path: String) throws -> GrayImage {
	let url = URL(fileURLWithPath: path)
	guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
		throw GroundDetectError.fileReadFailed(path)
	}
	guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
		throw GroundDetectError.fileReadFailed(path)
	}

	let width = cgImage.width
	let height = cgImage.height
	let pixelCount = width * height

	guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
		throw GroundDetectError.runtimeError("Failed to prepare color space")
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
		throw GroundDetectError.runtimeError("Failed to create bitmap context")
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

private func resizeGrayNearest(_ image: GrayImage, _ outW: Int, _ outH: Int) -> GrayImage {
	if outW <= 0 || outH <= 0 || image.width <= 0 || image.height <= 0 {
		return GrayImage(width: max(outW, 0), height: max(outH, 0), luma: [])
	}
	if outW == image.width && outH == image.height {
		return image
	}

	var out = [UInt8](repeating: 0, count: outW * outH)
	for y in 0..<outH {
		let sy = min((y * image.height) / outH, image.height - 1)
		for x in 0..<outW {
			let sx = min((x * image.width) / outW, image.width - 1)
			out[y * outW + x] = image.luma[sy * image.width + sx]
		}
	}
	return GrayImage(width: outW, height: outH, luma: out)
}

private func resizeGrayTriangle(_ image: GrayImage, _ outW: Int, _ outH: Int) -> GrayImage {
	if outW <= 0 || outH <= 0 || image.width <= 0 || image.height <= 0 {
		return GrayImage(width: max(outW, 0), height: max(outH, 0), luma: [])
	}
	if outW == image.width && outH == image.height {
		return image
	}

	let inW = image.width
	let inH = image.height
	var out = [UInt8](repeating: 0, count: outW * outH)

	for y in 0..<outH {
		let srcY = ((Float(y) + 0.5) * Float(inH) / Float(outH)) - 0.5
		let y0 = max(0, min(inH - 1, Int(floor(srcY))))
		let y1 = max(0, min(inH - 1, y0 + 1))
		let fy = max(0.0, min(1.0, srcY - Float(y0)))

		for x in 0..<outW {
			let srcX = ((Float(x) + 0.5) * Float(inW) / Float(outW)) - 0.5
			let x0 = max(0, min(inW - 1, Int(floor(srcX))))
			let x1 = max(0, min(inW - 1, x0 + 1))
			let fx = max(0.0, min(1.0, srcX - Float(x0)))

			let p00 = Float(image.luma[y0 * inW + x0])
			let p10 = Float(image.luma[y0 * inW + x1])
			let p01 = Float(image.luma[y1 * inW + x0])
			let p11 = Float(image.luma[y1 * inW + x1])

			let v0 = p00 * (1.0 - fx) + p10 * fx
			let v1 = p01 * (1.0 - fx) + p11 * fx
			let v = v0 * (1.0 - fy) + v1 * fy
			out[y * outW + x] = UInt8(max(0, min(255, Int(v.rounded()))))
		}
	}

	return GrayImage(width: outW, height: outH, luma: out)
}

private func resizeGrayForAnalysis(_ image: GrayImage, _ maxDimension: UInt32) -> GrayImage {
	if maxDimension == 0 {
		return image
	}
	let m = Int(maxDimension)
	let longer = max(image.width, image.height)
	if longer <= m {
		return image
	}

	let scale = Float(m) / Float(longer)
	let outW = Int(Float(image.width) * scale)
	let outH = Int(Float(image.height) * scale)
	return resizeGrayTriangle(image, outW, outH)
}

private func chooseGridCellSize(_ aw: Int, _ ah: Int) throws -> UInt32 {
	let longest = UInt32(max(max(aw, ah), 0))
	let targetCells: UInt32 = 56
	return min(max(longest / targetCells, 20), 52)
}

private func accumulateStarDensity(
	_ starDensity: inout [Float],
	_ stars: [StarPoint],
	_ width: Int,
	_ height: Int,
	_ cell: UInt32
) throws {
	if stars.isEmpty {
		return
	}
	if cell == 0 || width <= 0 || height <= 0 {
		return
	}

	let w = UInt32(width)
	let h = UInt32(height)
	let gw = Int((w + cell - 1) / cell)
	let gh = Int((h + cell - 1) / cell)
	if gw <= 0 || gh <= 0 || starDensity.isEmpty {
		return
	}

	var weights = stars.map { max($0.intensity, 0.0) }
	let p95 = max(percentileF32(weights, 0.95), 1e-6)
	for i in 0..<weights.count {
		weights[i] = max(0.0, min(2.0, weights[i] / p95))
	}

	for (star, wv) in zip(stars, weights) {
		if star.x >= w || star.y >= h {
			continue
		}
		let cx = Int(star.x / cell)
		let cy = Int(star.y / cell)
		let x0 = max(cx - 1, 0)
		let x1 = min(cx + 1, gw - 1)
		let y0 = max(cy - 1, 0)
		let y1 = min(cy + 1, gh - 1)

		for yy in y0...y1 {
			for xx in x0...x1 {
				let dx = xx - cx
				let dy = yy - cy
				let d2 = Float(dx * dx + dy * dy)
				let k = exp(-d2 / 1.4)
				starDensity[gridIndex(gw, xx, yy)] += (0.35 + 0.65 * wv) * k
			}
		}
	}
}

private func accumulateNearestStarInv(
	_ nearestStarInv: inout [Float],
	_ stars: [StarPoint],
	_ width: Int,
	_ height: Int,
	_ cell: UInt32
) throws {
	if nearestStarInv.isEmpty {
		return
	}
	if cell == 0 || width <= 0 || height <= 0 {
		return
	}
	let w = UInt32(width)
	let h = UInt32(height)
	let gw = Int((w + cell - 1) / cell)
	let gh = Int((h + cell - 1) / cell)
	if stars.isEmpty || gw <= 0 || gh <= 0 {
		return
	}

	let cellF = Float(cell)
	let hMax = Float(max(h, 1) - 1)
	let wMax = Float(max(w, 1) - 1)
	for y in 0..<gh {
		let py = min((Float(y) + 0.5) * cellF, hMax)
		for x in 0..<gw {
			let px = min((Float(x) + 0.5) * cellF, wMax)
			var bestD2 = Float.infinity
			for s in stars {
				let dx = Float(s.x) - px
				let dy = Float(s.y) - py
				let d2 = dx * dx + dy * dy
				if d2 < bestD2 {
					bestD2 = d2
				}
			}
			let d = sqrt(bestD2)
			nearestStarInv[gridIndex(gw, x, y)] = 1.0 / (d + max(cellF, 1.0))
		}
	}
}

private func accumulateEdgesSobelLaplacian(
	_ raw: [UInt8],
	_ w: Int,
	_ h: Int,
	_ cell: Int,
	_ edgeSum: inout [Float],
	_ edgeCount: inout [Float]
) throws {
	if cell <= 0 || w <= 0 || h <= 0 {
		return
	}
	let gw = (w + cell - 1) / cell
	let gh = (h + cell - 1) / cell

	if w < 3 || h < 3 {
		return
	}

	for y in 1..<(h - 1) {
		let cy = min(y / cell, max(gh - 1, 0))
		for x in 1..<(w - 1) {
			let cx = min(x / cell, max(gw - 1, 0))
			let idxg = gridIndex(gw, cx, cy)

			func p(_ xx: Int, _ yy: Int) -> Int32 {
				Int32(raw[yy * w + xx])
			}
			let gx = -p(x - 1, y - 1) + p(x + 1, y - 1) - 2 * p(x - 1, y) + 2 * p(x + 1, y)
				- p(x - 1, y + 1)
				+ p(x + 1, y + 1)
			let gy = -p(x - 1, y - 1) - 2 * p(x, y - 1) - p(x + 1, y - 1)
				+ p(x - 1, y + 1)
				+ 2 * p(x, y + 1)
				+ p(x + 1, y + 1)

			let c = p(x, y)
			let lap = abs(p(x - 1, y) + p(x + 1, y) + p(x, y - 1) + p(x, y + 1) - 4 * c)

			let sobel = Float(abs(gx) + abs(gy)) / 2040.0
			let lapN = Float(lap) / 1020.0
			let e = min(0.72 * sobel + 0.28 * lapN, 1.0)
			edgeSum[idxg] += e
			edgeCount[idxg] += 1.0
		}
	}
}

private func accumulateLumaStats(
	_ raw: [UInt8],
	_ w: Int,
	_ h: Int,
	_ cell: Int,
	_ lumSum: inout [Float],
	_ lumSq: inout [Float],
	_ lumCount: inout [Float]
) throws {
	if cell <= 0 || w <= 0 || h <= 0 {
		return
	}
	let gw = (w + cell - 1) / cell
	let gh = (h + cell - 1) / cell

	for y in 0..<h {
		let cy = min(y / cell, max(gh - 1, 0))
		for x in 0..<w {
			let cx = min(x / cell, max(gw - 1, 0))
			let idxg = gridIndex(gw, cx, cy)
			let v = Float(raw[y * w + x])
			lumSum[idxg] += v
			lumSq[idxg] += v * v
			lumCount[idxg] += 1.0
		}
	}
}

private func gaussianBlurGridInPlace(_ values: inout [Float], _ gw: Int, _ gh: Int, _ sigma: Float) throws {
	if sigma <= 0.0 || values.isEmpty {
		return
	}

	let kernel = gaussianKernel1D(sigma)
	let r = kernel.count / 2
	var temp = Array(repeating: Float(0.0), count: values.count)

	for y in 0..<gh {
		for x in 0..<gw {
			var acc: Float = 0.0
			for (k, kv) in kernel.enumerated() {
				let dx = k - r
				let sx = max(0, min(gw - 1, x + dx))
				acc += values[gridIndex(gw, sx, y)] * kv
			}
			temp[gridIndex(gw, x, y)] = acc
		}
	}

	for y in 0..<gh {
		for x in 0..<gw {
			var acc: Float = 0.0
			for (k, kv) in kernel.enumerated() {
				let dy = k - r
				let sy = max(0, min(gh - 1, y + dy))
				acc += temp[gridIndex(gw, x, sy)] * kv
			}
			values[gridIndex(gw, x, y)] = acc
		}
	}
}

private func gaussianKernel1D(_ sigma: Float) -> [Float] {
	let radius = Int(max(ceil(sigma * 2.5), 1.0))
	var kernel: [Float] = []
	kernel.reserveCapacity(radius * 2 + 1)
	var norm: Float = 0.0

	for i in -radius...radius {
		let x = Float(i)
		let v = exp(-x * x / (2.0 * sigma * sigma))
		kernel.append(v)
		norm += v
	}

	for i in 0..<kernel.count {
		kernel[i] /= norm
	}
	return kernel
}

private func normalizeRobust(_ values: [Float], _ lowQ: Float, _ highQ: Float) throws -> [Float] {
	if values.isEmpty {
		return []
	}
	let lo = percentileF32(values, lowQ)
	let hi = max(percentileF32(values, highQ), lo + 1e-6)
	return values.map { max(0.0, min(1.0, ($0 - lo) / (hi - lo))) }
}

private func normalizeMinmax(_ values: [Float]) -> [Float] {
	guard let vMin = values.min(), let vMax = values.max() else {
		return []
	}
	let span = max(vMax - vMin, 1e-6)
	return values.map { ($0 - vMin) / span }
}

private func percentileF32(_ values: [Float], _ q: Float) -> Float {
	if values.isEmpty {
		return 0.0
	}
	var v = values
	v.sort { a, b in
		if a.isNaN || b.isNaN {
			return false
		}
		return a < b
	}
	let idx = Int((Float(v.count - 1) * max(0.0, min(1.0, q))).rounded())
	return v[idx]
}

private func estimateProto(_ f: CellFeatures, _ seed: [Bool]) -> Proto {
	var c: Float = 0.0
	var s0: Float = 0.0
	var s1: Float = 0.0
	var s2: Float = 0.0
	var s3: Float = 0.0
	for i in 0..<seed.count {
		if !seed[i] {
			continue
		}
		c += 1.0
		s0 += f.starDensity[i]
		s1 += f.nearestStarInv[i]
		s2 += f.edge[i]
		s3 += f.texture[i]
	}
	if c <= 0.0 {
		return Proto(
			starDensity: percentileF32(f.starDensity, 0.5),
			nearestStarInv: percentileF32(f.nearestStarInv, 0.5),
			edge: percentileF32(f.edge, 0.5),
			texture: percentileF32(f.texture, 0.5)
		)
	}
	return Proto(starDensity: s0 / c, nearestStarInv: s1 / c, edge: s2 / c, texture: s3 / c)
}

private func unaryEnergy(_ f: CellFeatures, _ i: Int, _ p: Proto) -> Float {
	let d0 = f.starDensity[i] - p.starDensity
	let d1 = f.nearestStarInv[i] - p.nearestStarInv
	let d2 = f.edge[i] - p.edge
	let d3 = f.texture[i] - p.texture
	return 1.2 * d0 * d0 + 0.9 * d1 * d1 + 1.1 * d2 * d2 + 0.9 * d3 * d3
}

private func gridIndex(_ gw: Int, _ x: Int, _ y: Int) -> Int {
	y * gw + x
}

private func neighborDisagreementCost(
	_ labels: [UInt8],
	_ gw: Int,
	_ gh: Int,
	_ x: Int,
	_ y: Int,
	_ candidate: UInt8
) -> Float {
	var c: Float = 0.0
	if x > 0 && labels[gridIndex(gw, x - 1, y)] != candidate {
		c += 1.0
	}
	if x + 1 < gw && labels[gridIndex(gw, x + 1, y)] != candidate {
		c += 1.0
	}
	if y > 0 && labels[gridIndex(gw, x, y - 1)] != candidate {
		c += 1.0
	}
	if y + 1 < gh && labels[gridIndex(gw, x, y + 1)] != candidate {
		c += 1.0
	}
	return c
}

private func erodeGrid(_ mask: [UInt8], _ gw: Int, _ gh: Int, _ radius: Int) -> [UInt8] {
	var out = Array(repeating: UInt8(0), count: mask.count)
	let r = radius
	for y in 0..<gh {
		for x in 0..<gw {
			var allOn = true
			for dy in -r...r {
				for dx in -r...r {
					let xx = max(0, min(gw - 1, x + dx))
					let yy = max(0, min(gh - 1, y + dy))
					if mask[gridIndex(gw, xx, yy)] == 0 {
						allOn = false
						break
					}
				}
				if !allOn {
					break
				}
			}
			out[gridIndex(gw, x, y)] = allOn ? 1 : 0
		}
	}
	return out
}

private func dilateGrid(_ mask: [UInt8], _ gw: Int, _ gh: Int, _ radius: Int) -> [UInt8] {
	var out = Array(repeating: UInt8(0), count: mask.count)
	let r = radius
	for y in 0..<gh {
		for x in 0..<gw {
			var anyOn = false
			for dy in -r...r {
				for dx in -r...r {
					let xx = max(0, min(gw - 1, x + dx))
					let yy = max(0, min(gh - 1, y + dy))
					if mask[gridIndex(gw, xx, yy)] > 0 {
						anyOn = true
						break
					}
				}
				if anyOn {
					break
				}
			}
			out[gridIndex(gw, x, y)] = anyOn ? 1 : 0
		}
	}
	return out
}

private func removeTinyComponentsForLabel(
	_ mask: inout [UInt8],
	_ gw: Int,
	_ gh: Int,
	_ label: UInt8,
	_ minKeep: Int
) {
	let n = mask.count
	if n == 0 {
		return
	}

	var visited = Array(repeating: false, count: n)
	let dirs = [(-1, 0), (1, 0), (0, -1), (0, 1)]

	for y in 0..<gh {
		for x in 0..<gw {
			let start = gridIndex(gw, x, y)
			if visited[start] || mask[start] != label {
				continue
			}

			var queue: [Int] = [start]
			var head = 0
			visited[start] = true
			var component: [Int] = [start]

			while head < queue.count {
				let cur = queue[head]
				head += 1
				let cx = cur % gw
				let cy = cur / gw

				for (dx, dy) in dirs {
					let nx = cx + dx
					let ny = cy + dy
					if nx < 0 || ny < 0 || nx >= gw || ny >= gh {
						continue
					}
					let ni = gridIndex(gw, nx, ny)
					if visited[ni] || mask[ni] != label {
						continue
					}
					visited[ni] = true
					queue.append(ni)
					component.append(ni)
				}
			}

			if component.count < minKeep {
				let fill: UInt8 = (label == 0) ? 1 : 0
				for idx in component {
					mask[idx] = fill
				}
			}
		}
	}
}

private func computeCellFeatures(_ image: GrayImage, _ stars: [StarPoint], _ cell: UInt32) throws -> CellFeatures {
	let luma = image
	let w = image.width
	let h = image.height
	let cellSize = max(Int(cell), 1)
	let gw = (w + cellSize - 1) / cellSize
	let gh = (h + cellSize - 1) / cellSize
	let n = gw * gh

	var starDensity = Array(repeating: Float(0.0), count: n)
	var nearestStarInv = Array(repeating: Float(0.0), count: n)
	var edgeSum = Array(repeating: Float(0.0), count: n)
	var edgeCount = Array(repeating: Float(0.0), count: n)
	var lumSum = Array(repeating: Float(0.0), count: n)
	var lumSq = Array(repeating: Float(0.0), count: n)
	var lumCount = Array(repeating: Float(0.0), count: n)

	try accumulateStarDensity(&starDensity, stars, image.width, image.height, UInt32(cellSize))
	try accumulateNearestStarInv(&nearestStarInv, stars, image.width, image.height, UInt32(cellSize))
	try accumulateEdgesSobelLaplacian(
		luma.luma,
		w,
		h,
		cellSize,
		&edgeSum,
		&edgeCount
	)
	try accumulateLumaStats(
		luma.luma,
		w,
		h,
		cellSize,
		&lumSum,
		&lumSq,
		&lumCount
	)

	var edge = Array(repeating: Float(0.0), count: n)
	var texture = Array(repeating: Float(0.0), count: n)
	for i in 0..<n {
		edge[i] = edgeCount[i] > 0.0 ? (edgeSum[i] / edgeCount[i]) : 0.0
		if lumCount[i] > 0.0 {
			let mean = lumSum[i] / lumCount[i]
			let variance = (lumSq[i] / lumCount[i]) - mean * mean
			texture[i] = sqrt(max(variance, 0.0) / (255.0 * 255.0))
		}
	}

	try gaussianBlurGridInPlace(&starDensity, gw, gh, 1.1)
	try gaussianBlurGridInPlace(&nearestStarInv, gw, gh, 0.9)
	try gaussianBlurGridInPlace(&edge, gw, gh, 0.9)
	try gaussianBlurGridInPlace(&texture, gw, gh, 0.7)

	return CellFeatures(
		starDensity: try normalizeRobust(starDensity, 0.03, 0.97),
		nearestStarInv: try normalizeRobust(nearestStarInv, 0.03, 0.97),
		edge: try normalizeRobust(edge, 0.03, 0.97),
		texture: try normalizeRobust(texture, 0.03, 0.97),
		gw: gw,
		gh: gh
	)
}

private func classifySkyCells(_ f: CellFeatures) throws -> [UInt8] {
	let n = f.gw * f.gh
	if n == 0 {
		return []
	}

	var score = Array(repeating: Float(0.0), count: n)
	for i in 0..<n {
		score[i] = 1.35 * f.starDensity[i]
			+ 0.90 * f.nearestStarInv[i]
			- 1.05 * f.edge[i]
			- 0.75 * f.texture[i]
	}
	let scoreN = normalizeMinmax(score)

	let starP70 = percentileF32(f.starDensity, 0.70)
	let nearP65 = percentileF32(f.nearestStarInv, 0.65)
	let edgeP65 = percentileF32(f.edge, 0.65)
	let texP65 = percentileF32(f.texture, 0.65)
	let scoreP75 = percentileF32(scoreN, 0.75)
	let scoreP25 = percentileF32(scoreN, 0.25)

	var skySeed = Array(repeating: false, count: n)
	var groundSeed = Array(repeating: false, count: n)
	for i in 0..<n {
		if scoreN[i] >= scoreP75
			&& f.starDensity[i] >= starP70
			&& f.nearestStarInv[i] >= nearP65
			&& f.edge[i] <= edgeP65 {
			skySeed[i] = true
		}

		if scoreN[i] <= scoreP25 && (f.edge[i] >= edgeP65 || f.texture[i] >= texP65) {
			groundSeed[i] = true
		}
	}

	// Seed不足時のフォールバック
	if skySeed.filter({ $0 }).count < max(n / 40, 4) {
		let p88 = percentileF32(scoreN, 0.88)
		for i in 0..<n {
			if scoreN[i] > p88 {
				skySeed[i] = true
			}
		}
	}
	if groundSeed.filter({ $0 }).count < max(n / 40, 4) {
		let p12 = percentileF32(scoreN, 0.12)
		for i in 0..<n {
			if scoreN[i] < p12 {
				groundSeed[i] = true
			}
		}
	}

	let skyProto = estimateProto(f, skySeed)
	let groundProto = estimateProto(f, groundSeed)

	var labels = Array(repeating: UInt8(0), count: n)
	for i in 0..<n {
		let es = unaryEnergy(f, i, skyProto)
		let eg = unaryEnergy(f, i, groundProto)
		labels[i] = es <= eg ? 1 : 0
	}
	for i in 0..<n {
		if skySeed[i] {
			labels[i] = 1
		}
		if groundSeed[i] {
			labels[i] = 0
		}
	}

	// Potts-like ICM refinement (position-invariant)
	let lambda: Float = 0.35
	for _ in 0..<6 {
		for y in 0..<f.gh {
			for x in 0..<f.gw {
				let i = gridIndex(f.gw, x, y)
				if skySeed[i] || groundSeed[i] {
					continue
				}

				let es = unaryEnergy(f, i, skyProto)
					+ lambda * neighborDisagreementCost(labels, f.gw, f.gh, x, y, 1)
				let eg = unaryEnergy(f, i, groundProto)
					+ lambda * neighborDisagreementCost(labels, f.gw, f.gh, x, y, 0)
				labels[i] = es <= eg ? 1 : 0
			}
		}
	}

	return labels
}

private func morphologyOpenCloseGrid(_ labels: inout [UInt8], _ gw: Int, _ gh: Int, _ radius: Int) throws {
	if labels.isEmpty || gw == 0 || gh == 0 {
		return
	}
	let opened = dilateGrid(erodeGrid(labels, gw, gh, radius), gw, gh, radius)
	let closed = erodeGrid(dilateGrid(opened, gw, gh, radius), gw, gh, radius)
	labels = closed
}

private func removeTinyIslands(_ labels: inout [UInt8], _ gw: Int, _ gh: Int) throws {
	if labels.isEmpty || gw == 0 || gh == 0 {
		return
	}
	let minKeep = max(labels.count / 900, 3)
	removeTinyComponentsForLabel(&labels, gw, gh, 1, minKeep)
	removeTinyComponentsForLabel(&labels, gw, gh, 0, minKeep)
}

private func renderGridMaskToImage(_ labels: [UInt8], _ gw: Int, _ gh: Int, _ aw: Int, _ ah: Int, _ cell: UInt32) throws -> GrayImage {
	if aw <= 0 || ah <= 0 {
		return GrayImage(width: max(aw, 0), height: max(ah, 0), luma: [])
	}
	if gw <= 0 || gh <= 0 || labels.isEmpty {
		return GrayImage(width: aw, height: ah, luma: Array(repeating: 0, count: aw * ah))
	}

	let cellSize = max(Int(cell), 1)
	if labels.count < gw * gh {
		throw GroundDetectError.runtimeError("renderGridMaskToImage: grid size mismatch")
	}

	var out = [UInt8](repeating: 0, count: aw * ah)
	for y in 0..<ah {
		let cy = min(y / cellSize, max(gh - 1, 0))
		for x in 0..<aw {
			let cx = min(x / cellSize, max(gw - 1, 0))
			let v: UInt8 = labels[gridIndex(gw, cx, cy)] > 0 ? 255 : 0
			out[y * aw + x] = v
		}
	}

	return GrayImage(width: aw, height: ah, luma: out)
}

func parseStarsJson(_ path: String) throws -> [StarPoint] {
	let url = URL(fileURLWithPath: path)
	let data: Data
	do {
		data = try Data(contentsOf: url)
	} catch {
		throw GroundDetectError.fileReadFailed(path)
	}

	let decoded: StarDetectionJsonFile
	do {
		decoded = try JSONDecoder().decode(StarDetectionJsonFile.self, from: data)
	} catch {
		throw GroundDetectError.runtimeError("invalid star JSON: \(path)")
	}

	return decoded.stars.map { s in
		let xi = UInt32(max(0, Int(s.x.rounded())))
		let yi = UInt32(max(0, Int(s.y.rounded())))
		return StarPoint(x: xi, y: yi, intensity: max(s.response, 0.0))
	}
}

func parseStarsFile(_ path: String) throws -> [StarPoint] {
	if !path.lowercased().hasSuffix(".json") {
		throw GroundDetectError.invalidArguments("--stars must be star_detect JSON (.json)")
	}
	return try parseStarsJson(path)
}

func detectSkyMaskWithOptions(
	_ image: GrayImage,
	_ stars: [StarPoint],
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	return try detectSkyMaskWithStarsAndOptions(image, stars, opts)
}

func detectSkyMaskAutoWithOptions(
	_ image: GrayImage,
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	return try detectSkyMaskAutoInnerWithOptions(image, opts)
}

func detectSkyMaskWithStarsAndOptions(
	_ image: GrayImage,
	_ stars: [StarPoint],
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	let analysis = resizeGrayForAnalysis(image, opts.analysisMaxDimension)
	let aw = analysis.width
	let ah = analysis.height
	if aw == 0 || ah == 0 {
		let n = image.width * image.height
		return GrayImage(width: image.width, height: image.height, luma: Array(repeating: 0, count: n))
	}

	let sx = Float(aw) / Float(image.width)
	let sy = Float(ah) / Float(image.height)
	let scaledStars = stars.map { s in
		let rx = Int((Float(s.x) * sx).rounded())
		let ry = Int((Float(s.y) * sy).rounded())
		let cx = max(0, min(rx, aw - 1))
		let cy = max(0, min(ry, ah - 1))
		return StarPoint(x: UInt32(cx), y: UInt32(cy), intensity: s.intensity)
	}

	let cell = try (opts.gridCellSize ?? chooseGridCellSize(aw, ah))
	let f = try computeCellFeatures(analysis, scaledStars, cell)
	var labels = try classifySkyCells(f)

	try morphologyOpenCloseGrid(&labels, f.gw, f.gh, 1)
	try removeTinyIslands(&labels, f.gw, f.gh)

	let maskSmall = try renderGridMaskToImage(labels, f.gw, f.gh, aw, ah, cell)
	if image.width == analysis.width && image.height == analysis.height {
		return maskSmall
	} else {
		return resizeGrayNearest(maskSmall, image.width, image.height)
	}
}

func detectSkyMaskAutoInnerWithOptions(
	_ image: GrayImage,
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	let analysis = resizeGrayForAnalysis(image, opts.analysisMaxDimension)
	let grayF32 = GrayImageF32.fromLuma8(analysis)

	let stars = try detectStarsDog(
		grayF32,
		opts.sigmaSmall,
		opts.sigmaLarge,
		opts.starThreshold,
		opts.minDistance
	)
	.map { (s: StarDetection) in
		StarPoint(x: s.x, y: s.y, intensity: max(s.response, 0.0))
	}

	let maskSmall = try detectSkyMaskWithStarsAndOptions(analysis, stars, opts)

	if maskSmall.width == image.width && maskSmall.height == image.height {
		return maskSmall
	} else {
		return resizeGrayNearest(maskSmall, image.width, image.height)
	}
}

func invertMask(_ mask: GrayImage) -> GrayImage {
	var out = [UInt8](repeating: 0, count: mask.luma.count)
	for i in 0..<mask.luma.count {
		out[i] = UInt8(255 - Int(mask.luma[i]))
	}
	return GrayImage(width: mask.width, height: mask.height, luma: out)
}

func detectGroundMaskWithOptions(
	_ image: GrayImage,
	_ stars: [StarPoint],
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	let sky = try detectSkyMaskWithOptions(image, stars, opts)
	return invertMask(sky)
}

func detectGroundMaskAutoWithOptions(
	_ image: GrayImage,
	_ opts: SkyMaskOptions
) throws -> GrayImage {
	let sky = try detectSkyMaskAutoWithOptions(image, opts)
	return invertMask(sky)
}

func run(_ args: Args) throws {
	let img = try decodeLumaImage(path: args.input)
	let opts = GroundMaskOptions(analysisMaxDimension: args.analysisMaxDimension)
	let stars = try parseStarsFile(args.stars)
	let groundMask = try detectGroundMaskWithOptions(img, stars, opts)

	try groundMask.save(args.output)
	print("Saved ground mask to \(args.output)")
}

do {
	let args = try CliParser.parse()
	try run(args)
} catch {
	fputs("\(error.localizedDescription)\n", stderr)
	exit(1)
}
