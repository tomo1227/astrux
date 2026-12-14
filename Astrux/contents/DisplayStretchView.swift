import SwiftUI

/// Preview-only stretch controls. Adjusting these re-renders the on-screen preview
/// through StretchProcessor.renderPreview without touching the linear source data
/// or any saved processing results.
struct DisplayStretchView: View {
    @Binding var isEnabled: Bool
    @Binding var parameters: StretchTransform.Parameters
    let isSourceStretchable: Bool
    let isProcessing: Bool
    let onAuto: () -> Void

    private let methods: [StretchTransform.Method] = StretchTransform.Method.allCases

    private var methodInfo: String {
        switch parameters.method {
        case .autoMTF:
            "自動MTFは画像の輝度分布から最適なBlack PointとMidtonesを推定します。まずはこちらをお試しください。"
        case .manualMTF:
            "中間調を中心に階調を引き上げます。Midtonesを下げるほど暗部が持ち上がり、明るい星のハイライトを保持します。"
        case .asinh:
            "暗部の微弱な信号を強調しながら、明るい星の色を保ったままハイライトの飽和を抑えます。"
        case .histogram:
            "Black Point〜White Pointの範囲を0〜1に再マッピングし、Gammaで明るさのバランスを調整します。"
        case .clahe:
            "局所的な輝度差を強調します。輝度成分のみを処理するため色は変化しません。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isSourceStretchable {
                Label(
                    "スタック済みの画像が表示されているときに調整できます。",
                    systemImage: "info.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                Toggle("表示ストレッチ", isOn: $isEnabled)

                if isEnabled {
                    Picker("方式", selection: $parameters.method) {
                        ForEach(methods, id: \.self) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(methodInfo)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    switch parameters.method {
                    case .autoMTF:
                        HStack {
                            Button(action: onAuto) {
                                Label("自動推定", systemImage: "wand.and.stars")
                            }
                        }
                    case .manualMTF:
                        ResettableSlider(
                            value: $parameters.midtones, range: 0.001...0.999, step: 0.005,
                            defaultValue: 0.5)
                        parameterCaption("Midtones", value: parameters.midtones)
                        ResettableSlider(
                            value: $parameters.blackPoint, range: 0...0.95, step: 0.005, defaultValue: 0)
                        parameterCaption("Black Point", value: parameters.blackPoint)
                        ResettableSlider(
                            value: $parameters.whitePoint, range: 0.05...1, step: 0.005, defaultValue: 1)
                        parameterCaption("White Point", value: parameters.whitePoint)
                    case .asinh:
                        ResettableSlider(
                            value: $parameters.stretchFactor, range: 1...50, step: 0.5, defaultValue: 10)
                        parameterCaption("Stretch Factor", value: parameters.stretchFactor)
                        ResettableSlider(
                            value: $parameters.blackPoint, range: 0...0.95, step: 0.005, defaultValue: 0)
                        parameterCaption("Black Point", value: parameters.blackPoint)
                    case .histogram:
                        ResettableSlider(
                            value: $parameters.blackPoint, range: 0...0.95, step: 0.005, defaultValue: 0)
                        parameterCaption("Black Point", value: parameters.blackPoint)
                        ResettableSlider(
                            value: $parameters.whitePoint, range: 0.05...1, step: 0.005, defaultValue: 1)
                        parameterCaption("White Point", value: parameters.whitePoint)
                        ResettableSlider(
                            value: $parameters.gamma, range: 0.2...3, step: 0.05, defaultValue: 1)
                        parameterCaption("Gamma", value: parameters.gamma)
                    case .clahe:
                        ResettableSlider(
                            value: Binding(
                                get: { Double(parameters.claheTileCount) },
                                set: { parameters.claheTileCount = Int($0) }
                            ), range: 2...16, step: 1, defaultValue: 8)
                        parameterCaption("タイル数", value: Double(parameters.claheTileCount))
                        ResettableSlider(
                            value: $parameters.claheClipLimit, range: 1...10, step: 0.5, defaultValue: 3)
                        parameterCaption("クリップ制限", value: parameters.claheClipLimit)
                        ResettableSlider(
                            value: $parameters.claheStrength, range: 0...1, step: 0.05, defaultValue: 0.7)
                        parameterCaption("強度", value: parameters.claheStrength)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isProcessing)
    }

    private func parameterCaption(_ name: String, value: Double) -> some View {
        Text("\(name)：\(value, specifier: "%.3f")")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
