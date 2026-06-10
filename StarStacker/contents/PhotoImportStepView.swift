import SwiftUI
import PhotosUI

struct PhotoImportStepView: View {
    @Binding var selectedItems: [PhotosPickerItem]
    let sourceImageCount: Int

    var body: some View {
        PhotosPicker(
            selection: $selectedItems,
            maxSelectionCount: 100,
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
    }
}
