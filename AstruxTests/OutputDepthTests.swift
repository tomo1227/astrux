import CoreImage
import Foundation
import ImageIO
import Testing

@testable import Astrux

@MainActor
struct OutputDepthTests {
    private let width = 512
    private let height = 8
    /// Eight-bit output cannot hold more distinct levels than this.
    private static let eightBitTones = 256

    @Test func fallsBackToEightBitsOnlyWhenMemoryIsShort() {
        let pixels = 7008 * 4672
        #expect(OutputDepth.best(pixelCount: pixels, availableBytes: nil) == .sixteen)
        #expect(OutputDepth.best(pixelCount: pixels, availableBytes: 1024 * 1024 * 1024) == .sixteen)
        #expect(OutputDepth.best(pixelCount: pixels, availableBytes: 512 * 1024 * 1024) == .eight)
    }

    @Test func stackKeepsTonesFinerThanEightBits() throws {
        let gradient = linearGradient()
        let context = CIContext(options: [.cacheIntermediates: false])
        let rendered = try #require(
            StackPixelCombiner.renderImage(
                extent: gradient.extent, context: context, progress: { _ in },
                stripImage: { gradient.cropped(to: $0) }))
        #expect(rendered.image.bitsPerComponent == 16)
        #expect(try tones(rendered.image) > Self.eightBitTones)
    }

    @Test(arguments: [ExportFormat.tiff, .psd], [CGImagePropertyOrientation.up, .right])
    func exportsKeepSixteenBits(_ format: ExportFormat, orientation: CGImagePropertyOrientation) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(format.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        try await StackImageExporter.write(
            try makeImage(orientation: orientation), format: format, metadata: nil, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let saved = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(saved.bitsPerComponent == 16)
        #expect(saved.width == (orientation == .up ? width : height))
        #expect(try tones(saved) > Self.eightBitTones)
        #expect(abs(try averageLevel(saved) - averageLevel(try gradientImage())) < 0.001)
    }

    @Test(arguments: [ExportFormat.jpeg, .heif])
    func compressedFormatsAcceptSixteenBitInput(_ format: ExportFormat) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(format.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        try await StackImageExporter.write(try makeImage(), format: format, metadata: nil, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let saved = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(saved.width == width)
        #expect(abs(try averageLevel(saved) - averageLevel(try gradientImage())) < 0.01)
    }

    @Test func processingAndStretchKeepSixteenBits() async throws {
        let processed = try await SharpeningProcessor.apply([.unsharp], to: try makeImage())
        #expect(try tones(try #require(cgImage(processed))) > Self.eightBitTones)

        let gradient = linearGradient()
        var half = Data(count: width * height * 8)
        half.withUnsafeMutableBytes {
            guard let base = $0.baseAddress else { return }
            CIContext().render(
                gradient, toBitmap: base, rowBytes: width * 8, bounds: gradient.extent, format: .RGBAh,
                colorSpace: StackPixelCombiner.colorSpace)
        }
        let linear = try #require(LinearStackImage(width: width, height: height, pixels: half))
        let stretched = try await ImageStretchProcessor.apply(.mtf, to: linear, parameters: StretchParameters())
        #expect(try tones(try #require(cgImage(stretched))) > Self.eightBitTones)
    }

    @Test func linearPixelsFallBackToHalfPrecisionOnlyWhenMemoryIsShort() {
        let pixels = 7008 * 4672
        #expect(LinearStackImage.Precision.best(pixelCount: pixels, availableBytes: nil) == .full)
        #expect(LinearStackImage.Precision.best(pixelCount: pixels, availableBytes: 1024 * 1024 * 1024) == .full)
        #expect(LinearStackImage.Precision.best(pixelCount: pixels, availableBytes: 512 * 1024 * 1024) == .half)
        #expect(
            LinearStackImage.Precision.best(
                pixelCount: pixels, otherBytes: 512 * 1024 * 1024, availableBytes: 1024 * 1024 * 1024) == .half)
    }

    @Test(arguments: [StretchMethod.mtf, .histogram, .blanshanLinked, .localContrast])
    func stretchReadsBothPrecisions(_ method: StretchMethod) async throws {
        let values = (0..<(width * height)).flatMap { index -> [Float] in
            let value = 0.02 + 0.01 * Float(index % width) / Float(width)
            return [value, 0.9 * value, 1.1 * value, 1]
        }
        let full = try #require(
            LinearStackImage(width: width, height: height, pixels: values.withUnsafeBytes { Data($0) }))
        let half = try #require(
            LinearStackImage(
                width: width, height: height, pixels: values.map { Float16($0) }.withUnsafeBytes { Data($0) }))
        #expect(full.precision == .full)
        #expect(half.precision == .half)
        #expect(LinearStackImage(width: width, height: height, pixels: Data(count: width * height * 12)) == nil)
        let parameters = StretchParameters()
        let first = try levels(
            try #require(cgImage(try await ImageStretchProcessor.apply(method, to: full, parameters: parameters))))
        let second = try levels(
            try #require(cgImage(try await ImageStretchProcessor.apply(method, to: half, parameters: parameters))))
        // Steep stretches enlarge single half-precision steps, so compare the overall tone.
        let difference = zip(first, second).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / first.count
        #expect(difference < 300, "\(difference)")
    }

    /// A dark gradient spanning only a few 8-bit levels.
    private func linearGradient() -> CIImage {
        let pixels = (0..<(width * height)).flatMap { index -> [Float] in
            let value = 0.02 + 0.01 * Float(index % width) / Float(width)
            return [value, value, value, 1]
        }
        return CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
    }

    private func gradientImage() throws -> CGImage {
        let gradient = linearGradient()
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(
            CIContext().createCGImage(gradient, from: gradient.extent, format: .RGBA16, colorSpace: sRGB))
    }

    private func makeImage(orientation: CGImagePropertyOrientation = .up) throws -> StackImage {
        #if os(macOS)
        return StackImage(cgImage: try gradientImage(), orientation: orientation)
        #else
        return StackImage(cgImage: try gradientImage(), scale: 1, orientation: orientation == .up ? .up : .right)
        #endif
    }

    private func cgImage(_ image: StackImage) -> CGImage? { image.cgImage }

    private func levels(_ image: CGImage) throws -> [UInt16] {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var values = [UInt16](repeating: 0, count: image.width * image.height * 4)
        CIContext().render(
            CIImage(cgImage: image), toBitmap: &values, rowBytes: image.width * 8,
            bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height), format: .RGBA16, colorSpace: sRGB)
        return stride(from: 1, to: values.count, by: 4).map { values[$0] }
    }

    private func tones(_ image: CGImage) throws -> Int { Set(try levels(image)).count }

    private func averageLevel(_ image: CGImage) throws -> Double {
        let values = try levels(image)
        return values.reduce(0.0) { $0 + Double($1) } / Double(values.count) / 65535
    }
}
