import SwiftUI

struct ForegroundProtectionStepView: View {
    @Binding var showOverview: Bool
    @Binding var brushMode: GroundBrushMode
    @Binding var brushSize: Double
    @Binding var brushStrength: Double
    let onResetBrush: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
