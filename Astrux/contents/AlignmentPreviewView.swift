import SwiftUI

struct AlignmentPreviewView: View {
    let images: [StackImage]
    let frameNumbers: [Int]
    let groundBrushMask: [UInt8]
    let brushMaskResolution: Int
    var alignmentSolver: AlignmentLeastSquaresSolver = .qr

    @Environment(\.dismiss) private var dismiss
    @State private var preview: AlignmentPreview?
    @State private var errorMessage: String?
    @State private var selectedFrame = 0
    @State private var showsAligned = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let preview {
                        results(preview)
                    } else if let errorMessage {
                        ContentUnavailableView {
                            Label("位置合わせを確認できません", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        }
                    } else {
                        ProgressView("星の位置を照合中…")
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: 900)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("星の位置合わせ")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
            .task { await loadPreview() }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    private func results(_ preview: AlignmentPreview) -> some View {
        let included = preview.estimates.compactMap { $0 }.count
        return VStack(alignment: .leading, spacing: 12) {
            Text("基準: \(frameNumbers[0])枚目 · 位置合わせ成功: \(included)/\(preview.estimates.count)枚（基準を除く）")
                .font(.subheadline.weight(.medium))

            Picker("比較する写真", selection: $selectedFrame) {
                ForEach(preview.estimates.indices, id: \.self) { index in
                    let number = frameNumbers[index + 1]
                    if preview.estimates[index] != nil {
                        Text("\(number)枚目（位置合わせ済み）").tag(index)
                    } else {
                        Text("\(number)枚目（位置合わせなし）").tag(index)
                    }
                }
            }
            .pickerStyle(.menu)

            if let estimate = preview.estimates[selectedFrame] {
                VStack(alignment: .leading, spacing: 4) {
                    Text("一致した星: \(estimate.matches.count)個")
                    let rms = estimate.rmsError.formatted(.number.precision(.fractionLength(2)))
                    Text("補正後のズレ (RMS): \(rms) px")
                    let p90 = estimate.validationP90.formatted(.number.precision(.fractionLength(2)))
                    Text("対応星の交差検証 (P90): \(p90) px")
                }
                .font(.subheadline)
                .monospacedDigit()

                Picker("位置合わせの表示", selection: $showsAligned) {
                    Text("補正前").tag(false)
                    Text("補正後").tag(true)
                }
                .pickerStyle(.segmented)
                .tint(.blue)

                Text("○ 基準写真の星　＋ 比較する写真の星")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("丸は基準写真の星、十字は比較する写真の星")

                AlignmentZoomPreview(image: preview.referenceImage) {
                    starOverlay(estimate, extent: preview.extent)
                }
            } else {
                ContentUnavailableView {
                    Label("位置合わせなし", systemImage: "exclamationmark.triangle")
                } description: {
                    if preview.referenceStarCount < 6 {
                        Text("基準写真で星を十分に検出できませんでした。基準写真や地上マスクを見直してください。")
                    } else {
                        Text("基準写真と星を揃えられなかった写真は、スタック対象から除外されます。")
                    }
                }
            }
        }
    }

    private func starOverlay(_ estimate: StarAlignment, extent: CGRect) -> some View {
        let showsAligned = showsAligned
        return Canvas { context, size in
            func position(_ point: CGPoint) -> CGPoint {
                CGPoint(
                    x: (point.x - extent.minX) / extent.width * size.width,
                    y: (extent.maxY - point.y) / extent.height * size.height
                )
            }

            var lines = Path()
            var rings = Path()
            var crosses = Path()
            let ringRadius: CGFloat = 2.5
            let crossRadius: CGFloat = 1.5
            for match in estimate.matches {
                let reference = position(match.reference)
                let moving = position(showsAligned ? estimate.project(match.moving) : match.moving)
                lines.move(to: reference)
                lines.addLine(to: moving)
                rings.addEllipse(
                    in: CGRect(
                        x: reference.x - ringRadius, y: reference.y - ringRadius,
                        width: 2 * ringRadius, height: 2 * ringRadius
                    ))
                crosses.move(to: CGPoint(x: moving.x - crossRadius, y: moving.y))
                crosses.addLine(to: CGPoint(x: moving.x + crossRadius, y: moving.y))
                crosses.move(to: CGPoint(x: moving.x, y: moving.y - crossRadius))
                crosses.addLine(to: CGPoint(x: moving.x, y: moving.y + crossRadius))
            }
            context.stroke(lines, with: .color(.white.opacity(0.65)), lineWidth: 1)
            context.stroke(rings, with: .color(.black), lineWidth: 1.5)
            context.stroke(crosses, with: .color(.black), lineWidth: 1.5)
            context.stroke(rings, with: .color(.cyan), lineWidth: 0.75)
            context.stroke(crosses, with: .color(.orange), lineWidth: 0.75)
        }
    }

    private func loadPreview() async {
        do {
            let result = try await ImageStackProcessor.makeAlignmentPreview(
                from: images, groundBrushMask: groundBrushMask, brushMaskResolution: brushMaskResolution,
                alignmentSolver: alignmentSolver
            )
            try Task.checkCancellation()
            preview = result
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
