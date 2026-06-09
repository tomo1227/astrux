//
//  ContentView.swift
//  StarStacker
//
//  Created by Tomoki Ota on 2026/06/06.
//

import SwiftUI
import PhotosUI
import Photos

struct ContentView: View {
    nonisolated private static let groundPointCount = 9
    nonisolated private static let brushMaskResolution = 192

    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var sourceImages: [UIImage] = []
    @State private var sourceImageNames: [String] = []
    @State private var stackedImage: UIImage?

    @State private var isProcessing = false
    @State private var isEstimatingGround = false
    @State private var statusMessage = "夜空写真を2枚以上選んでください"

    @State private var stackMode: StackMode = .maximum
    @State private var baseImageIndex = 0

    @State private var protectForeground = true
    @State private var useAutoGroundDetection = true
    @State private var showOverview = false
    @State private var currentStep = 0
    @State private var brushMode: GroundBrushMode = .paintGround
    @State private var brushSize = 0.06
    @State private var brushStrength = 0.9
    @State private var groundBrushMask = Array(repeating: UInt8(0), count: Self.brushMaskResolution * Self.brushMaskResolution)
    @State private var groundBrushOverlayImage: UIImage?

    @State private var manualGroundPoints = Array(repeating: 0.62, count: groundPointCount)
    @State private var autoGroundPoints: [Double]?

    @State private var manualFeather = 0.10
    @State private var autoFeather: Double?

    @State private var verticalAdjustment = 0.00
    @State private var featherAdjustment = 0.00

    @State private var showBeforeAfter = true
    @State private var beforeAfterSplit = 0.5

    @State private var shareItem: ExportShareItem?
    @State private var redetectCount = 0
    @State private var lastBrushOverlayRefresh = Date.distantPast

    private var baseImage: UIImage? {
        guard sourceImages.indices.contains(baseImageIndex) else { return sourceImages.first }
        return sourceImages[baseImageIndex]
    }

    private var baseImageName: String {
        guard sourceImageNames.indices.contains(baseImageIndex) else { return "未選択" }
        return sourceImageNames[baseImageIndex]
    }

    private var effectiveFeather: Double {
        let source = useAutoGroundDetection ? (autoFeather ?? manualFeather) : manualFeather
        return min(max(source + featherAdjustment, 0.01), 0.35)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    previewArea

                    if baseImage != nil {
                        Text("ベース写真: \(baseImageName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if stackedImage != nil, baseImage != nil {
                        Toggle("Before / After プレビュー", isOn: $showBeforeAfter)

                        if showBeforeAfter {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("比較位置: \(Int(beforeAfterSplit * 100))%")
                                Slider(value: $beforeAfterSplit, in: 0...1)
                            }
                        }
                    }

                    Text("Step \(currentStep + 1) / 4")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    stepPager

                    HStack {
                        Button("戻る") {
                            withAnimation {
                                currentStep = max(0, currentStep - 1)
                            }
                        }
                        .disabled(currentStep == 0)

                        Spacer()

                        Button("次へ") {
                            withAnimation {
                                currentStep = min(3, currentStep + 1)
                            }
                        }
                        .disabled(currentStep == 3)
                    }

                    if isProcessing {
                        ProgressView("処理中...")
                    }

                    if isEstimatingGround {
                        ProgressView("地上境界を解析中...")
                    }

                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle("Star Stacker")
            .onChange(of: selectedItems) { _, _ in
                Task { await loadSelectedImages() }
            }
            .onChange(of: baseImageIndex) { _, _ in
                Task { await updateGroundEstimateIfNeeded(force: true) }
            }
            .onChange(of: useAutoGroundDetection) { _, enabled in
                if enabled {
                    Task { await updateGroundEstimateIfNeeded(force: true) }
                }
            }
            .onChange(of: protectForeground) { _, enabled in
                if enabled, useAutoGroundDetection {
                    Task { await updateGroundEstimateIfNeeded(force: true) }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityView(activityItems: [item.url])
            }
        }
    }

