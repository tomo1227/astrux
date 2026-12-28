import CoreImage
import Foundation
import Testing

@testable import Astrux

struct LinearRawTests {
    private static let levels: [UInt16] = [400, 800, 1600, 3200, 6400, 12800, 25600, 51200]

    @Test func stacksRawValuesInProportionToSensorLevels() throws {
        let image = try #require(ImportedImageSource.decode(data: Self.syntheticDNG(), fileName: "ramp.dng"))
        let source = try #require(ImageStackProcessor.stackingCIImage(from: image))
        let values = greenLevels(source)
        // Black-level handling may add a constant, so compare increments instead of ratios.
        let slopes = zip(zip(values, values.dropFirst()), zip(Self.levels, Self.levels.dropFirst())).map {
            ($0.1 - $0.0) / Float($1.1 - $1.0)
        }
        let expected = try #require(slopes.last)
        #expect(expected > 0)
        #expect(slopes.allSatisfy { abs($0 / expected - 1) < 0.02 }, "\(slopes)")

        let developed = greenLevels(try #require(ImageStackProcessor.normalizedCIImage(from: image)))
        #expect(developed[4] > values[4] * 1.3, "The app preview should keep the developed appearance")
    }

    @Test func rotatesLinearRawWithThePreview() throws {
        let image = try #require(ImportedImageSource.decode(data: Self.syntheticDNG(), fileName: "ramp.dng"))
        let rotated = image.rotated(clockwise: true)
        let linear = try #require(ImageStackProcessor.stackingCIImage(from: rotated))
        let preview = try #require(ImageStackProcessor.normalizedCIImage(from: rotated))
        #expect(linear.extent.size == preview.extent.size)
        let context = CIContext()
        func value(_ image: CIImage, y: CGFloat) -> Float {
            green(image, at: CGPoint(x: image.extent.midX, y: image.extent.minY + y), context: context)
        }
        #expect((value(linear, y: 48) < value(linear, y: 208)) == (value(preview, y: 48) < value(preview, y: 208)))
    }

    @Test func ordinaryImagesHaveNoLinearRaw() throws {
        let data = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"))
        #expect(try #require(ImportedImageSource.decode(data: data, fileName: "dot.gif")).linearRaw == nil)
    }

    private func greenLevels(_ image: CIImage) -> [Float] {
        let context = CIContext()
        return Self.levels.indices.map {
            green(
                image, at: CGPoint(x: image.extent.minX + CGFloat($0 * 32 + 16), y: image.extent.midY),
                context: context)
        }
    }

    private func green(_ image: CIImage, at point: CGPoint, context: CIContext) -> Float {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        return pixel[1]
    }

    /// Builds an uncompressed 16-bit Bayer DNG with one gray level per 32-pixel column.
    private static func syntheticDNG() -> Data {
        let width = 256
        let height = 256
        func bytes(_ values: [UInt16]) -> Data { values.map(\.littleEndian).withUnsafeBytes { Data($0) } }
        func bytes(_ values: [Int32]) -> Data { values.map(\.littleEndian).withUnsafeBytes { Data($0) } }
        func text(_ value: String) -> Data { Data(value.utf8) + [0] }
        let pixels = bytes((0..<(width * height)).map { levels[$0 % width / 32] })
        let matrix: [Int32] = [32405, -15371, -4985, -9693, 18760, 416, 556, -2040, 10572].flatMap { [$0, 10000] }
        // Tag, TIFF type, value count, value.
        func entries(pixelOffset: Int) -> [(tag: UInt16, type: UInt16, count: Int, value: Data)] {
            [
                (254, 4, 1, bytes([Int32(0)])), (256, 4, 1, bytes([Int32(width)])),
                (257, 4, 1, bytes([Int32(height)])), (258, 3, 1, bytes([UInt16(16)])),
                (259, 3, 1, bytes([UInt16(1)])), (262, 3, 1, bytes([UInt16(32803)])),
                (271, 2, 7, text("Astrux")), (272, 2, 10, text("Synthetic")),
                (273, 4, 1, bytes([Int32(pixelOffset)])), (274, 3, 1, bytes([UInt16(1)])),
                (277, 3, 1, bytes([UInt16(1)])), (278, 4, 1, bytes([Int32(height)])),
                (279, 4, 1, bytes([Int32(pixels.count)])), (284, 3, 1, bytes([UInt16(1)])),
                (33421, 3, 2, bytes([UInt16(2), 2])), (33422, 1, 4, Data([0, 1, 1, 2])),
                (50706, 1, 4, Data([1, 4, 0, 0])), (50708, 2, 17, text("Astrux Synthetic")),
                (50714, 3, 1, bytes([UInt16(0)])), (50717, 4, 1, bytes([Int32(65535)])),
                (50721, 10, 9, bytes(matrix)),
                (50728, 5, 3, bytes([Int32(9505), 10000, 1, 1, 10891, 10000])), (50778, 3, 1, bytes([UInt16(21)])),
            ]
        }
        let tags = entries(pixelOffset: 0)
        let extraOffset = 8 + 2 + 12 * tags.count + 4
        let extraSize = tags.reduce(0) { $0 + ($1.value.count > 4 ? ($1.value.count + 1) / 2 * 2 : 0) }
        var directory = bytes([UInt16(tags.count)])
        var extra = Data()
        for entry in entries(pixelOffset: extraOffset + extraSize) {
            directory += bytes([entry.tag, entry.type]) + bytes([Int32(entry.count)])
            if entry.value.count > 4 {
                directory += bytes([Int32(extraOffset + extra.count)])
                extra += entry.value + Data(count: entry.value.count % 2)
            } else {
                directory += entry.value + Data(count: 4 - entry.value.count)
            }
        }
        return Data([0x49, 0x49, 42, 0]) + bytes([Int32(8)]) + directory + bytes([Int32(0)]) + extra + pixels
    }
}
