import SwiftUI

struct EditorPreview<Overlay: View>: View {
    let image: StackImage
    let comparisonImage: StackImage?
    let comparisonMode: PreviewComparisonMode
    let subtractionCache: ImageComparisonCache<CGImage>
    let isComparisonDragEnabled: Bool
    let scale: CGFloat
    let offset: CGSize
    let overlay: Overlay
    @Binding var split: Double

    var body: some View {
        ZStack {
            if let comparisonImage {
                if comparisonMode == .subtraction {
                    SubtractionPreview(before: comparisonImage, after: image, cache: subtractionCache)
                        .id(ImageComparisonKey(before: comparisonImage, after: image))
                } else {
                    BeforeAfterSplitView(
                        beforeImage: comparisonImage,
                        afterImage: image,
                        isDragEnabled: isComparisonDragEnabled,
                        split: $split
                    )
                    .saturation(comparisonMode == .monochrome ? 0 : 1)
                }
            } else {
                GeometryReader { proxy in
                    Image(stackImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                }
            }
            overlay
        }
        .scaleEffect(scale)
        .offset(offset)
        .clipShape(.rect(cornerRadius: 12))
    }
}
