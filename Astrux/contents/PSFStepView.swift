import SwiftUI

struct PSFStepView: View {
    enum EstimationState {
        case notEstimated
        case estimating
        case estimated([StarPSF.Fit])
        case failed(String)
    }

    @Binding var model: StarPSF.Model
    let selectedCount: Int
    let isProcessing: Bool
    let estimationState: EstimationState
    let onEstimate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ベース写真の選択した星に円形のモデルを当てはめます。")
                .foregroundStyle(.secondary)
            Picker("モデル", selection: $model) {
                ForEach(StarPSF.Model.allCases) { model in
                    Text(model.rawValue).tag(model)
                }
            }
            .pickerStyle(.segmented)
            Button(action: onEstimate) {
                Label("PSFを推定", systemImage: "scope")
                    .prominentButtonForeground()
            }
            .buttonStyle(.borderedProminent)
            .disabled(isProcessing || selectedCount == 0)
            switch estimationState {
            case .notEstimated:
                Label("未推定（任意）", systemImage: "circle")
                    .foregroundStyle(.secondary)
            case .estimating:
                Label("PSF推定中…", systemImage: "hourglass")
            case .failed(let error):
                Label("PSF推定に失敗", systemImage: "exclamationmark.triangle")
                Text(error)
                    .foregroundStyle(.secondary)
            case .estimated(let result):
                Label("PSF推定済み", systemImage: "checkmark.circle")
                Text("推定できた星: \(result.count) / 最大100個")
                Text("FWHMの中央値: \(median(result.map(\.fwhm)), format: .number.precision(.fractionLength(2))) px")
                Text(
                    "\(model == .gaussian ? "σ" : "α")の中央値: \(median(result.map(\.scale)), format: .number.precision(.fractionLength(2))) px"
                )
                let betas = result.compactMap(\.beta)
                if model == .moffat, !betas.isEmpty {
                    Text("βの中央値: \(median(betas), format: .number.precision(.fractionLength(2)))")
                }
                Text("推定結果は画像に適用されません。飽和した星や画像の端の星は除外します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isProcessing)
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
