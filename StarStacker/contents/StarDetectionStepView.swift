import SwiftUI

struct StarDetectionStepView: View {
    @Binding var starDetectionMaxDimension: Double
    let lastDetectedStarMaxDimension: Double?
    @Binding var showStarOverview: Bool
    let isDetectingStars: Bool
    let detectedCount: Int
    let canUndoSelection: Bool
    let canRedoSelection: Bool
    let onRedetect: () -> Void
    let onUndoSelection: () -> Void
    let onRedoSelection: () -> Void
    let onClearSelection: () -> Void

    private var countText: String {
        if let lastDetectedStarMaxDimension {
            return "検出数: \(detectedCount)  (解像度: \(Int(lastDetectedStarMaxDimension.rounded())))"
        }
        return "検出数: \(detectedCount)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("overview表示", isOn: $showStarOverview)

            Text("検出解像度: \(Int(starDetectionMaxDimension.rounded()))")
            Slider(value: $starDetectionMaxDimension, in: 512...4096, step: 64)

            HStack(spacing: 12) {
                Button(action: onRedetect) {
                    Label("再検出", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isDetectingStars)

                Button(role: .destructive, action: onClearSelection) {
                    Label("選択を全解除", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            HStack(spacing: 10) {
                Button {
                    onUndoSelection()
                } label: {
                    Label("戻す", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canUndoSelection)

                Button {
                    onRedoSelection()
                } label: {
                    Label("進む", systemImage: "arrow.uturn.forward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canRedoSelection)
            }

            Text(countText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
