import Charts
import SwiftUI

struct LuminanceHistogramView: View {
    let before: StackImage
    let after: StackImage
    let cache: ImageComparisonCache<LuminanceHistogram.Distribution>

    @Environment(\.dismiss) private var dismiss
    @State private var distribution: LuminanceHistogram.Distribution?
    @State private var calculationFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let distribution {
                        chart(before: distribution.before, after: distribution.after)
                        Text("左が暗部、右が明部です。縦軸は各画像に占める画素の割合です。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if calculationFailed {
                        ContentUnavailableView("ヒストグラムを表示できません", systemImage: "exclamationmark.triangle")
                    } else {
                        ProgressView("ヒストグラムを計算中")
                    }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding()
            }
            .navigationTitle("輝度ヒストグラム")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 340)
        #endif
        .task {
            let key = ImageComparisonKey(before: before, after: after)
            let result = await cache.value(for: key) {
                await LuminanceHistogram.compare(before: before, after: after)
            }
            guard !Task.isCancelled else { return }
            distribution = result
            calculationFailed = result == nil
        }
    }

    private func chart(before: [Double], after: [Double]) -> some View {
        Chart {
            ForEach(before.indices, id: \.self) { bin in
                LineMark(
                    x: .value("輝度", bin), y: .value("画素の割合", before[bin]),
                    series: .value("画像", "Before")
                )
                .foregroundStyle(by: .value("画像", "Before"))
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
            }
            ForEach(after.indices, id: \.self) { bin in
                LineMark(
                    x: .value("輝度", bin), y: .value("画素の割合", after[bin]),
                    series: .value("画像", "After")
                )
                .foregroundStyle(by: .value("画像", "After"))
                .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .chartForegroundStyleScale(["Before": Color.orange, "After": Color.blue])
        .chartXScale(domain: 0...255)
        .chartXAxis {
            AxisMarks(values: [0, 64, 128, 192, 255])
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let fraction = value.as(Double.self) {
                        Text(fraction, format: .percent)
                    }
                }
            }
        }
        .frame(height: 210)
    }
}
