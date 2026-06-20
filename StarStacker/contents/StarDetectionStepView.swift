import SwiftUI

struct StarDetectionStepView: View {
    @Binding var starDetectionSensitivity: Double
    @Binding var showStarOverview: Bool
    let isDetectingStars: Bool
    let detectedCount: Int
    let selectedCount: Int
    let onRedetect: () -> Void
    let onClearSelection: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("overview表示", isOn: $showStarOverview)

            Text("検出感度: \(Int(starDetectionSensitivity * 100))%")
            Slider(value: $starDetectionSensitivity, in: 0.20...0.95)

            if isDetectingStars {
                ProgressView("DoGで星を検出中...")
                    .font(.caption)
            }

            HStack(spacing: 12) {
                Button("再検出", action: onRedetect)
                    .buttonStyle(.bordered)

                Button("選択を全解除", action: onClearSelection)
                    .buttonStyle(.bordered)
            }

            Text("検出数: \(detectedCount) / 選択中: \(selectedCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
