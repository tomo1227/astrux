import SwiftUI

struct StarProtectionSettingsView: View {
    @Binding var options: StarProtection
    let frames: [StackImage]
    let frameNames: [String]
    @State private var lastTappedFrame: Int?
    @State private var showingFrameReview = false
    @State private var isManualSelectionExpanded = false
    private static let frameGridColumnCount = 3
    #if os(macOS)
    @FocusState private var focusedFrame: Int?
    #endif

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
                        Text(mode.rawValue).tag(mode)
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
            if let lastTappedFrame, frames.indices.contains(lastTappedFrame) {
                FrameReviewView(
                    frames: frames, frameNames: frameNames, excludedFrames: $options.excludedFrames,
                    selectedFrame: lastTappedFrame
                )
            }
        }
    }

    private var frameSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup("自動フレーム選別") {
                automaticSelection
                    #if os(iOS)
                // Keep the switch track inside the disclosure group's clipping bounds.
                .padding(.trailing, 4)
                    #endif
            }
            DisclosureGroup("フレームを確認・手動除外", isExpanded: $isManualSelectionExpanded) {
                manualSelection
            }
            #if os(macOS)
            .onChange(of: isManualSelectionExpanded) { _, isExpanded in
                guard isExpanded, !frames.isEmpty else { return }
                focusedFrame = lastTappedFrame.flatMap { frames.indices.contains($0) ? $0 : nil } ?? 0
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var manualSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("拡大して確認", systemImage: "magnifyingglass") {
                showingFrameReview = true
            }
            .buttonStyle(.bordered)
            .disabled(lastTappedFrame.map { !frames.indices.contains($0) } ?? true)

            Text("チェックした写真は空のスタックからのみ除外します。")
                .font(.caption)
                .foregroundStyle(.secondary)

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(minimum: 0), spacing: 6), count: Self.frameGridColumnCount),
                spacing: 6
            ) {
                ForEach(frames.indices, id: \.self) { index in
                    frameTile(index)
                }
            }
            #if os(macOS)
            .onMoveCommand { direction in
                guard let focusedFrame,
                    let next = Self.nextFrameIndex(from: focusedFrame, direction: direction, count: frames.count)
                else { return }
                self.focusedFrame = next
            }
            .onChange(of: focusedFrame) { _, index in
                if let index, frames.indices.contains(index) {
                    lastTappedFrame = index
                }
            }
            #endif
        }
    }

    private func frameTile(_ index: Int) -> some View {
        let isExcluded = options.excludedFrames.contains(index)
        let shape = RoundedRectangle(cornerRadius: 6)
        let label = frameNames.indices.contains(index) ? "\(index + 1). \(frameNames[index])" : "写真 \(index + 1)"

        return Button {
            lastTappedFrame = index
            #if os(macOS)
            focusedFrame = index
            #endif
            if isExcluded {
                options.excludedFrames.remove(index)
            } else {
                options.excludedFrames.insert(index)
            }
        } label: {
            Color.black
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(stackImage: frames[index])
                        .resizable()
                        .scaledToFit()
                }
                .overlay(alignment: .topTrailing) {
                    if isExcluded {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(4)
                    }
                }
                .clipShape(shape)
                .overlay {
                    if lastTappedFrame == index {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .focused($focusedFrame, equals: index)
        #endif
        .accessibilityLabel(label)
        .accessibilityValue(isExcluded ? Text("除外") : Text("採用"))
    }

    #if os(macOS)
    static func nextFrameIndex(from index: Int, direction: MoveCommandDirection, count: Int) -> Int? {
        guard (0..<count).contains(index) else { return nil }
        let next: Int
        switch direction {
        case .left:
            guard index % frameGridColumnCount > 0 else { return nil }
            next = index - 1
        case .right:
            guard index % frameGridColumnCount < frameGridColumnCount - 1 else { return nil }
            next = index + 1
        case .up:
            next = index - frameGridColumnCount
        case .down:
            next = index + frameGridColumnCount
        @unknown default:
            return nil
        }
        return (0..<count).contains(next) ? next : nil
    }
    #endif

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
