import SwiftUI

struct ExportStepView: View {
    let isProcessing: Bool
    let hasStackedImage: Bool
    let preferredExportFormat: ExportFormat
    let onSaveToCameraRoll: (() -> Void)?
    let onExportPreferred: () -> Void
    let onExport: (ExportFormat) -> Void

    var body: some View {
        if let onSaveToCameraRoll {
            Button(action: onSaveToCameraRoll) {
                Label("カメラロールへ保存", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || !hasStackedImage)
        }

        Button(action: onExportPreferred) {
            Label("既定形式(\(preferredExportFormat.displayName))で書き出し", systemImage: "paperplane")
                .prominentButtonForeground()
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isProcessing || !hasStackedImage)

        HStack(spacing: 10) {
            Button {
                onExport(.jpeg)
            } label: {
                Label("JPEGを書き出し", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || !hasStackedImage)

            Button {
                onExport(.heif)
            } label: {
                Label("HEIFを書き出し", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || !hasStackedImage)
        }

        HStack(spacing: 10) {
            Button {
                onExport(.tiff)
            } label: {
                Label("TIFFを書き出し", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || !hasStackedImage)

            Button {
                onExport(.psd)
            } label: {
                Label("PSDを書き出し", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || !hasStackedImage)
        }

        Text("JPEG / HEIF / TIFF / PSD を書き出せます。PSDはフラット画像です。")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
