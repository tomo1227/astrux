import SwiftUI

struct StarProtectionSettingsView: View {
    @Binding var options: StarProtection
    let frames: [StackImage]
    let frameNames: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            frameSelection

            Picker("星像による重み付け", selection: $options.weighting) {
                ForEach(StarProtection.Weighting.allCases) { method in
                    Text(method.rawValue).tag(method)
                }
            }
            Text("星像による重み付けは、次のステップで平均系のスタック方式を選んだ場合に適用されます。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("補間・再構成", selection: $options.sampling) {
                ForEach(StarProtection.Sampling.allCases) { method in
                    Text(method.rawValue).tag(method)
                }
            }
            Toggle("画面周辺の歪みを補正", isOn: $options.reduceDistortion)
            Toggle("地上固定", isOn: $options.freezeGround)
            Picker("地平線付近", selection: $options.horizon) {
                ForEach(StarProtection.Horizon.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .disabled(!options.freezeGround)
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
        .padding(.trailing, 8)
    }

    private var frameSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup("自動フレーム選別") {
                automaticSelection
            }
            DisclosureGroup("フレームを確認・手動除外") {
                ForEach(frames.indices, id: \.self) { i in
                    Toggle(
                        isOn: Binding(
                            get: { !options.excludedFrames.contains(i) },
                            set: { included in
                                if included {
                                    options.excludedFrames.remove(i)
                                } else {
                                    options.excludedFrames.insert(i)
                                }
                            })
                    ) {
                        HStack {
                            Image(stackImage: frames[i])
                                .resizable()
                                .scaledToFit()
                                .frame(width: 64, height: 48)
                                .accessibilityHidden(true)
                            if frameNames.indices.contains(i) {
                                Text("\(i + 1). \(frameNames[i])")
                            } else {
                                Text("写真 \(i + 1)")
                            }
                        }

                    }
                }
                Text("オフにした写真は空のスタックからのみ除外します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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
