import SwiftUI

struct CorrectionStepView: View {
    @Binding var methods: [SharpeningMethod]
    @Binding var showBeforeAfter: Bool
    let hasStack: Bool
    let applied: [SharpeningMethod]
    let isProcessing: Bool
    let onApply: () -> Void
    let onReset: () -> Void

    private let available: [SharpeningMethod] = [
        .radialComa, .sagittalFlare, .estimatedBlur, .blindDeconvolution,
        .astigmatismHorizontal, .astigmatismVertical, .spatialAstigmatism,
        .trackingHorizontal, .trackingVertical, .trackingDiagonalDown, .trackingDiagonalUp,
        .rgbRegistration, .channelPSF, .richardsonLucy, .multiFrameRestoration,
        .wiener, .spatialPSF, .bm3d, .nonLocalMeans, .waveletDenoise,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !hasStack {
                Label("スタックを実行すると補正できます。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                Text("上から順に画像全体に適用します。元のスタックは保持されます。")
                    .foregroundStyle(.secondary)
                Text("星像を推定する方式には飽和していない星を3個以上選択してください。複数フレーム復元は等倍スタックと元画像最大16枚を使用します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(methods.enumerated()), id: \.element) { index, method in
                    HStack {
                        Text("\(index + 1). \(method.rawValue)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("上へ：\(method.rawValue)", systemImage: "arrow.up") {
                            methods.swapAt(index, index - 1)
                        }
                        .disabled(index == 0)
                        Button("下へ：\(method.rawValue)", systemImage: "arrow.down") {
                            methods.swapAt(index, index + 1)
                        }
                        .disabled(index == methods.count - 1)
                        Button {
                            methods.remove(at: index)
                        } label: {
                            Label("削除：\(method.rawValue)", systemImage: "minus.circle")
                                .foregroundStyle(.red)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
                Menu("方式を追加", systemImage: "plus") {
                    ForEach(available.filter { !methods.contains($0) }) { method in
                        Button(method.rawValue) { methods.append(method) }
                    }
                }
                .disabled(available.allSatisfy(methods.contains))
                Button(action: onApply) {
                    Label("補正を適用", systemImage: "sparkles")
                        .prominentButtonForeground()
                }
                .buttonStyle(.borderedProminent)
                .disabled(methods.isEmpty)
            }
            if !applied.isEmpty {
                Text("適用済み：\(applied.map(\.rawValue).joined(separator: " → "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("補正前後を比較", isOn: $showBeforeAfter)
                Button("元のスタックに戻す", action: onReset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isProcessing)
    }
}
