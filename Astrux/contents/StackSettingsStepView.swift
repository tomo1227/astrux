import SwiftUI

struct StackSettingsStepView: View {
    @Binding var beginnerPreset: BeginnerPreset
    @Binding var selectedCustomPresetID: UUID?
    @Binding var skyStackMode: StackMode
    @Binding var groundStackMode: StackMode
    let skySampling: StarProtection.Sampling
    @Binding var blendPolicy: BlendPolicy
    @Binding var percentileValue: Double
    @Binding var sigmaClipSigma: Double
    @Binding var rejection: StackRejectionParameters
    @Binding var weightedStarBoost: Double
    @Binding var featherRadius: Double
    @Binding var exposureCompensation: Double
    let defaultRecommendation: PresetRecommendation
    let sourceImageCount: Int
    let estimatedNoisePercent: Int
    let isProcessing: Bool
    let canCancelProcessing: Bool
    let isCancellingProcessing: Bool
    let customPresets: [UserStackPreset]
    let canSaveCurrentAsCustomPreset: Bool
    let onApplyPreset: (BeginnerPreset) -> Void
    let onApplyCustomPreset: (UUID) -> Void
    let onSaveCurrentAsCustomPreset: (String) -> Void
    let onStartStack: () -> Void
    let onCancelStack: () -> Void

    @State private var showingSaveDialog = false
    @State private var customPresetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("初心者プリセット", selection: $beginnerPreset) {
                ForEach(BeginnerPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: beginnerPreset) { _, newPreset in
                selectedCustomPresetID = nil
                onApplyPreset(newPreset)
            }

            HStack(spacing: 12) {
                Text("保存済みプリセット")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $selectedCustomPresetID) {
                    Text("未選択").tag(nil as UUID?)
                    ForEach(customPresets) { preset in
                        Text(preset.name).tag(Optional(preset.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .onChange(of: selectedCustomPresetID) { _, selectedID in
                    guard let selectedID else { return }
                    onApplyCustomPreset(selectedID)
                }
            }

            Button {
                customPresetName = ""
                showingSaveDialog = true
            } label: {
                Label("現在の設定をプリセット保存", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!canSaveCurrentAsCustomPreset)
            .alert("プリセット保存", isPresented: $showingSaveDialog) {
                TextField("プリセット名", text: $customPresetName)
                Button("保存") {
                    let trimmed = customPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSaveCurrentAsCustomPreset(trimmed)
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("現在のポリシー組み合わせを保存します。")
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
            rejectionWarning(for: skyStackMode)

            if skyStackMode == .drizzleIntegration {
                let scale = Int(skyStackMode.skySampling(using: skySampling).scale)
                Text("出力は縦横\(scale)倍（最大1億6000万画素）。倍率は「星像保護」のRGB Drizzle設定で変更できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if skyStackMode.horizonOverride != nil {
                Text("地上固定と地上マスクが有効な場合、この方式の地平線処理が「星像保護」の設定に優先します。マスクがない場合、両方式の結果は同じです。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Text("地上stackポリシー")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $groundStackMode) {
                    ForEach(AlgorithmRegistry.availableStackPolicies().filter { !$0.isSkyOnly }) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(groundStackMode.featureSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
            rejectionWarning(for: groundStackMode)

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
                    ResettableSlider(
                        value: $percentileValue, range: 0.60...0.98, step: 0.01,
                        defaultValue: defaultRecommendation.percentile
                    )
                }
            }

            if skyStackMode.usesSigmaClipping || groundStackMode.usesSigmaClipping {
                VStack(alignment: .leading, spacing: 4) {
                    Text("σクリッピング係数 k: \(String(format: "%.1f", sigmaClipSigma))")
                        .font(.caption)
                    ResettableSlider(
                        value: $sigmaClipSigma, range: 1.6...4.0, step: 0.1,
                        defaultValue: defaultRecommendation.sigmaClipSigma
                    )
                }
            }

            if skyStackMode == .linearFitClipMean || groundStackMode == .linearFitClipMean {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Linear Fit係数: \(String(format: "%.1f", rejection.linearFitFactor))")
                        .font(.caption)
                    ResettableSlider(
                        value: $rejection.linearFitFactor,
                        range: StackRejectionParameters.linearFitFactorRange, step: 0.5,
                        defaultValue: StackRejectionParameters().linearFitFactor
                    )
                }
            }

            if skyStackMode == .percentileClipMean || groundStackMode == .percentileClipMean {
                VStack(alignment: .leading, spacing: 4) {
                    Text("残す範囲: 中央値の±\(Int((rejection.percentileClipWidth * 100).rounded()))%")
                        .font(.caption)
                    ResettableSlider(
                        value: $rejection.percentileClipWidth,
                        range: StackRejectionParameters.percentileClipWidthRange, step: 0.05,
                        defaultValue: StackRejectionParameters().percentileClipWidth
                    )
                }
            }

            if skyStackMode == .weightedMean || groundStackMode == .weightedMean {
                VStack(alignment: .leading, spacing: 4) {
                    Text("星強調ウェイト: \(String(format: "%.2f", weightedStarBoost))")
                        .font(.caption)
                    ResettableSlider(
                        value: $weightedStarBoost, range: 1.0...2.0, step: 0.05,
                        defaultValue: defaultRecommendation.weightedStarBoost
                    )
                }
            }

            if blendPolicy == .featherBlend {
                VStack(alignment: .leading, spacing: 4) {
                    Text("境界フェザー半径: \(String(format: "%.3f", featherRadius))")
                        .font(.caption)
                    ResettableSlider(
                        value: $featherRadius, range: 0.004...0.05, step: 0.002,
                        defaultValue: defaultRecommendation.featherRadius
                    )
                }
            }

            if blendPolicy == .exposureMerge {
                VStack(alignment: .leading, spacing: 4) {
                    Text("地上露出補正: \(String(format: "%.2f", exposureCompensation))")
                        .font(.caption)
                    ResettableSlider(
                        value: $exposureCompensation, range: 0.0...1.0, step: 0.05,
                        defaultValue: defaultRecommendation.exposureCompensation
                    )
                }
            }

            if sourceImageCount >= 2 {
                Text("推定ノイズ: 約\(estimatedNoisePercent)% (\(sourceImageCount)枚スタック)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("外れ値対策: σクリップは中央値、Kappa-Sigma Clippingは平均から kσ を超える画素を反復して除外します。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Button(action: isProcessing ? onCancelStack : onStartStack) {
                Group {
                    if isProcessing, canCancelProcessing {
                        Label(isCancellingProcessing ? "キャンセル中…" : "スタックを中止", systemImage: "xmark")
                    } else if isProcessing {
                        Label("スタック結果を保存中…", systemImage: "square.and.arrow.down")
                    } else {
                        Label("スタック開始", systemImage: "sparkles")
                    }
                }
                .prominentButtonForeground()
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isProcessing && canCancelProcessing ? .red : nil)
            .controlSize(.large)
            .disabled(
                isProcessing
                    ? (!canCancelProcessing || isCancellingProcessing)
                    : sourceImageCount < 2
            )
        }
    }

    @ViewBuilder
    private func rejectionWarning(for mode: StackMode) -> some View {
        if let message = StackRejectionGuide.warning(
            for: mode, frameCount: sourceImageCount, sigma: sigmaClipSigma, rejection: rejection)
        {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}
