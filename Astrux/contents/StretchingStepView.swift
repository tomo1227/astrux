import SwiftUI

struct StretchingStepView: View {
    @Binding var method: StretchMethod
    @Binding var parameters: StretchParameters
    @Binding var pixelMathMode: Bool
    @Binding var pixelMathSettings: PixelMathSettings
    let sourceNames: [String]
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
                Picker("処理", selection: $pixelMathMode) {
                    Text("Stretch").tag(false)
                    Text("Pixel Math").tag(true)
                }
                .pickerStyle(.segmented)

                if pixelMathMode {
                    pixelMathControls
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
                            valueText: ((1 - parameters.whitePoint) * 100).formatted(
                                .number.precision(.fractionLength(2))))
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
                            "背景目標", value: $parameters.blanshanTargetBackground, range: 0.05...0.45,
                            valueText: parameters.blanshanTargetBackground.formatted(
                                .number.precision(.fractionLength(2))))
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isProcessing)
    }

    private var pixelMathControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("$T はLinearスタックです。式をRGB各チャンネルに適用します。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("数式", text: $pixelMathSettings.expression, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if !os(macOS)
            .textInputAutocapitalization(.never)
                #endif
            Text("例: mtf(0.25, $T)  /  ($T + I1) / 2")
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField("パラメータ", text: $pixelMathSettings.parameters, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if !os(macOS)
            .textInputAutocapitalization(.never)
                #endif
            Text("例: $T * factor + offset、mtf(midtones, $T)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if pixelMathSettings.parameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("標準パラメータを入力") {
                    pixelMathSettings.parameters = PixelMathSettings.defaultParameters
                }
            }
            ForEach(pixelMathSettings.imageIndices.indices, id: \.self) { index in
                Picker("I\(index + 1)", selection: $pixelMathSettings.imageIndices[index]) {
                    Text("写真を選択").tag(nil as Int?)
                    ForEach(sourceNames.indices, id: \.self) { source in
                        Text(sourceNames[source]).tag(Optional(source))
                    }
                }
            }
            HStack {
                Button("画像変数を追加", systemImage: "plus") {
                    pixelMathSettings.imageIndices.append(nil)
                }
                .disabled(pixelMathSettings.imageIndices.count >= 10 || sourceNames.isEmpty)
                if !pixelMathSettings.imageIndices.isEmpty {
                    Button("最後を削除", systemImage: "minus") {
                        pixelMathSettings.imageIndices.removeLast()
                    }
                }
            }
            if !pixelMathSettings.imageIndices.isEmpty {
                Text("元写真は自動で位置合わせされません。同じサイズの画像を選んでください。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Toggle("結果を再スケール", isOn: $pixelMathSettings.rescale)
            Text("オフでは計算結果を0〜1に切り詰めます。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button(action: onApply) {
                Label(isApplied ? "Pixel Mathを更新" : "Pixel Mathを適用", systemImage: "function")
                    .prominentButtonForeground()
            }
            .buttonStyle(.borderedProminent)
            .disabled(pixelMathSettings.expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if isApplied || pixelMathSettings != PixelMathSettings() {
                Button("Pixel Mathをリセット", systemImage: "arrow.counterclockwise", action: onReset)
            }
        }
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
