import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct SubtractionPreview: View {
    let before: StackImage
    let after: StackImage
    let cache: ImageComparisonCache<CGImage>

    @State private var renderedImage: CGImage?
    @State private var renderFailed = false

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let renderedImage {
                    Image(decorative: renderedImage, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel("減算プレビュー")
                } else if renderFailed {
                    Label("減算プレビューを表示できません", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView("減算プレビューを作成中")
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task {
            let key = ImageComparisonKey(before: before, after: after)
            let result = await cache.value(
                for: key, shouldCache: { image in image.bytesPerRow <= Self.cacheByteLimit / image.height }
            ) {
                await Self.render(before: before, after: after)
            }
            guard !Task.isCancelled else { return }
            renderedImage = result
            renderFailed = result == nil
        }
    }

    private static let cacheByteLimit = 64 * 1024 * 1024
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])

    @concurrent nonisolated static func render(before: StackImage, after: StackImage) async -> CGImage? {
        guard !Task.isCancelled,
            let before = ImageStackProcessor.normalizedCIImage(from: before),
            let after = ImageStackProcessor.normalizedCIImage(from: after),
            !before.extent.isEmpty, !before.extent.isInfinite,
            !after.extent.isEmpty, !after.extent.isInfinite
        else { return nil }

        let extent = after.extent
        let scale = min(extent.width / before.extent.width, extent.height / before.extent.height)
        let scaled = before.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let aligned = scaled.transformed(
            by: CGAffineTransform(
                translationX: extent.midX - scaled.extent.midX,
                y: extent.midY - scaled.extent.midY
            ))

        let subtract = CIFilter.subtractBlendMode()
        subtract.inputImage = aligned
        subtract.backgroundImage = after
        guard let output = subtract.outputImage else { return nil }
        let overlap = extent.intersection(aligned.extent)
        let preview = output.cropped(to: overlap)
            .composited(over: CIImage(color: .black).cropped(to: extent))
        return context.createCGImage(preview, from: extent)
    }
}
