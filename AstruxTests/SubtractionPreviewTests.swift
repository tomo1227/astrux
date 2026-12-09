import CoreImage
import Testing

@testable import Astrux

struct SubtractionPreviewTests {
    @Test func subtractionKeepsOnlyPositiveChanges() async throws {
        let context = CIContext()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let dark = try #require(context.createCGImage(CIImage(color: .black), from: bounds))
        let bright = try #require(context.createCGImage(CIImage(color: .white), from: bounds))

        let brighter = try #require(
            await SubtractionPreview.render(
                before: StackImage(cgImage: dark), after: StackImage(cgImage: bright)
            ))
        let darker = try #require(
            await SubtractionPreview.render(
                before: StackImage(cgImage: bright), after: StackImage(cgImage: dark)
            ))
        let unchanged = try #require(
            await SubtractionPreview.render(
                before: StackImage(cgImage: bright), after: StackImage(cgImage: bright)
            ))

        func red(_ image: CGImage) -> UInt8 {
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                guard let buffer = bytes.baseAddress else { return }
                context.render(
                    CIImage(cgImage: image), toBitmap: buffer, rowBytes: 4,
                    bounds: bounds, format: .RGBA8, colorSpace: nil)
            }
            return pixel[0]
        }

        #expect(red(brighter) == 255)
        #expect(red(darker) == 0)
        #expect(red(unchanged) == 0)
    }
}
