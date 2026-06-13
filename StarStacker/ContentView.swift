//
//  ContentView.swift
//  StarStacker
//
//  Created by Tomoki Ota on 2026/06/06.
//

import SwiftUI
import PhotosUI
import Photos
import ImageIO
import UniformTypeIdentifiers

struct ContentView: View {
    private struct StepBannerItem {
        let index: Int
        let title: String
        let subtitle: String
        let systemImage: String
    }

    private struct PhotoExifSummary {
        let iso: Double?
        let exposureSeconds: Double?
        let aperture: Double?
        let focalLength: Double?

        var summaryText: String? {
            var items: [String] = []

            if let iso {
                items.append("ISO\(Int(iso.rounded()))")
            }

            if let exposureSeconds {
                items.append("SS \(ContentView.shutterSpeedString(seconds: exposureSeconds))")
            }

            if let aperture {
                items.append(String(format: "F%.1f", aperture))
            }

            if let focalLength {
                items.append("\(Int(focalLength.rounded()))mm")
            }

            return items.isEmpty ? nil : items.joined(separator: " / ")
        }
    }

    nonisolated private static let groundPointCount = 9
    // Internal mask resolution only. Preview size is determined by the image view layout.
    nonisolated private static let brushMaskResolution = 128
    nonisolated private static let brushOverlayRefreshInterval: TimeInterval = 0.16
    nonisolated private static let stepBlockMaxHeight: CGFloat = 420
    nonisolated private static let idealStackFrameCount = 64

    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var sourceImages: [UIImage] = []
    @State private var sourceImageNames: [String] = []
    @State private var sourceExifSummaries: [PhotoExifSummary] = []
    @State private var stackedImage: UIImage?

    @State private var isProcessing = false
    @State private var isEstimatingGround = false
    @State private var statusMessage = ""

    @State private var stackMode: StackMode = .mean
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
    @State private var isStepPanelCollapsed = false
    @State private var isBannerHidden = false

    private var baseImage: UIImage? {
        guard sourceImages.indices.contains(baseImageIndex) else { return sourceImages.first }
        return sourceImages[baseImageIndex]
    }

    private var baseImageName: String {
        guard sourceImageNames.indices.contains(baseImageIndex) else { return "未選択" }
        return sourceImageNames[baseImageIndex]
    }

    private var baseExifSummaryText: String? {
        guard sourceExifSummaries.indices.contains(baseImageIndex) else { return nil }
        return sourceExifSummaries[baseImageIndex].summaryText
    }

    private var previewImageForDisplay: UIImage? {
        stackedImage ?? baseImage
    }

    private var isPortraitPreview: Bool {
        guard let image = previewImageForDisplay else { return false }
        return image.size.height > image.size.width
    }

    private func collapsedPreviewHeight(for availableHeight: CGFloat) -> CGFloat {
        if isPortraitPreview {
            return min(availableHeight * 0.62, 620)
        }
        return 260
    }

    private func currentPreviewHeight(for availableHeight: CGFloat) -> CGFloat {
        collapsedPreviewHeight(for: availableHeight)
    }

    private var nonPreviewOpacity: CGFloat {
        1
    }

    private var hideNonPreviewContent: Bool {
        false
    }

    private var maxAllowedStep: Int {
        sourceImages.count >= 2 ? 3 : 0
    }

    private var canOpenStep2OrLater: Bool {
        sourceImages.count >= 2
    }

    private var stepPanelHiddenOffset: CGFloat {
        Self.stepBlockMaxHeight + 56
    }

    private var effectiveFeather: Double {
        let source = useAutoGroundDetection ? (autoFeather ?? manualFeather) : manualFeather
        return min(max(source + featherAdjustment, 0.01), 0.35)
    }

    private var estimatedNoisePercent: Int {
        guard sourceImages.count >= 1 else { return 100 }
        let ratio = 1.0 / sqrt(Double(sourceImages.count))
        return Int((ratio * 100).rounded())
    }

