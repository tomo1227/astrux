import Foundation

public struct GrayImage {
	public let width: Int
	public let height: Int
	public let luma: [UInt8]

	public init(width: Int, height: Int, luma: [UInt8]) {
		self.width = width
		self.height = height
		self.luma = luma
	}
}

public struct GrayImageF32: Sendable {
	public let width: Int
	public let height: Int
	public let pixels: [Float]

	public init(width: Int, height: Int, pixels: [Float]) {
		self.width = width
		self.height = height
		self.pixels = pixels
	}

	public static func fromLuma8(width: Int, height: Int, luma: [UInt8]) -> Self {
		let expectedCount = width * height
		precondition(luma.count == expectedCount, "luma count must match width * height")

		let data = luma.map { Float($0) / 255.0 }
		return Self(width: width, height: height, pixels: data)
	}

	public func index(_ x: Int, _ y: Int) -> Int {
		y * width + x
	}

	// 指定座標が範囲外なら最も近い有効座標へクランプして値を返す
	public func getClamped(_ x: Int, _ y: Int) -> Float {
		let cx = Swift.max(0, Swift.min(width - 1, x))
		let cy = Swift.max(0, Swift.min(height - 1, y))
		return pixels[index(cx, cy)]
	}
}

public struct RGBImage {
	public let width: Int
	public let height: Int
	public var rgba: [UInt8]

	public init(width: Int, height: Int, rgba: [UInt8]) {
		self.width = width
		self.height = height
		self.rgba = rgba
	}
}

public struct StarPoint {
	public let x: UInt32
	public let y: UInt32
	public let intensity: Float

	public init(x: UInt32, y: UInt32, intensity: Float) {
		self.x = x
		self.y = y
		self.intensity = intensity
	}
}
