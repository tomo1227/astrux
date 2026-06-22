import SwiftUI

struct StackSettingsStepView: View {
    @Binding var beginnerPreset: BeginnerPreset
    @Binding var skyStackMode: StackMode
    @Binding var groundStackMode: StackMode
    @Binding var blendPolicy: BlendPolicy
    @Binding var percentileValue: Double
    @Binding var sigmaClipSigma: Double
    @Binding var weightedStarBoost: Double
    @Binding var featherRadius: Double
    @Binding var exposureCompensation: Double
    let sourceImageCount: Int
    let estimatedNoisePercent: Int
    let isProcessing: Bool
    let onApplyPreset: (BeginnerPreset) -> Void
    let onStartStack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("初心者プリセット", selection: $beginnerPreset) {
                ForEach(BeginnerPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: beginnerPreset) { _, newPreset in
                onApplyPreset(newPreset)
            }

            HStack(spacing: 12) {
                Text("星stackポリシー")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $skyStackMode) {
                    ForEach(AlgorithmRegistry.availableStackPolicies()) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(skyStackMode.featureSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Text("地上stackポリシー")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $groundStackMode) {
                    ForEach(AlgorithmRegistry.availableStackPolicies()) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(groundStackMode.featureSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Text("空・地上合成ポリシー")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $blendPolicy) {
                    ForEach(AlgorithmRegistry.availableBlendPolicies()) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(blendPolicy.featureSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if skyStackMode == .percentile || groundStackMode == .percentile {
                VStack(alignment: .leading, spacing: 4) {
                    Text("percentile p: \(Int((percentileValue * 100).rounded()))%")
                        .font(.caption)
                    Slider(value: $percentileValue, in: 0.60...0.98, step: 0.01)
                }
            }

            if skyStackMode == .sigmaClipMean || groundStackMode == .sigmaClipMean {
                VStack(alignment: .leading, spacing: 4) {
                    Text("sigma clipping係数 k: \(String(format: "%.1f", sigmaClipSigma))")
                        .font(.caption)
                    Slider(value: $sigmaClipSigma, in: 1.6...4.0, step: 0.1)
                }
            }

            if skyStackMode == .weightedMean || groundStackMode == .weightedMean {
                VStack(alignment: .leading, spacing: 4) {
                    Text("星強調ウェイト: \(String(format: "%.2f", weightedStarBoost))")
                        .font(.caption)
                    Slider(value: $weightedStarBoost, in: 1.0...2.0, step: 0.05)
                }
            }

            if blendPolicy == .featherBlend {
                VStack(alignment: .leading, spacing: 4) {
                    Text("境界フェザー半径: \(String(format: "%.3f", featherRadius))")
                        .font(.caption)
                    Slider(value: $featherRadius, in: 0.004...0.05, step: 0.002)
                }
            }

            if blendPolicy == .exposureMerge {
                VStack(alignment: .leading, spacing: 4) {
                    Text("地上露出補正: \(String(format: "%.2f", exposureCompensation))")
                        .font(.caption)
                    Slider(value: $exposureCompensation, in: 0.0...1.0, step: 0.05)
                }
            }

            if sourceImageCount >= 2 {
                Text("推定ノイズ: 約\(estimatedNoisePercent)% (\(sourceImageCount)枚スタック)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("外れ値対策: sigma clipping は平均 μ から kσ を超える画素を除外し、飛行機・衛星・ホットピクセルの影響を抑えます。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Button(action: onStartStack) {
                Label("スタック開始", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || sourceImageCount < 2)
        }
    }
}
