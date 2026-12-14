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
                    "空のスタックに含める",
                    isOn: Binding(
                        get: { !excludedFrames.contains(selectedFrame) },
                        set: { included in
                            if included {
                                excludedFrames.remove(selectedFrame)
                            } else {
                                excludedFrames.insert(selectedFrame)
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
            }
            .padding()
            .navigationTitle("写真を拡大して確認")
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
