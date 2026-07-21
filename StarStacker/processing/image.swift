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

	static func fromLuma8(_ image: GrayImage) -> GrayImageF32 {
		let px = image.luma.map { Float($0) / 255.0 }
		return GrayImageF32(width: image.width, height: image.height, pixels: px)
	}
    // func index(_ x: UInt32, _ y: UInt32) -> Int {
    //     Int(y * width + x)
    // }

    // func getClamped(_ x: Int32, _ y: Int32) -> Float {
    //     let cx = UInt32(Swift.max(0, Swift.min(Int32(width) - 1, x)))
    //     let cy = UInt32(Swift.max(0, Swift.min(Int32(height) - 1, y)))
    //     return pixels[index(cx, cy)]
    // }
}