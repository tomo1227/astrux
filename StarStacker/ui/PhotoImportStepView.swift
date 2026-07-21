import SwiftUI
import PhotosUI

struct PhotoImportStepView: View {
    @Binding var selectedItems: [PhotosPickerItem]
    let maxSelectionCount: Int
    let showAdvancedMetrics: Bool
    let sourceImageCount: Int
    let baseImageName: String?
    let baseExifSummary: String?
    let currentSnrText: String
    let idealSnrText: String
    let remainingCountForIdeal: Int

    var body: some View {
        PhotosPicker(
            selection: $selectedItems,
            maxSelectionCount: maxSelectionCount,
            matching: .images,
            preferredItemEncoding: .automatic
        ) {
            Label("写真を選択", systemImage: "photo.on.rectangle.angled")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)

        if sourceImageCount < 2 {
            Text("画像を2枚以上選択してください")
                .font(.footnote)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        if let baseImageName {
            VStack(alignment: .leading, spacing: 6) {
                Text("ベース写真: \(baseImageName)")
                    .font(.footnote.weight(.semibold))

                if let baseExifSummary {
                    Text("EXIF: \(baseExifSummary)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("現在の選択枚数: \(sourceImageCount)枚")

            if showAdvancedMetrics {
                Text("現在の推定S/N比: \(currentSnrText)")
                Text("理想のS/N比: \(idealSnrText)")
                Text("理想までに必要な枚数: \(remainingCountForIdeal)枚")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
