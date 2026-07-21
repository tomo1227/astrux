import Foundation

struct GrayImage {
	let width: Int
	let height: Int
	let luma: [UInt8]
}

struct GrayImageF32 {
	let width: Int
	let height: Int
	let pixels: [Float]

	static func fromLuma8(width: Int, height: Int, luma: [UInt8]) -> Self {
		let expectedCount = width * height
		precondition(luma.count == expectedCount, "luma count must match width * height")

		let data = luma.map { Float($0) / 255.0 }
		return Self(width: width, height: height, pixels: data)
	}

	func index(_ x: Int, _ y: Int) -> Int {
		y * width + x
	}

	// 指定座標が範囲外なら最も近い有効座標へクランプして値を返す
	func getClamped(_ x: Int, _ y: Int) -> Float {
		let cx = Swift.max(0, Swift.min(width - 1, x))
		let cy = Swift.max(0, Swift.min(height - 1, y))
		return pixels[index(cx, cy)]
	}

}

struct RGBImage {
	let width: Int
	let height: Int
	var rgba: [UInt8]
}