    private var currentSnrText: String {
        guard sourceImages.count > 0 else { return "-" }
        let snrGain = sqrt(Double(sourceImages.count))
        return String(format: "x%.2f", snrGain)
    }

    private var idealSnrText: String {
        let idealSnrGain = sqrt(Double(Self.idealStackFrameCount))
        return String(format: "x%.2f (%d枚想定)", idealSnrGain, Self.idealStackFrameCount)
    }

    private var remainingCountForIdeal: Int {
        max(0, Self.idealStackFrameCount - sourceImages.count)
    }

    private var currentStepTitle: String {
        switch currentStep {
        case 0: return "画像を選択"
        case 1: return "地上を保護する"
        case 2: return "stackアルゴリズムの選択"
        case 3: return "画像の保存"
        default: return ""
        }
    }

    private var stepBannerItems: [StepBannerItem] {
        [
            StepBannerItem(index: 0, title: "素材", subtitle: "読み込み", systemImage: "photo.stack"),
            StepBannerItem(index: 1, title: "マスク", subtitle: "地上保護", systemImage: "paintbrush.pointed"),
            StepBannerItem(index: 2, title: "スタック", subtitle: "合成設定", systemImage: "sparkles.rectangle.stack"),
            StepBannerItem(index: 3, title: "書き出し", subtitle: "保存/共有", systemImage: "square.and.arrow.up")
        ]
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 16) {
                        previewArea
                            .frame(height: currentPreviewHeight(for: proxy.size.height))
                            .frame(maxWidth: .infinity, alignment: .center)

                        if !hideNonPreviewContent {
                            VStack(alignment: .leading, spacing: 16) {
                                if stackedImage != nil, baseImage != nil {
                                    Toggle("Before / After プレビュー", isOn: $showBeforeAfter)

                                    if showBeforeAfter {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text("比較位置: \(Int(beforeAfterSplit * 100))%")
                                            Slider(value: $beforeAfterSplit, in: 0...1)
                                        }
                                    }
                                }

                                if isProcessing {
                                    ProgressView("処理中...")
                                }

                                if isEstimatingGround {
                                    ProgressView("地上境界を解析中...")
                                }

                                if !statusMessage.isEmpty {
                                    Text(statusMessage)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .opacity(nonPreviewOpacity)
                        }

                        Spacer(minLength: 0)
                    }
                    // .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // .padding()
                    // .padding(.top, 12)
                    // .padding(.bottom, hideNonPreviewContent ? 0 : 94)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding()
                    
                    if !hideNonPreviewContent {
                        stepFloatingLayer
                            .padding(.horizontal)
                            .padding(.bottom, 30)
                            // .zIndex(1)

                        stepBottomBanner
                            .padding(.horizontal)
                            .padding(.bottom, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            // .zIndex(2)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: selectedItems) { _, _ in
                Task { await loadSelectedImages() }
            }
            .onChange(of: currentStep) { _, newStep in
                let clampedStep = min(newStep, maxAllowedStep)
                guard clampedStep != newStep else { return }

                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    currentStep = clampedStep
                }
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
            .onChange(of: showOverview) { _, enabled in
                if enabled {
                    refreshBrushOverlayImage()
                    lastBrushOverlayRefresh = Date()
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityView(activityItems: [item.url])
            }
        }
    }

    private var stepFloatingLayer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Step \(currentStep + 1) / 4")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text(currentStepTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer()
            }

