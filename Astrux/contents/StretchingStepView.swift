import SwiftUI

struct StretchingStepView: View {
    @Binding var method: StretchMethod
    @Binding var parameters: StretchParameters
    let canStretch: Bool
    let isProcessing: Bool
    let isApplied: Bool
    let onApply: () -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Linearスタックを保持したまま、表示・書き出し用の非線形画像を生成します。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !canStretch {
                Label("スタックを作成するとStretchを調整できます。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                Picker("アルゴリズム", selection: $method) {
                    ForEach(StretchMethod.allCases) { method in
                        Text(method.displayName).tag(method)
                    }
                }

                switch method {
                case .mtf:
                    parameterSlider(
                        "中間調", value: $parameters.midtones, range: 0.01...0.49,
                        valueText: parameters.midtones.formatted(.number.precision(.fractionLength(2))))
                    Text("小さい値ほど暗部を強く持ち上げます。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .asinh:
                    parameterSlider(
                        "強度", value: $parameters.asinhStrength, range: 0.1...30,
                        valueText: parameters.asinhStrength.formatted(.number.precision(.fractionLength(1))))
                case .histogram:
                    parameterSlider(
                        "黒点（下位%）", value: $parameters.blackPoint, range: 0...0.1,
                        valueText: (parameters.blackPoint * 100).formatted(.number.precision(.fractionLength(2))))
                    parameterSlider(
                        "白点（上位%）", value: $parameters.whitePoint, range: 0.9...1,
                        valueText: ((1 - parameters.whitePoint) * 100).formatted(.number.precision(.fractionLength(2))))
                    Text("画像ヒストグラムの指定パーセンタイルを黒点・白点に設定します。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .localContrast:
                    parameterSlider(
                        "強度", value: $parameters.localContrastAmount, range: 0...2,
                        valueText: parameters.localContrastAmount.formatted(.number.precision(.fractionLength(1))))
                    parameterSlider(
                        "半径", value: $parameters.localContrastRadius, range: 0.5...32,
                        valueText: parameters.localContrastRadius.formatted(.number.precision(.fractionLength(1))))
                case .blanshanLinked, .blanshanUnlinked:
                    parameterSlider(
                        "背景の明るさ（表示）", value: $parameters.blanshanDisplayBackground, range: 0.1...0.7,
                        valueText: parameters.blanshanDisplayBackground.formatted(
                            .percent.precision(.fractionLength(0))))
                    parameterSlider(
                        "カーブ", value: $parameters.blanshanCurve, range: 1...3,
                        valueText: parameters.blanshanCurve.formatted(.number.precision(.fractionLength(2))))
                    parameterSlider(
                        "クリップ", value: $parameters.blanshanClip, range: 0...5,
                        valueText: parameters.blanshanClip.formatted(.number.precision(.fractionLength(1))))
                    Text(
                        method == .blanshanLinked
                            ? "RGB共通の背景基準で色バランスを保ちます。"
                            : "RGB各チャンネルの背景基準を個別に計算します。"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Button(action: onApply) {
                    Label(isApplied ? "Stretchを更新" : "Stretchを適用", systemImage: "slider.horizontal.3")
                        .prominentButtonForeground()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing)

                if isApplied || method != .mtf || parameters != StretchParameters() {
                    Button("Stretchをリセット", systemImage: "arrow.counterclockwise", action: onReset)
                        .disabled(isProcessing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isProcessing)
    }

    private func parameterSlider(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>, valueText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}