    @ViewBuilder
    private var previewArea: some View {
        if let stacked = stackedImage,
           let original = baseImage,
           showBeforeAfter {
            BeforeAfterSplitView(
                beforeImage: original,
                afterImage: stacked,
                split: $beforeAfterSplit
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                previewOverlayContent
            }
            .simultaneousGesture(previewSwipeGesture)
        } else if let stackedImage {
            Image(uiImage: stackedImage)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    previewOverlayContent
                }
                .simultaneousGesture(previewSwipeGesture)
        } else if let first = baseImage {
            Image(uiImage: first)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    previewOverlayContent
                }
                .simultaneousGesture(previewSwipeGesture)
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(.gray.opacity(0.15))
                .frame(height: 220)
                .overlay {
                    Label("プレビュー", systemImage: "camera.metering.matrix")
                        .foregroundStyle(.secondary)
                }
        }
    }

    @ViewBuilder
    private var previewOverlayContent: some View {
        ZStack {
            if protectForeground {
                groundOverlay
            }

            if protectForeground {
                BrushPaintOverlay(onPaint: { location, size in
                    applyBrush(at: location, in: size)
                }, onPaintEnd: {
                    refreshBrushOverlayImage()
                })
            }
        }
    }

    private var previewSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy), abs(dx) > 32 else { return }
                moveBaseIndex(by: dx < 0 ? 1 : -1)
            }
    }

    private func moveBaseIndex(by delta: Int) {
        guard !sourceImages.isEmpty else { return }
        baseImageIndex = min(max(baseImageIndex + delta, 0), sourceImages.count - 1)
    }

    private func applyBrush(at location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }

        let resolution = Self.brushMaskResolution
        let px = min(max(location.x / size.width, 0), 1) * CGFloat(resolution - 1)
        let py = min(max(location.y / size.height, 0), 1) * CGFloat(resolution - 1)

        let radius = max(1.0, CGFloat(resolution) * CGFloat(brushSize))
        let radius2 = radius * radius
        let minX = max(0, Int(floor(px - radius)))
        let maxX = min(resolution - 1, Int(ceil(px + radius)))
        let minY = max(0, Int(floor(py - radius)))
        let maxY = min(resolution - 1, Int(ceil(py + radius)))

        for y in minY...maxY {
            for x in minX...maxX {
                let dx = CGFloat(x) - px
                let dy = CGFloat(y) - py
                let distance2 = dx * dx + dy * dy
                if distance2 > radius2 { continue }

                let normalized = max(0, 1 - (distance2 / radius2))
                let intensity = pow(normalized, 1.1) * brushStrength
                let index = y * resolution + x
                let current = Double(groundBrushMask[index]) / 255.0

                switch brushMode {
                case .paintGround:
                    let updated = min(1.0, current + intensity)
                    groundBrushMask[index] = UInt8(updated * 255)
                case .erase:
                    let updated = max(0.0, current - intensity)
                    groundBrushMask[index] = UInt8(updated * 255)
                }
            }
        }

        let now = Date()
        if now.timeIntervalSince(lastBrushOverlayRefresh) > 0.06 {
            refreshBrushOverlayImage()
            lastBrushOverlayRefresh = now
        }
    }

    private func refreshBrushOverlayImage() {
        groundBrushOverlayImage = ImageStackProcessor.makeBrushOverlayImage(
            from: groundBrushMask,
            resolution: Self.brushMaskResolution
        )
    }

    private var groundOverlay: some View {
        ZStack {
            if showOverview, let brushOverlay = groundBrushOverlayImage {
                Image(uiImage: brushOverlay)
                    .resizable()
                    .scaledToFill()
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var stepPager: some View {
        TabView(selection: $currentStep) {
            stepPage("step1: 画像を選択") {
                PhotosPicker(
                    selection: $selectedItems,
                    maxSelectionCount: 20,
                    matching: .images,
                    preferredItemEncoding: .automatic
                ) {
                    Label("写真を選択", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .tag(0)

            stepPage("step2: 地上を保護する") {
                foregroundProtectionSection
            }
            .tag(1)

            stepPage("step3: stackアルゴリズムの選択") {
                stackAlgorithmSection
                Button {
                    Task { await stackSelectedImages() }
                } label: {
                    Label("スタック開始", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isProcessing || sourceImages.count < 2)
            }
            .tag(2)

            stepPage("step4: 画像の保存") {
                exportSection
            }
            .tag(3)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: stepContainerHeight)
    }

    private func stepPage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var stepContainerHeight: CGFloat {
        switch currentStep {
        case 1: return 430
        case 3: return 220
        default: return 260
        }
    }

    private var stackAlgorithmSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("合成方式", selection: $stackMode) {
                ForEach(StackMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var foregroundProtectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("地上を保護する", isOn: $protectForeground)

            if protectForeground {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("境界ぼかし")
                            .font(.subheadline)
                        Text("ぼかし微調整: \(featherAdjustment.formatted(.number.precision(.fractionLength(2))))")
                        Stepper("", value: $featherAdjustment, in: -0.15...0.20, step: 0.01)
                        Text("現在のぼかし: \(Int(effectiveFeather * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("overview表示", isOn: $showOverview)

                    Text("ブラシ設定")
                        .font(.subheadline)

                    Picker("ブラシモード", selection: $brushMode) {
                        ForEach(GroundBrushMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("ブラシサイズ: \(Int(brushSize * 100))%")
                    Slider(value: $brushSize, in: 0.01...0.20)

                    Text("ブラシ強さ: \(Int(brushStrength * 100))%")
                    Slider(value: $brushStrength, in: 0.1...1.0)

                    Button("ブラシ選択をリセット") {
                        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
                        refreshBrushOverlayImage()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var exportSection: some View {
        VStack(spacing: 10) {
            Button {
                Task { await saveToCameraRoll() }
            } label: {
                Label("カメラロールへ保存", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing || stackedImage == nil)

            HStack(spacing: 10) {
                Button {
                    exportCurrentImage(as: .jpg)
                } label: {
                    Label("JPGを書き出し", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isProcessing || stackedImage == nil)

                Button {
                    exportCurrentImage(as: .psd)
                } label: {
                    Label("PSDを書き出し", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isProcessing || stackedImage == nil)
            }

            Text("PSDはフラット画像として保存されます (Lightroom取り込み用)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @MainActor
    private func loadSelectedImages() async {
        isProcessing = true
        stackedImage = nil

        var loaded: [UIImage] = []
        var loadedNames: [String] = []

        for (index, item) in selectedItems.enumerated() {
            if let pickedFile = try? await item.loadTransferable(type: PickedImageFile.self),
               let data = try? Data(contentsOf: pickedFile.url),
               let image = UIImage(data: data) {
                loaded.append(image)
                loadedNames.append(pickedFile.url.lastPathComponent)
            } else if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                loaded.append(image)
                loadedNames.append(resolveDisplayName(for: item, fallbackIndex: index))
            }
        }

        sourceImages = loaded
        sourceImageNames = loadedNames
        baseImageIndex = 0
        verticalAdjustment = 0
        featherAdjustment = 0
        manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
        autoGroundPoints = nil
        autoFeather = nil
        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
        refreshBrushOverlayImage()

        isProcessing = false

        if loaded.count >= 2 {
            statusMessage = "\(loaded.count)枚を読み込みました。スタックできます。"
            await updateGroundEstimateIfNeeded(force: true)
        } else {
            statusMessage = "2枚以上読み込むとスタックできます。"
        }
    }

    private func resolveDisplayName(for item: PhotosPickerItem, fallbackIndex: Int) -> String {
        if let identifier = item.itemIdentifier {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
            if let asset = assets.firstObject {
                let resources = PHAssetResource.assetResources(for: asset)
                if let original = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })?.originalFilename,
                   !original.isEmpty {
                    return original
                }

                if let anyName = resources.first?.originalFilename,
                   !anyName.isEmpty {
                    return anyName
                }

                if let filename = asset.value(forKey: "filename") as? String,
                   !filename.isEmpty {
                    return filename
                }
            }
        }

        return "元ファイル名不明_\(fallbackIndex + 1)"
    }

    @MainActor
    private func updateGroundEstimateIfNeeded(force: Bool = false) async {
        guard protectForeground, useAutoGroundDetection else { return }
        guard let image = baseImage else { return }

        if !force, autoGroundPoints != nil, autoFeather != nil { return }

        isEstimatingGround = true
        let variant = redetectCount
        let estimate = await Task.detached(priority: .userInitiated) {
            GroundEstimator.estimateGroundBoundary(
                from: image,
                pointCount: Self.groundPointCount,
                variant: variant
            )
        }.value
        isEstimatingGround = false

        if let estimate {
            autoGroundPoints = estimate.points
            autoFeather = estimate.feather
            let profileName: String
            switch redetectCount % 3 {
            case 1: profileName = "空優先"
            case 2: profileName = "地上優先"
            default: profileName = "標準"
            }
            statusMessage = "AI推定を更新しました（\(profileName)）。必要なら手動でライン編集できます。"
        } else {
            autoGroundPoints = manualGroundPoints
            autoFeather = manualFeather
            statusMessage = "AI推定が弱かったため、現在の手動ラインを代用しています。"
        }
    }

    @MainActor
    private func stackSelectedImages() async {
        guard sourceImages.count >= 2 else {
            statusMessage = "2枚以上の写真を選んでください"
            return
        }

        if useAutoGroundDetection {
            await updateGroundEstimateIfNeeded()
        }

        isProcessing = true
        statusMessage = "スタック中..."

        var images = sourceImages
        if images.indices.contains(baseImageIndex) {
            images.swapAt(0, baseImageIndex)
        }

        let mode = stackMode
        let preserveForeground = protectForeground
        let feather = effectiveFeather
        let brushMask = groundBrushMask

        let result = await Task.detached(priority: .userInitiated) {
            ImageStackProcessor.buildStackedImage(
                from: images,
                mode: mode,
                preserveForeground: preserveForeground,
                feather: feather,
                groundBrushMask: brushMask,
                brushMaskResolution: Self.brushMaskResolution
            )
        }.value

        isProcessing = false
        if let result {
            stackedImage = result
            statusMessage = "スタック完了: \(images.count)枚 (ベース: \(baseImageIndex + 1)枚目)"
        } else {
            statusMessage = "合成に失敗しました。別の写真セットで試してください。"
        }
    }

    @MainActor
    private func saveToCameraRoll() async {
        guard let image = stackedImage else {
            statusMessage = "保存する画像がありません"
            return
        }

        isProcessing = true
        defer { isProcessing = false }

        let permission = await requestAddOnlyPhotoPermission()
        guard permission == .authorized || permission == .limited else {
            statusMessage = "写真保存の権限がありません。設定アプリで許可してください。"
            return
        }

        let success = await saveImageToPhotoLibrary(image)
        statusMessage = success
            ? "カメラロールに保存しました"
            : "保存に失敗しました"
    }

    private func exportCurrentImage(as format: ExportFormat) {
        guard let image = stackedImage else {
            statusMessage = "書き出す画像がありません"
            return
        }

        let fileData: Data?
        switch format {
        case .jpg:
            fileData = image.jpegData(compressionQuality: 0.95)
        case .psd:
            fileData = PSDExporter.makeFlattenedPSDData(from: image)
        }

        guard let fileData else {
            statusMessage = "\(format.displayName)書き出しに失敗しました"
            return
        }

        let fileName = "StarStacker_\(Self.timestampString()).\(format.fileExtension)"
        let exportURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        do {
            try fileData.write(to: exportURL, options: .atomic)
            shareItem = ExportShareItem(url: exportURL)
            statusMessage = "\(format.displayName)を書き出しました。共有先を選んでください。"
        } catch {
            statusMessage = "ファイル書き込みに失敗しました"
        }
    }

    private func requestAddOnlyPhotoPermission() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current != .notDetermined {
            return current
        }

        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func saveImageToPhotoLibrary(_ image: UIImage) async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    private static func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }
}

#Preview {
    ContentView()
}
