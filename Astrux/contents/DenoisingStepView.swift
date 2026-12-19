import SwiftUI

struct DenoisingStepView: View {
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

    private let available: [SharpeningMethod] = [
        .bm3d, .nonLocalMeans, .waveletDenoise,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !hasStack {
                Label("スタックを実行するとノイズ除去できます。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("上から順に画像全体の輝度ノイズを除去します。元のスタックは保持されます。")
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
                }
                .disabled(isProcessing)
                Button(action: isProcessing ? onCancelProcessing : onApply) {
                    Label(
                        isProcessing
                            ? (canCancelProcessing ? (isCancellingProcessing ? "キャンセル中…" : "ノイズ除去を中止") : "ノイズ除去結果を保存中…")
                            : "ノイズ除去を適用",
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
                    Toggle("処理前後を比較", isOn: $showBeforeAfter)
                    Button("ノイズ除去前に戻す", action: onReset)
                }
                .disabled(isProcessing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
