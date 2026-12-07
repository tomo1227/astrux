import SwiftUI

struct EditorPreview<Overlay: View>: View {
    let image: StackImage
    let comparisonImage: StackImage?
    let scale: CGFloat
    let offset: CGSize
    let overlay: Overlay
    @Binding var split: Double

    var body: some View {
        ZStack {
            if let comparisonImage {
                BeforeAfterSplitView(beforeImage: comparisonImage, afterImage: image, split: $split)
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
