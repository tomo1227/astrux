import SwiftUI

struct ForegroundProtectionStepView: View {
    @Binding var showOverview: Bool
    @Binding var brushMode: GroundBrushMode
    @Binding var brushSize: Double
    @Binding var brushStrength: Double
    @Binding var detectionModel: GroundDetectionModel
    @Binding var sam3InputResolution: SAM3InputResolution
    let canDetectGround: Bool
    let isDetectingGround: Bool
    let detectionMessage: String?
    let onDetectGround: () -> Void
    let canUndoBrush: Bool
    let canRedoBrush: Bool
    let onUndoBrush: () -> Void
    let onRedoBrush: () -> Void
    let onResetBrush: () -> Void

    @State private var showingResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("overview表示", isOn: $showOverview)

            VStack(alignment: .leading, spacing: 4) {
                #if os(macOS)
                Text("検出モデル")
                    .accessibilityHidden(true)
                #endif
                Picker("検出モデル", selection: $detectionModel) {
                    ForEach(GroundDetectionModel.allCases) { model in
                        Text(model.displayName).tag(model)
                    }
                }
                .pickerStyle(.segmented)
                .tint(.blue)
                #if os(macOS)
                .labelsHidden()
                #endif
                .disabled(isDetectingGround)
            }

            if detectionModel == .sam3 {
                Picker("高精細の入力解像度", selection: $sam3InputResolution) {
                    ForEach(SAM3InputResolution.allCases) { resolution in
                        Text("\(resolution.rawValue) × \(resolution.rawValue)").tag(resolution)
                    }
                }
                .disabled(isDetectingGround)
            }

            if let reason = detectionModel.unavailabilityReason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if detectionModel == .sam3, let reason = sam3InputResolution.unavailabilityReason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button("地上を自動検出", systemImage: "wand.and.stars", action: onDetectGround)
                .buttonStyle(.bordered)
                .disabled(
                    !canDetectGround || isDetectingGround || detectionModel.unavailabilityReason != nil
                        || (detectionModel == .sam3 && sam3InputResolution.unavailabilityReason != nil))

            if !isDetectingGround, let detectionMessage {
                Text(detectionMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Text("ブラシ設定")
                .font(.subheadline)

            Picker("ブラシモード", selection: $brushMode) {
                ForEach(GroundBrushMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .tint(.blue)
            #if os(macOS)
            .labelsHidden()
            #endif

            Text("ブラシサイズ: \(brushSizePercentage)%")
            ResettableSlider(value: $brushSize, range: 0.003...0.20, defaultValue: ProjectEditorState().brushSize)

            Text("ブラシ強さ: \(Int(brushStrength * 100))%")
            ResettableSlider(value: $brushStrength, range: 0.1...1.0, defaultValue: ProjectEditorState().brushStrength)

            HStack(spacing: 10) {
                Button {
                    onUndoBrush()
                } label: {
                    Label("戻す", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canUndoBrush)

                Button {
                    onRedoBrush()
                } label: {
                    Label("進む", systemImage: "arrow.uturn.forward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canRedoBrush)
            }

            Button(role: .destructive) {
                showingResetConfirmation = true
            } label: {
                Label("ブラシ選択をリセット", systemImage: "trash")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.regular)

            // ボタンの少し下までスライドしやすくするための余白。
            Color.clear.frame(height: 18)
        }
        .alert("ブラシ選択をリセットしますか？", isPresented: $showingResetConfirmation) {
            Button("リセット", role: .destructive, action: onResetBrush)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("地上として指定した範囲をすべて消去します。")
        }
    }

    private var brushSizePercentage: String {
        let percentage = brushSize * 100
        let precision = percentage < 1 ? 1 : 0
        return percentage.formatted(.number.precision(.fractionLength(precision)))
    }
}
