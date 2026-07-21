import SwiftUI

struct ForegroundProtectionStepView: View {
    @Binding var showOverview: Bool
    @Binding var brushMode: GroundBrushMode
    @Binding var brushSize: Double
    @Binding var brushStrength: Double
    @Binding var groundDetectionMaxDimension: Double
    let isAutoDetectingGround: Bool
    let canUndoBrush: Bool
    let canRedoBrush: Bool
    let onAutoDetectGround: () -> Void
    let onUndoBrush: () -> Void
    let onRedoBrush: () -> Void
    let onResetBrush: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("overview表示", isOn: $showOverview)

            Text("自動検出")
                .font(.subheadline.weight(.semibold))

            Text("検出解像度(--max-dimension): \(Int(groundDetectionMaxDimension.rounded()))")
            Slider(value: $groundDetectionMaxDimension, in: 512...4096, step: 64)

            Button(action: onAutoDetectGround) {
                Label("地上を自動検出", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isAutoDetectingGround)

            Text("ブラシ設定")
                .font(.subheadline)

            Picker("ブラシモード", selection: $brushMode) {
                ForEach(GroundBrushMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text("ブラシサイズ: \(Int(brushSize * 100))%")
            Slider(value: $brushSize, in: 0.01...0.20)

            Text("ブラシ強さ: \(Int(brushStrength * 100))%")
            Slider(value: $brushStrength, in: 0.1...1.0)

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

            Button(role: .destructive, action: onResetBrush) {
                Label("ブラシ選択をリセット", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            
            // ボタンの少し下までスライドしやすくするための余白。
            Color.clear.frame(height: 18)
        }
    }
}
