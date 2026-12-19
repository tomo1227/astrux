import SwiftUI

struct CorrectionStepView: View {
    @Binding var methods: [SharpeningMethod]
    @Binding var showBeforeAfter: Bool
    let hasStack: Bool
    let applied: [SharpeningMethod]
    let isProcessing: Bool
    let canCancelProcessing: Bool
    let isCancellingProcessing: Bool
    let onApply: () -> Void
    let onCancelProcessing: () -> Void
    let onReset: () -> Void

    private let opticalMethods: [SharpeningMethod] = [
        .radialComa, .sagittalFlare, .astigmatismHorizontal, .astigmatismVertical,
        .spatialAstigmatism, .rgbRegistration, .channelPSF,
    ]
    private let motionMethods: [SharpeningMethod] = [
        .estimatedBlur, .blindDeconvolution, .multiFrameRestoration, .trackingHorizontal,
        .trackingVertical, .trackingDiagonalDown, .trackingDiagonalUp,
    ]
    private let generalRestorationMethods: [SharpeningMethod] = [
        .richardsonLucy, .wiener, .spatialPSF, .splitBregman,
    ]

    private var available: [SharpeningMethod] {
        opticalMethods + motionMethods + generalRestorationMethods
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !hasStack {
                Label("スタックを実行すると補正・復元できます。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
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
                        if opticalMethods.contains(where: { !methods.contains($0) }) {
                            Section("レンズ・色収差") {
                                ForEach(opticalMethods.filter { !methods.contains($0) }) { method in
                                    Button(method.rawValue) { methods.append(method) }
                                }
                            }
                        }
                        if motionMethods.contains(where: { !methods.contains($0) }) {
                            Section("撮影ブレ・追尾ズレ・シーイング") {
                                ForEach(motionMethods.filter { !methods.contains($0) }) { method in
                                    Button(method.rawValue) { methods.append(method) }
                                }
                            }
                        }
                        if generalRestorationMethods.contains(where: { !methods.contains($0) }) {
                            Section("汎用PSF復元") {
                                ForEach(generalRestorationMethods.filter { !methods.contains($0) }) { method in
                                    Button(method.rawValue) { methods.append(method) }
                                }
                            }
                        }
                    }
                    .disabled(available.allSatisfy(methods.contains))
                }
                .disabled(isProcessing)
                Button(action: isProcessing ? onCancelProcessing : onApply) {
                    Label(
                        isProcessing
                            ? (canCancelProcessing ? (isCancellingProcessing ? "キャンセル中…" : "補正・復元を中止") : "補正結果を保存中…")
                            : "補正・復元を適用",
                        systemImage: isProcessing && canCancelProcessing ? "xmark" : "sparkles"
                    )
                    .prominentButtonForeground()
                }
                .buttonStyle(.borderedProminent)
                .tint(isProcessing && canCancelProcessing ? .red : nil)
                .disabled(isProcessing ? (!canCancelProcessing || isCancellingProcessing) : methods.isEmpty)
            }
            if !applied.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("適用済み：\(applied.map(\.rawValue).joined(separator: " → "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("補正前後を比較", isOn: $showBeforeAfter)
                    Button("元のスタックに戻す", action: onReset)
                }
                .disabled(isProcessing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
