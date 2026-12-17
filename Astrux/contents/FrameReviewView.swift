import SwiftUI
#if os(iOS)
import UIKit
#endif

struct FrameReviewView: View {
    let frames: [StackImage]
    let frameNames: [String]
    @Binding var excludedFrames: Set<Int>
    @State var selectedFrame: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("前の写真", systemImage: "chevron.left") {
                        selectedFrame -= 1
                    }
                    #if os(macOS)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    #endif
                    .disabled(selectedFrame == 0)

                    Text("\(selectedFrame + 1) / \(frames.count)")
                        .monospacedDigit()

                    Button("次の写真", systemImage: "chevron.right") {
                        selectedFrame += 1
                    }
                    #if os(macOS)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    #endif
                    .disabled(selectedFrame == frames.count - 1)
                    Spacer()
                }
                .buttonStyle(.bordered)
                .labelStyle(.iconOnly)

                Text(frameNames.indices.contains(selectedFrame) ? frameNames[selectedFrame] : "写真 \(selectedFrame + 1)")
                    .lineLimit(1)
                    .truncationMode(.middle)

                Toggle(
                    "この写真を除外する",
                    isOn: Binding(
                        get: { excludedFrames.contains(selectedFrame) },
                        set: { excluded in
                            if excluded {
                                excludedFrames.insert(selectedFrame)
                            } else {
                                excludedFrames.remove(selectedFrame)
                            }
                        }
                    ))

                Text("拡大してドラッグすると星を確認できます。写真を切り替えても拡大位置は保持されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Text("左右にスワイプして写真を切り替えます。拡大中は画像の端から外側にスワイプしてください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                AlignmentZoomPreview(
                    image: frames[selectedFrame], maxScale: PhotoPreviewZoom.maximumScale,
                    onSwipe: frameSwipeHandler
                ) {
                    EmptyView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                frameThumbnailStrip
            }
            .padding()
            .navigationTitle("フレームを手動除外")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 800, minHeight: 600)
        #endif
    }

    private var frameThumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(frames.indices, id: \.self) { index in
                    let isExcluded = excludedFrames.contains(index)
                    let shape = RoundedRectangle(cornerRadius: 6)
                    Button {
                        selectedFrame = index
                    } label: {
                        Color.black
                            .frame(width: 72, height: 72)
                            .overlay {
                                Image(stackImage: frames[index])
                                    .resizable()
                                    .scaledToFit()
                            }
                            .overlay(alignment: .topTrailing) {
                                if isExcluded {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(.white, Color.accentColor)
                                        .padding(4)
                                }
                            }
                            .clipShape(shape)
                            .overlay {
                                if selectedFrame == index {
                                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(frameNames.indices.contains(index) ? frameNames[index] : "写真 \(index + 1)")
                    .accessibilityValue(isExcluded ? Text("除外") : Text("採用"))
                }
            }
        }
        .frame(height: 72)
    }

    private var frameSwipeHandler: ((Int) -> Void)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        return { direction in
            let next = selectedFrame + direction
            guard frames.indices.contains(next) else { return }
            selectedFrame = next
        }
        #else
        return nil
        #endif
    }
}
