import SwiftUI

struct StarDetectionStepView: View {
    @Binding var starDetectionPercentage: Double
    let defaultStarDetectionPercentage: Double
    @Binding var alignmentStarCountPreset: AlignmentStarCountPreset
    @Binding var alignmentLeastSquaresSolver: AlignmentLeastSquaresSolver
    @Binding var starTapSelectionMode: StarTapSelectionMode
    @Binding var starTapSelectionRadius: Double
    let lastDetectedStarMaxDimension: Double?
    @Binding var showStarOverview: Bool
    let isDetectingStars: Bool
    let detectedCount: Int
    let selectedCount: Int
    let canUndoSelection: Bool
    let canRedoSelection: Bool
    let onRedetect: () -> Void
    let onUndoSelection: () -> Void
    let onRedoSelection: () -> Void
    let onClearSelection: () -> Void

    @State private var showingClearConfirmation = false

    private var countText: String {
        if let lastDetectedStarMaxDimension {
            return "検出数: \(detectedCount)  (解像度: \(Int(lastDetectedStarMaxDimension.rounded())))"
        }
        return "検出数: \(detectedCount)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("overview表示", isOn: $showStarOverview)

            Text("自動検出")
                .font(.subheadline.weight(.semibold))

            Text("検出解像度: \(Int(starDetectionPercentage.rounded()))%")
            ResettableSlider(
                value: $starDetectionPercentage, range: 1...100, step: 1,
                defaultValue: defaultStarDetectionPercentage
            )

            Picker("位置合わせ品質", selection: $alignmentStarCountPreset) {
                ForEach(AlignmentStarCountPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .pickerStyle(.menu)

            Picker("Least Squares Solver", selection: $alignmentLeastSquaresSolver) {
                ForEach(AlignmentLeastSquaresSolver.allCases) { solver in
                    Text(solver.displayName).tag(solver)
                }
            }
            .pickerStyle(.menu)

            HStack(spacing: 12) {
                Button(action: onRedetect) {
                    Label(detectedCount == 0 ? "星を検出" : "再検出", systemImage: "sparkles")
                        .prominentButtonForeground()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isDetectingStars)

                Button(role: .destructive) {
                    showingClearConfirmation = true
                } label: {
                    Label("選択を全解除", systemImage: "xmark.circle")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.regular)
            }

            Picker("タップモード", selection: $starTapSelectionMode) {
                ForEach(StarTapSelectionMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .tint(.blue)
            #if os(macOS)
            .labelsHidden()
            #endif

            Text("適用半径: \(Int(starTapSelectionRadius.rounded()))")
            ResettableSlider(
                value: $starTapSelectionRadius, range: ProjectEditorState.starTapSelectionRadiusRange, step: 1,
                defaultValue: ProjectEditorState.defaultStarTapSelectionRadius
            )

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
            if detectedCount > 0, selectedCount < 6 {
                Text("位置合わせには星を6個以上選択してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert("選択を全解除しますか？", isPresented: $showingClearConfirmation) {
            Button("全解除", role: .destructive, action: onClearSelection)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("すべての星候補の選択を解除します。星候補は削除されません。")
        }
    }
}
