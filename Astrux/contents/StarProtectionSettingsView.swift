import SwiftUI

struct StarProtectionSettingsView: View {
    @Binding var options: StarProtection
    let frames: [StackImage]
    let frameNames: [String]
    @State private var showingFrameReview = false
    @State private var isAutomaticSelectionExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            frameSelection

            HStack(spacing: 12) {
                Text("合成時の重み")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $options.weighting) {
                    ForEach(StarProtection.Weighting.allCases) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            HStack(spacing: 12) {
                Text("補間・再構成")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $options.sampling) {
                    ForEach(StarProtection.Sampling.allCases) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            Toggle("画面周辺の歪みを補正", isOn: $options.reduceDistortion)
            Toggle("地上固定", isOn: $options.freezeGround)
            HStack(spacing: 12) {
                Text("地平線の合成")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("", selection: $options.horizon) {
                    ForEach(StarProtection.Horizon.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!options.freezeGround)
            }
            if options.freezeGround && options.horizon != .standard {
                Text("地上マスクが必要です。地平線付近の合成方法を切り替えます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if options.sampling.scale > 1 {
                Text("RGB Drizzleは出力が1億6000万画素までです。CFA/BayerのRAW直接処理には対応していません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingFrameReview) {
            FrameReviewView(
                frames: frames,
                frameNames: frameNames,
                excludedFrames: $options.excludedFrames,
                selectedFrame: frames.isEmpty ? 0 : 0
            )
        }
    }

    private var frameSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            disclosureRow(title: "自動フレーム選別", isExpanded: $isAutomaticSelectionExpanded)
            if isAutomaticSelectionExpanded {
                automaticSelection
                    #if os(iOS)
                    // Keep the switch track inside the disclosure row's clipping bounds.
                    .padding(.trailing, 4)
                    #endif
            }

            Button("フレームを手動除外", systemImage: "photo.on.rectangle.angled") {
                showingFrameReview = true
            }
            .buttonStyle(.bordered)
            .disabled(frames.isEmpty)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func disclosureRow(title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack {
                Text(title)
                    .font(.body)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded.wrappedValue ? Text("展開中") : Text("閉じています"))
        .accessibilityAddTraits(.isButton)
    }

    private var automaticSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(StarProtection.Metric.allCases) { metric in
                Toggle(
                    isOn: Binding(
                        get: { options.metrics.contains(metric) },
                        set: { enabled in
                            if enabled {
                                options.metrics.insert(metric)
                            } else {
                                options.metrics.remove(metric)
                            }
                            // Roundness and eccentricity rank the same axis ratio.
                            if enabled && metric == .roundness { options.metrics.remove(.eccentricity) }
                            if enabled && metric == .eccentricity { options.metrics.remove(.roundness) }
                        })
                ) {
                    Text(metric.rawValue)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Stepper(value: $options.keepPercent, in: 5...100, step: 5) {
                Text("上位 \(options.keepPercent)% を採用")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(options.metrics.isEmpty)
            if options.metrics.contains(.custom) {
                Stepper(value: $options.snrWeight, in: 0...100, step: 5) {
                    Text("SNR：\(options.snrWeight)")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Stepper(value: $options.fwhmWeight, in: 0...100, step: 5) {
                    Text("FWHM：\(options.fwhmWeight)")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Stepper(value: $options.countWeight, in: 0...100, step: 5) {
                    Text("検出星数：\(options.countWeight)")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
