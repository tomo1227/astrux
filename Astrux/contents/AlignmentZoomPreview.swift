import SwiftUI

struct AlignmentZoomPreview<Overlay: View>: View {
    private let image: Image
    private let imageSize: CGSize
    private let maxScale: CGFloat
    @ViewBuilder let overlay: () -> Overlay

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var translation: CGSize = .zero

    init(image: CGImage, @ViewBuilder overlay: @escaping () -> Overlay) {
        self.image = Image(decorative: image, scale: 1)
        self.imageSize = CGSize(width: image.width, height: image.height)
        self.maxScale = 5
        self.overlay = overlay
    }

    init(image: StackImage, maxScale: CGFloat, @ViewBuilder overlay: @escaping () -> Overlay) {
        self.image = Image(stackImage: image)
        self.imageSize = image.size
        self.maxScale = maxScale
        self.overlay = overlay
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("縮小", systemImage: "minus.magnifyingglass") {
                    setScale(scale / 1.5)
                }
                .disabled(scale <= 1)

                Button("拡大", systemImage: "plus.magnifyingglass") {
                    setScale(scale * 1.5)
                }
                .disabled(scale >= maxScale)

                Button("全体表示", systemImage: "arrow.up.left.and.arrow.down.right") {
                    setScale(1)
                }
                .disabled(scale <= 1)
            }
            .buttonStyle(.bordered)
            .labelStyle(.iconOnly)

            Color.clear
                .aspectRatio(imageSize.width / imageSize.height, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        let size = geometry.size
                        let displayScale = clampedScale(scale * magnification)
                        let displayOffset = clampedOffset(translatedOffset(by: translation), in: size, at: displayScale)
                        image
                            .resizable()
                            .frame(width: size.width, height: size.height)
                            .overlay { overlay() }
                            .scaleEffect(displayScale)
                            .offset(displayOffset)
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .contentShape(Rectangle())
                            .highPriorityGesture(panGesture(in: size), isEnabled: scale > 1)
                            .simultaneousGesture(zoomGesture(in: size))
                            .accessibilityHidden(true)
                            #if os(macOS)
                        .background {
                            MacPreviewInput(
                                canPan: displayScale > 1.01,
                                canReset: scale != 1 || offset != .zero,
                                onPan: { delta in
                                    offset = clampedOffset(translatedOffset(by: delta), in: size, at: displayScale)
                                },
                                onReset: { setScale(1) }
                            )
                        }
                            #endif
                    }
                }
        }
    }

    private func zoomGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($magnification) { value, state, _ in
                state = value.magnification
            }
            .onEnded { value in
                setScale(scale * value.magnification)
                offset = clampedOffset(offset, in: size, at: scale)
            }
    }

    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .updating($translation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                offset = clampedOffset(translatedOffset(by: value.translation), in: size, at: scale)
            }
    }

    private func setScale(_ value: CGFloat) {
        scale = clampedScale(value)
        if scale == 1 { offset = .zero }
    }

    private func clampedScale(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), maxScale)
    }

    private func translatedOffset(by translation: CGSize) -> CGSize {
        CGSize(width: offset.width + translation.width, height: offset.height + translation.height)
    }

    private func clampedOffset(_ offset: CGSize, in size: CGSize, at scale: CGFloat) -> CGSize {
        let maxX = size.width * (scale - 1) / 2
        let maxY = size.height * (scale - 1) / 2
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }
}
