import SwiftUI

struct ForegroundProtectionStepView: View {
    @Binding var protectForeground: Bool
    @Binding var featherAdjustment: Double
    let effectiveFeather: Double
    @Binding var showOverview: Bool
    @Binding var brushMode: GroundBrushMode
    @Binding var brushSize: Double
    @Binding var brushStrength: Double
    let onResetBrush: () -> Void

    var body: some View {
        Toggle("地上を保護する", isOn: $protectForeground)

        if protectForeground {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("境界ぼかし")
                        .font(.subheadline)
                    Text("ぼかし微調整: \(featherAdjustment.formatted(.number.precision(.fractionLength(2))))")
                    Stepper("", value: $featherAdjustment, in: -0.15...0.20, step: 0.01)
                    Text("現在のぼかし: \(Int(effectiveFeather * 100))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("overview表示", isOn: $showOverview)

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

                Button("ブラシ選択をリセット", action: onResetBrush)
                    .font(.caption)
            }
        }
    }
}
