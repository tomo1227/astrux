import SwiftUI

struct StackSettingsStepView: View {
    @Binding var stackMode: StackMode
    let sourceImageCount: Int
    let estimatedNoisePercent: Int
    let isProcessing: Bool
    let onStartStack: () -> Void

    var body: some View {
        Picker("合成方式", selection: $stackMode) {
            ForEach(StackMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)

        if sourceImageCount >= 2 {
            Text("推定ノイズ: 約\(estimatedNoisePercent)% (\(sourceImageCount)枚スタック)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Button(action: onStartStack) {
            Label("スタック開始", systemImage: "sparkles")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(isProcessing || sourceImageCount < 2)
    }
}