            stepPager
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .offset(y: isStepPanelCollapsed ? stepPanelHiddenOffset : 0)
        .opacity(isStepPanelCollapsed ? 0.02 : 1)
        .allowsHitTesting(!isStepPanelCollapsed)
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: isStepPanelCollapsed)
    }

    private var stepBottomBanner: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(stepBannerItems, id: \.index) { item in
                    let isSelected = currentStep == item.index
                    let iconBackgroundColor: Color = isSelected ? Color.white.opacity(0.28) : Color.primary.opacity(0.08)
                    let subtitleColor: Color = isSelected ? Color.primary.opacity(0.92) : .secondary
                    let isLockedStep = item.index >= 1 && !canOpenStep2OrLater

                    Button {
                        if isLockedStep {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                currentStep = 0
                                isStepPanelCollapsed = false
                                isBannerHidden = false
                            }
                            return
                        }

                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            if item.index == currentStep {
                                isStepPanelCollapsed.toggle()
                                isBannerHidden = false
                            } else {
                                currentStep = min(item.index, maxAllowedStep)
                                isStepPanelCollapsed = false
                                isBannerHidden = false
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 26, height: 26)
                                .background(
                                    Circle()
                                        .fill(iconBackgroundColor)
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(subtitleColor)
                            }
                            .frame(alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(
                                colors: isSelected
                                    ? [Color.accentColor.opacity(0.62), Color.accentColor.opacity(0.36)]
                                    : [Color(.secondarySystemBackground).opacity(0.98), Color(.tertiarySystemBackground).opacity(0.98)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isLockedStep)
                    .opacity(isLockedStep ? 0.5 : 1)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.10), radius: 16, x: 0, y: 6)
        .offset(y: isBannerHidden ? 90 : 0)
        .opacity(isBannerHidden ? 0 : 1)
        .allowsHitTesting(!isBannerHidden)
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: isBannerHidden)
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
            .simultaneousGesture(previewStepPanelGesture)
        } else if let stackedImage {
            Image(uiImage: stackedImage)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    previewOverlayContent
                }
                .simultaneousGesture(previewSwipeGesture)
                .simultaneousGesture(previewStepPanelGesture)
        } else if let first = baseImage {
            Image(uiImage: first)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    previewOverlayContent
                }
                .simultaneousGesture(previewSwipeGesture)
                .simultaneousGesture(previewStepPanelGesture)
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

    private var previewStepPanelGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dy) > abs(dx), previewImageForDisplay != nil else { return }

                withAnimation(.spring(response: 0.26, dampingFraction: 0.9)) {
                    if dy > 70 {
                        isStepPanelCollapsed = true
                        isBannerHidden = true
                    } else if dy < -70 {
                        isStepPanelCollapsed = false
                        isBannerHidden = false
                    }
                }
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

        // Avoid expensive preview image regeneration while painting unless overview is visible.
        guard showOverview else { return }

        let now = Date()
        if now.timeIntervalSince(lastBrushOverlayRefresh) > Self.brushOverlayRefreshInterval {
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
                    .interpolation(.none)
                    .antialiased(false)
                    .scaledToFill()
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var stepPager: some View {
        TabView(selection: $currentStep) {
            stepPage(height: stepHeight(for: 0)) {
                PhotoImportStepView(
                    selectedItems: $selectedItems,
                    sourceImageCount: sourceImages.count,
                    baseImageName: sourceImages.isEmpty ? nil : baseImageName,
                    baseExifSummary: baseExifSummaryText,
                    currentSnrText: currentSnrText,
                    idealSnrText: idealSnrText,
                    remainingCountForIdeal: remainingCountForIdeal
                )
            }
            .tag(0)

            stepPage(height: stepHeight(for: 1)) {
                ForegroundProtectionStepView(
                    protectForeground: $protectForeground,
                    featherAdjustment: $featherAdjustment,
                    effectiveFeather: effectiveFeather,
                    showOverview: $showOverview,
                    brushMode: $brushMode,
                    brushSize: $brushSize,
                    brushStrength: $brushStrength,
                    onResetBrush: {
                        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
                        refreshBrushOverlayImage()
                    }
                )
                .padding(.trailing, 8)
            }
            .tag(1)

            stepPage(height: stepHeight(for: 2)) {
                StackSettingsStepView(
                    stackMode: $stackMode,
                    sourceImageCount: sourceImages.count,
                    estimatedNoisePercent: estimatedNoisePercent,
                    isProcessing: isProcessing,
                    onStartStack: {
                        Task { await stackSelectedImages() }
                    }
                )
            }
            .tag(2)

            stepPage(height: stepHeight(for: 3)) {
                ExportStepView(
                    isProcessing: isProcessing,
                    hasStackedImage: stackedImage != nil,
                    onSaveToCameraRoll: {
                        Task { await saveToCameraRoll() }
                    },
                    onExport: { format in
                        exportCurrentImage(as: format)
                    }
                )
            }
            .tag(3)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: Self.stepBlockMaxHeight, alignment: .top)
    }

    private func stepHeight(for step: Int) -> CGFloat {
        switch step {
        case 1: return 390
        case 2: return 260
        case 3: return 220
        default: return 260
        }
    }

    private func stepPage<Content: View>(height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollIndicators(.visible)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @MainActor
    private func loadSelectedImages() async {
        isProcessing = true
        stackedImage = nil

        var loaded: [UIImage] = []
        var loadedNames: [String] = []
        var loadedExifSummaries: [PhotoExifSummary] = []

        for (index, item) in selectedItems.enumerated() {
            if let pickedFile = try? await item.loadTransferable(type: PickedImageFile.self),
               let data = try? Data(contentsOf: pickedFile.url),
               let image = UIImage(data: data) {
                loaded.append(image)
                loadedNames.append(pickedFile.url.lastPathComponent)
                loadedExifSummaries.append(exifSummary(from: pickedFile.url) ?? exifSummary(from: data) ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil))
            } else if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                loaded.append(image)
                loadedNames.append(resolveDisplayName(for: item, fallbackIndex: index))
                loadedExifSummaries.append(exifSummary(from: data) ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil))
            }
        }

        sourceImages = loaded
        sourceImageNames = loadedNames
        sourceExifSummaries = loadedExifSummaries
        baseImageIndex = 0
        verticalAdjustment = 0
        featherAdjustment = 0
        manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
        autoGroundPoints = nil
        autoFeather = nil
        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
        refreshBrushOverlayImage()

        isProcessing = false

        statusMessage = "\(loaded.count)枚を読み込みました。スタックできます。"
        await updateGroundEstimateIfNeeded(force: true)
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

    private func exifSummary(from url: URL) -> PhotoExifSummary? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return exifSummary(from: properties)
    }

    private func exifSummary(from data: Data) -> PhotoExifSummary? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return exifSummary(from: properties)
    }

    private func exifSummary(from properties: [CFString: Any]) -> PhotoExifSummary {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]

        let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
        let exposureSeconds = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let aperture = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue

        return PhotoExifSummary(
            iso: iso,
            exposureSeconds: exposureSeconds,
            aperture: aperture,
            focalLength: focalLength
        )
    }

    private static func shutterSpeedString(seconds: Double) -> String {
        guard seconds > 0 else { return "-" }

        if seconds >= 1 {
            if seconds.rounded() == seconds {
                return "\(Int(seconds))s"
            }
            return String(format: "%.1fs", seconds)
        }

        let denominator = max(1, Int((1.0 / seconds).rounded()))
        return "1/\(denominator)s"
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
        statusMessage = "解析→星位置合わせ→スタック処理中..."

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

        let fileData = makeImageData(from: image, format: format)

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

    private func makeImageData(from image: UIImage, format: ExportFormat) -> Data? {
        switch format {
        case .jpeg:
            return image.jpegData(compressionQuality: 0.95)
        case .heif:
            return encodeImage(image, utType: .heic, quality: 0.92)
        case .tiff:
            return encodeImage(image, utType: .tiff, quality: nil)
        case .psd:
            return PSDExporter.makeFlattenedPSDData(from: image)
        }
    }

    private func encodeImage(_ image: UIImage, utType: UTType, quality: CGFloat?) -> Data? {
        guard let cgImage = image.cgImage else { return nil }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, utType.identifier as CFString, 1, nil) else {
            return nil
        }

        var options: [CFString: Any] = [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }

        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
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
