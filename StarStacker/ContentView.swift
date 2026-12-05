//
//  ContentView.swift
//  StarStacker
//
//  Created by Tomoki Ota on 2026/06/06.
//

import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
import CoreImage
#else
import PhotosUI
import Photos
import UIKit
#endif

struct ContentView: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var project: StackProject
    @Binding var appSettings: AppSettings
    let isNewProject: Bool
    let onSaveNewProject: ((StackProject) -> Void)?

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

    private struct StarSelectionSnapshot {
        let stars: [DetectedStarState]
        let detectedMaxDimension: Double?
    }

    nonisolated private static let groundPointCount = 9
    // Internal mask resolution only. Preview size is determined by the image view layout.
    nonisolated private static let brushMaskResolution = 128
    nonisolated private static let brushOverlayRefreshInterval: TimeInterval = 0.16
    nonisolated private static let brushHistoryLimit = 24
    nonisolated private static let stepBlockMaxHeight: CGFloat = 320
    nonisolated private static let maxPreviewZoomScale: CGFloat = 5

    #if os(macOS)
    @State private var showingFileImporter = false
    @State private var showingFileError = false
    @State private var fileErrorMessage = ""
    #else
    @State private var selectedItems: [PhotosPickerItem] = []
    #endif
    @State private var selectedAssetIdentifiers: [String] = []
    @State private var cachedImageFileNames: [String] = []
    @State private var sourceImages: [StackImage] = []
    @State private var sourceImageNames: [String] = []
    @State private var sourceExifSummaries: [PhotoExifSummary] = []
    @State private var sourceImageProperties: [[CFString: Any]] = []
    @State private var stackedImage: StackImage?

    @State private var isProcessing = false
    @State private var statusMessage = ""

    @State private var stackMode: StackMode = .mean
    @State private var groundStackMode: StackMode = .median
    @State private var blendPolicy: BlendPolicy = .alphaBlend
    @State private var beginnerPreset: BeginnerPreset = .astroBalanced
    @State private var selectedCustomPresetID: UUID?
    @State private var percentileValue = 0.85
    @State private var sigmaClipSigma = 2.5
    @State private var weightedStarBoost = 1.3
    @State private var featherRadius = 0.018
    @State private var exposureCompensation = 0.35
    @State private var baseImageIndex = 0

    @State private var protectForeground = true
    @State private var showOverview = true
    @State private var showStarOverview = true
    @State private var currentStep = 0
    @State private var isDetectingStars = false
    @State private var starDetectionMaxDimension = 1536.0
    @State private var starTapSelectionMode: StarTapSelectionMode = .deselect
    @State private var starTapSelectionRadius = 12.0
    @State private var lastDetectedStarMaxDimension: Double?
    @State private var detectedStars: [DetectedStarState] = []
    @State private var starSelectionUndoHistory: [StarSelectionSnapshot] = []
    @State private var starSelectionRedoHistory: [StarSelectionSnapshot] = []
    @State private var brushMode: GroundBrushMode = .paintGround
    @State private var brushSize = 0.06
    @State private var brushStrength = 0.9
    @State private var groundBrushMask = Array(
        repeating: UInt8(0), count: Self.brushMaskResolution * Self.brushMaskResolution)
    @State private var groundBrushOverlayImage: StackImage?
    @State private var brushUndoHistory: [[UInt8]] = []
    @State private var brushRedoHistory: [[UInt8]] = []
    @State private var brushStrokeStarted = false
    @State private var strokeStartMask: [UInt8]?

    @State private var manualGroundPoints = Array(repeating: 0.62, count: groundPointCount)

    @State private var verticalAdjustment = 0.00

    @State private var showBeforeAfter = true
    @State private var beforeAfterSplit = 0.5

    #if !os(macOS)
    @State private var shareItem: ExportShareItem?
    #endif
    @State private var lastBrushOverlayRefresh = Date.distantPast
    @State private var isStepPanelCollapsed = false
    @State private var isBannerHidden = false
    @State private var didRestoreProjectState = false
    @State private var isHydratingProjectState = false
    @State private var didAutoSaveNewProject = false
    @State private var hasAppliedSingleRotation = false
    @State private var previewBaseScale: CGFloat = 1
    @State private var previewBaseOffset: CGSize = .zero
    @State private var previewPanStartOffset: CGSize = .zero
    @State private var isStarSelectionStrokeActive = false
    @State private var hasRecordedUndoInStarSelectionStroke = false
    @State private var hasChangedInStarSelectionStroke = false
    @State private var isShowingStarSelectionRadiusPreview = false
    @State private var starSelectionPreviewNormalizedLocation = CGPoint(x: 0.5, y: 0.5)
    @State private var starSelectionPreviewHideTask: Task<Void, Never>?
    @State private var isShowingGroundBrushSizePreview = false
    @State private var groundBrushPreviewNormalizedLocation = CGPoint(x: 0.5, y: 0.5)
    @State private var groundBrushPreviewHideTask: Task<Void, Never>?
    @GestureState private var previewPinchScale: CGFloat = 1

    private var baseImage: StackImage? {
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

    private var previewImageForDisplay: StackImage? {
        stackedImage ?? baseImage
    }

    private var isPortraitPreview: Bool {
        guard let image = previewImageForDisplay else { return false }
        return image.size.height > image.size.width
    }

    private func collapsedPreviewHeight(for availableHeight: CGFloat) -> CGFloat {
        if isPortraitPreview {
            return availableHeight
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
        isPortraitPreview && previewImageForDisplay != nil
    }

    private var maxAllowedStep: Int {
        if sourceImages.isEmpty { return 0 }
        if sourceImages.count == 1 { return 2 }
        return 4
    }

    private var selectedDetectedStarCount: Int {
        detectedStars.filter(\.isSelected).count
    }

    private var defaultStarDetectionMaxDimension: Double {
        min(max(appSettings.defaultStarDetectionMaxDimension, 512), 4096)
    }

    private var canShowBrushEditingOverlay: Bool {
        currentStep == 2
    }

    private var canShowOverviewOverlay: Bool {
        canShowBrushEditingOverlay && showOverview
    }

    private var canUseTwoFingerPanOverlay: Bool {
        true
    }

    private var canShowStarOverviewOverlay: Bool {
        currentStep == 1 && showStarOverview && stackedImage == nil
    }

    private var canShowBeforeAfterPreview: Bool {
        (3...4).contains(currentStep) && showBeforeAfter && stackedImage != nil && baseImage != nil
    }

    private var canOpenStep2OrLater: Bool {
        !sourceImages.isEmpty
    }

    private func isStepLocked(_ index: Int) -> Bool {
        if index == 0 { return false }
        if sourceImages.isEmpty { return true }
        if sourceImages.count < 2 && index >= 3 { return true }
        return false
    }

    private var stepPanelHiddenOffset: CGFloat {
        Self.stepBlockMaxHeight + 56
    }

    // private var stepScrollBottomInset: CGFloat {
    //     148
    // }

    private var effectivePreviewScale: CGFloat {
        clampedPreviewScale(previewBaseScale * previewPinchScale)
    }

    private var previewImageAlignment: Alignment {
        isPortraitPreview ? .top : .center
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
        let gain = max(project.settings.idealSnrGain, 1)
        return String(format: "x%.1f (%d枚想定)", gain, idealFrameCount)
    }

    private var remainingCountForIdeal: Int {
        max(0, idealFrameCount - sourceImages.count)
    }

    private var idealFrameCount: Int {
        Int(ceil(project.settings.idealSnrGain * project.settings.idealSnrGain))
    }

    private var currentRecommendation: PresetRecommendation {
        PresetRecommendation(
            skyStackMode: stackMode,
            groundStackMode: groundStackMode,
            blendPolicy: blendPolicy,
            percentile: percentileValue,
            sigmaClipSigma: sigmaClipSigma,
            weightedStarBoost: weightedStarBoost,
            featherRadius: featherRadius,
            exposureCompensation: exposureCompensation
        )
    }

    private var canSaveCurrentAsCustomPreset: Bool {
        !BeginnerPreset.allCases.contains(where: { $0.recommendation == currentRecommendation })
    }

    private var currentStepTitle: String {
        switch currentStep {
        case 0: return "画像を選択"
        case 1: return "星検出"
        case 2: return "地上を保護する"
        case 3: return "stackアルゴリズムの選択"
        case 4: return "画像の保存"
        default: return ""
        }
    }

    private var stepBannerItems: [StepBannerItem] {
        [
            StepBannerItem(index: 0, title: "素材", subtitle: "読み込み", systemImage: "photo.stack"),
            StepBannerItem(index: 1, title: "星検出", subtitle: "DoG", systemImage: "sparkles"),
            StepBannerItem(index: 2, title: "マスク", subtitle: "地上保護", systemImage: "paintbrush.pointed"),
            StepBannerItem(index: 3, title: "スタック", subtitle: "合成設定", systemImage: "sparkles.rectangle.stack"),
            StepBannerItem(index: 4, title: "書き出し", subtitle: "保存/共有", systemImage: "square.and.arrow.up"),
        ]
    }

    var body: some View {
        #if os(macOS)
        observedEditorContent
        #else
        NavigationStack {
            observedEditorContent
        }
        #endif
    }

    private var observedEditorContent: some View {
        withPersistenceObservers(
            withCoreObservers(navigatedEditorContent)
        )
        #if os(macOS)
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            result in
            switch result {
            case .success(let urls):
                Task { await loadSelectedFiles(urls) }
            case .failure(let error):
                showFileError("画像の選択に失敗しました: \(error.localizedDescription)")
            }
        }
        .alert("ファイル操作に失敗しました", isPresented: $showingFileError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(fileErrorMessage)
        }
        #else
        .sheet(item: $shareItem) { item in
            ActivityView(activityItems: [item.url])
        }
        #endif
    }

    private func withCoreObservers<Content: View>(_ view: Content) -> some View {
        view
            .onAppear {
                Task { await restoreProjectStateIfNeeded() }
            }
            #if !os(macOS)
        .onChange(of: selectedItems) { _, _ in
            selectedAssetIdentifiers = selectedItems.compactMap(\.itemIdentifier)
            persistProjectState()
            resetPreviewZoom()
            Task { await loadSelectedImages() }
        }
            #endif
            .onChange(of: stackMode) { _, newValue in
                project.settings.defaultStackMode = newValue
                persistProjectState()
            }
            .onChange(of: groundStackMode) { _, newValue in
                project.settings.defaultGroundStackMode = newValue
                persistProjectState()
            }
            .onChange(of: blendPolicy) { _, newValue in
                project.settings.defaultBlendPolicy = newValue
                persistProjectState()
            }
            .onChange(of: beginnerPreset) { _, newValue in
                project.settings.defaultBeginnerPreset = newValue
                if selectedCustomPresetID != nil {
                    selectedCustomPresetID = nil
                }
                persistProjectState()
            }
            .onChange(of: selectedCustomPresetID) { _, _ in
                persistProjectState()
            }
            .onChange(of: appSettings.customStackPresets) { _, presets in
                if let selectedCustomPresetID,
                    !presets.contains(where: { $0.id == selectedCustomPresetID })
                {
                    self.selectedCustomPresetID = nil
                }
            }
            .onChange(of: protectForeground) { _, enabled in
                project.settings.defaultProtectForeground = true
                persistProjectState()
            }
            .onChange(of: currentStep) { _, newStep in
                let clampedStep = min(newStep, maxAllowedStep)
                if clampedStep != newStep {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        currentStep = clampedStep
                    }
                }

                if currentStep == 2, !showOverview {
                    showOverview = true
                }
                persistProjectState()
            }
            .onChange(of: baseImageIndex) { _, _ in
                persistProjectState()
                resetPreviewZoom()
            }
            .onChange(of: showOverview) { _, enabled in
                persistProjectState()
                if enabled {
                    refreshBrushOverlayImage()
                    lastBrushOverlayRefresh = Date()
                }
            }
    }

    private func withPersistenceObservers<Content: View>(_ view: Content) -> some View {
        view
            .onChange(of: brushMode) { _, _ in persistProjectState() }
            .onChange(of: brushSize) { _, _ in
                persistProjectState()
                guard canShowBrushEditingOverlay, showOverview else { return }
                showGroundBrushSizePreview()
            }
            .onChange(of: brushStrength) { _, _ in persistProjectState() }
            .onChange(of: showStarOverview) { _, _ in persistProjectState() }
            .onChange(of: starDetectionMaxDimension) { _, _ in persistProjectState() }
            .onChange(of: starTapSelectionMode) { _, _ in persistProjectState() }
            .onChange(of: starTapSelectionRadius) { _, _ in
                persistProjectState()
                guard canShowStarOverviewOverlay, appSettings.enableStarOverviewTapSelection else { return }
                showStarSelectionRadiusPreview()
            }
            .onChange(of: percentileValue) { _, _ in persistProjectState() }
            .onChange(of: sigmaClipSigma) { _, _ in persistProjectState() }
            .onChange(of: weightedStarBoost) { _, _ in persistProjectState() }
            .onChange(of: featherRadius) { _, _ in persistProjectState() }
            .onChange(of: exposureCompensation) { _, _ in persistProjectState() }
            .onChange(of: verticalAdjustment) { _, _ in persistProjectState() }
            .onChange(of: showBeforeAfter) { _, _ in persistProjectState() }
            .onChange(of: beforeAfterSplit) { _, _ in persistProjectState() }
    }

    private var navigatedEditorContent: some View {
        editorScaffold
            .navigationTitle(project.name)
            #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if !os(macOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        handleClose()
                    } label: {
                        Label("ホーム", systemImage: "chevron.backward")
                    }
                }
                #endif

                ToolbarItem(placement: rotateButtonPlacement) {
                    Button {
                        rotateImagesClockwise()
                    } label: {
                        Label("横向き", systemImage: "rotate.right")
                    }
                    .disabled((sourceImages.isEmpty && stackedImage == nil) || isProcessing)
                }
            }
    }

    private var rotateButtonPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }

    private var editorScaffold: some View {
        #if os(macOS)
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                previewArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                VStack(alignment: .leading, spacing: 8) {
                    Text(currentStepTitle)
                        .font(.headline)
                    stepPage(height: stepHeight(for: currentStep)) {
                        stepContent(for: currentStep)
                    }
                    .id(currentStep)

                    if appSettings.showStatusMessageInEditor, !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 320)
            }
            stepBottomBanner
        }
        .padding()
        .onDisappear { persistProjectState() }
        #else
        GeometryReader { proxy in
            editorMainContent(for: proxy)
        }
        .overlay(alignment: .bottom) {
            bottomOverlay
        }
        #endif
    }

    #if !os(macOS)
    private func editorMainContent(for proxy: GeometryProxy) -> some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: hideNonPreviewContent ? 0 : 16) {
                previewArea
                    .frame(height: hideNonPreviewContent ? nil : currentPreviewHeight(for: proxy.size.height))
                    .frame(maxHeight: hideNonPreviewContent ? .infinity : nil)
                    .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(hideNonPreviewContent ? 0 : 16)
        }
    }

    private var bottomOverlay: some View {
        VStack(spacing: 0) {
            stepFloatingLayer
                .padding(.horizontal)
                .padding(.bottom, 12)
            stepBottomBanner
                .padding(.horizontal)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity)
    }

    private var stepFloatingLayer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Step \(currentStep + 1) / 5")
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
    #endif

    private var stepBottomBanner: some View {
        #if os(macOS)
        HStack(spacing: 10) {
            ForEach(stepBannerItems, id: \.index) { item in
                Button {
                    currentStep = item.index
                } label: {
                    Label(item.title, systemImage: item.systemImage)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(item.index == currentStep ? .accentColor : nil)
                .accessibilityAddTraits(item.index == currentStep ? .isSelected : [])
                .disabled(isStepLocked(item.index) || isProcessing)
            }
        }
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(stepBannerItems, id: \.index) { item in
                    let isSelected = currentStep == item.index
                    let iconBackgroundColor: Color =
                        isSelected ? Color.white.opacity(0.28) : Color.primary.opacity(0.08)
                    let subtitleColor: Color = isSelected ? Color.primary.opacity(0.92) : .secondary
                    let isLockedStep = isStepLocked(item.index)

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
                                : [
                                    Color(.secondarySystemBackground).opacity(0.98),
                                    Color(.tertiarySystemBackground).opacity(0.98),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(
                                isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1
                            )
                    }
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
        #endif
    }

    @ViewBuilder
    private var previewArea: some View {
        if let stacked = stackedImage,
            let original = baseImage,
            canShowBeforeAfterPreview
        {
            transformedPreview {
                BeforeAfterSplitView(
                    beforeImage: original,
                    afterImage: stacked,
                    split: $beforeAfterSplit
                )
            }
        } else if let stackedImage {
            transformedPreview {
                centeredPreviewImage(stackedImage)
            }
        } else if let first = baseImage {
            transformedPreview {
                centeredPreviewImage(first)
            }
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(.gray.opacity(0.15))
                .frame(height: 220)
                .overlay {
                    Label("プレビュー", systemImage: "camera.metering.matrix")
                        .foregroundStyle(.secondary)
                }
                .overlay {
                    previewProcessingOverlay
                }
        }
    }

    private func transformedPreview<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            content()
            previewOverlayContent
            previewProcessingOverlay
        }
        .scaleEffect(effectivePreviewScale)
        .offset(previewBaseOffset)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            #if os(macOS)
            macPreviewInteraction
            #else
            if canUseTwoFingerPanOverlay {
                TwoFingerPanOverlay(
                    onPan: { translation, canvasSize, phase in
                        handleTwoFingerPan(translation: translation, canvasSize: canvasSize, phase: phase)
                    },
                    onSingleFingerDrag: singleFingerDragHandler(),
                    onSingleFingerDragEnd: {
                        if canShowBrushEditingOverlay {
                            finishBrushStroke()
                            return
                        }
                        if canShowStarOverviewOverlay, appSettings.enableStarOverviewTapSelection {
                            finishStarSelectionStroke()
                        }
                    },
                    onSingleFingerTap: { location, canvasSize in
                        guard canShowStarOverviewOverlay,
                            appSettings.enableStarOverviewTapSelection
                        else {
                            return
                        }
                        applyStarSelectionAroundTap(
                            at: location,
                            canvasSize: canvasSize,
                            radius: CGFloat(starTapSelectionRadius),
                            mode: starTapSelectionMode
                        )
                    }
                )
            }
            #endif
        }
        .simultaneousGesture(previewZoomGesture)
        #if !os(macOS)
        .simultaneousGesture(previewSwipeGesture)
        .simultaneousGesture(previewStepPanelGesture)
        #endif
    }

    #if os(macOS)
    private var macPreviewInteraction: some View {
        GeometryReader { proxy in
            if let drag = singleFingerDragHandler() {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag($0.location, proxy.size) }
                            .onEnded {
                                drag($0.location, proxy.size)
                                if canShowBrushEditingOverlay {
                                    finishBrushStroke()
                                } else if canShowStarOverviewOverlay {
                                    finishStarSelectionStroke()
                                }
                            })
            } else if effectivePreviewScale > 1.01 {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture()
                            .onChanged {
                                handleTwoFingerPan(translation: $0.translation, canvasSize: proxy.size, phase: .changed)
                            }
                            .onEnded {
                                handleTwoFingerPan(translation: $0.translation, canvasSize: proxy.size, phase: .ended)
                            })
            }
        }
    }
    #endif

    @ViewBuilder
    private var previewProcessingOverlay: some View {
        if isProcessing || isDetectingStars {
            VStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                Text(isProcessing ? "スタック処理中..." : "DoGで星を検出中...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    private func singleFingerDragHandler() -> ((CGPoint, CGSize) -> Void)? {
        if canShowBeforeAfterPreview {
            return { location, canvasSize in
                let adjustedLocation = locationInPreviewContent(from: location, canvasSize: canvasSize)
                guard let image = previewImageForDisplay else { return }
                let usesHorizontalDivider = image.size.height > image.size.width
                if usesHorizontalDivider {
                    guard canvasSize.height > 0 else { return }
                    let normalized = adjustedLocation.y / canvasSize.height
                    beforeAfterSplit = min(max(normalized, 0), 1)
                    return
                }

                guard canvasSize.width > 0 else { return }
                let normalized = adjustedLocation.x / canvasSize.width
                beforeAfterSplit = min(max(normalized, 0), 1)
            }
        }

        if canShowBrushEditingOverlay {
            return { location, size in
                applyBrush(at: location, in: size)
            }
        }

        if canShowStarOverviewOverlay, appSettings.enableStarOverviewTapSelection {
            return { location, size in
                applyStarSelectionBrush(at: location, canvasSize: size)
            }
        }

        return nil
    }

    private func centeredPreviewImage(_ image: StackImage) -> some View {
        GeometryReader { proxy in
            Image(stackImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
        }
    }

    @ViewBuilder
    private var previewOverlayContent: some View {
        ZStack {
            if canShowStarOverviewOverlay {
                starDetectionOverlay
            }

            if canShowOverviewOverlay {
                groundOverlay
            }

            #if !os(macOS)
            if canShowBrushEditingOverlay && !canUseTwoFingerPanOverlay {
                BrushPaintOverlay(
                    onPaint: { location, size in
                        applyBrush(at: location, in: size)
                    },
                    onPaintEnd: {
                        finishBrushStroke()
                    })
            }
            #endif
        }
    }

    private var starDetectionOverlay: some View {
        GeometryReader { proxy in
            ZStack {
                if let imageRect = previewImageRect(in: proxy.size) {
                    Canvas { context, _ in
                        var dots = Path()
                        for star in detectedStars where star.isSelected {
                            let x = imageRect.minX + CGFloat(star.x) * imageRect.width
                            let y = imageRect.minY + CGFloat(star.y) * imageRect.height
                            dots.addRect(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                        context.fill(dots, with: .color(.yellow))

                        if isShowingStarSelectionRadiusPreview {
                            let nx = min(max(starSelectionPreviewNormalizedLocation.x, 0), 1)
                            let ny = min(max(starSelectionPreviewNormalizedLocation.y, 0), 1)
                            let center = CGPoint(
                                x: imageRect.minX + nx * imageRect.width,
                                y: imageRect.minY + ny * imageRect.height
                            )
                            let ringRadius = max(4, CGFloat(starTapSelectionRadius))

                            var ring = Path()
                            ring.addEllipse(
                                in: CGRect(
                                    x: center.x - ringRadius,
                                    y: center.y - ringRadius,
                                    width: ringRadius * 2,
                                    height: ringRadius * 2
                                )
                            )
                            context.stroke(ring, with: .color(.yellow.opacity(0.95)), lineWidth: 2)

                            var centerDot = Path()
                            centerDot.addEllipse(in: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
                            context.fill(centerDot, with: .color(.yellow.opacity(0.95)))
                        }
                    }
                    .allowsHitTesting(appSettings.enableStarOverviewTapSelection)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard appSettings.enableStarOverviewTapSelection else { return }
                                applyStarSelectionBrush(at: value.location, canvasSize: proxy.size)
                            }
                            .onEnded { value in
                                guard appSettings.enableStarOverviewTapSelection else { return }
                                applyStarSelectionBrush(at: value.location, canvasSize: proxy.size)
                                finishStarSelectionStroke()
                            }
                    )
                }
            }
        }
        .allowsHitTesting(true)
    }

    private func applyStarSelectionBrush(at location: CGPoint, canvasSize: CGSize) {
        guard !detectedStars.isEmpty else { return }
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }

        if !isStarSelectionStrokeActive {
            isStarSelectionStrokeActive = true
            hasRecordedUndoInStarSelectionStroke = false
            hasChangedInStarSelectionStroke = false
        }

        let didChange = applyStarSelectionAroundTap(
            at: location,
            canvasSize: canvasSize,
            radius: CGFloat(starTapSelectionRadius),
            mode: starTapSelectionMode,
            recordUndoSnapshot: !hasRecordedUndoInStarSelectionStroke,
            persistImmediately: false
        )

        if didChange {
            hasChangedInStarSelectionStroke = true
            hasRecordedUndoInStarSelectionStroke = true
        }
    }

    private func finishStarSelectionStroke() {
        guard isStarSelectionStrokeActive else { return }
        isStarSelectionStrokeActive = false

        if hasChangedInStarSelectionStroke {
            persistProjectState(clampCurrentStep: false)
        }

        hasRecordedUndoInStarSelectionStroke = false
        hasChangedInStarSelectionStroke = false
    }

    @discardableResult
    private func applyStarSelectionAroundTap(
        at location: CGPoint,
        canvasSize: CGSize,
        radius: CGFloat,
        mode: StarTapSelectionMode,
        recordUndoSnapshot: Bool = true,
        persistImmediately: Bool = true
    ) -> Bool {
        guard !detectedStars.isEmpty else { return false }
        guard let imageRect = previewImageRect(in: canvasSize) else { return false }

        showStarSelectionRadiusPreview(at: location, canvasSize: canvasSize)

        let adjusted = locationInPreviewContent(from: location, canvasSize: canvasSize)
        let clampedRadius = max(4, radius)
        let radius2 = clampedRadius * clampedRadius

        let isSelected = mode == .select
        var changedIndices: [Int] = []
        changedIndices.reserveCapacity(64)

        for index in detectedStars.indices {
            let star = detectedStars[index]
            guard star.isSelected != isSelected else { continue }
            let x = imageRect.minX + CGFloat(star.x) * imageRect.width
            let y = imageRect.minY + CGFloat(star.y) * imageRect.height
            let dx = adjusted.x - x
            let dy = adjusted.y - y
            let distance2 = dx * dx + dy * dy
            if distance2 <= radius2 {
                changedIndices.append(index)
            }
        }

        guard !changedIndices.isEmpty else { return false }

        if recordUndoSnapshot {
            pushStarSelectionUndoSnapshotIfNeeded()
        }
        for index in changedIndices {
            detectedStars[index].isSelected = isSelected
        }
        if persistImmediately {
            persistProjectState(clampCurrentStep: false)
        }

        return true
    }

    private func showStarSelectionRadiusPreview(at location: CGPoint? = nil, canvasSize: CGSize? = nil) {
        if let location, let canvasSize {
            updateStarSelectionPreviewLocation(at: location, canvasSize: canvasSize)
        }

        isShowingStarSelectionRadiusPreview = true
        starSelectionPreviewHideTask?.cancel()
        starSelectionPreviewHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            isShowingStarSelectionRadiusPreview = false
        }
    }

    private func updateStarSelectionPreviewLocation(at location: CGPoint, canvasSize: CGSize) {
        guard let imageRect = previewImageRect(in: canvasSize), imageRect.width > 0, imageRect.height > 0 else {
            return
        }

        let adjusted = locationInPreviewContent(from: location, canvasSize: canvasSize)
        let nx = min(max((adjusted.x - imageRect.minX) / imageRect.width, 0), 1)
        let ny = min(max((adjusted.y - imageRect.minY) / imageRect.height, 0), 1)
        starSelectionPreviewNormalizedLocation = CGPoint(x: nx, y: ny)
    }

    private var previewSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                guard currentStep == 0 else { return }
                guard effectivePreviewScale <= 1.01 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy), abs(dx) > 32 else { return }
                moveBaseIndex(by: dx < 0 ? 1 : -1)
            }
    }

    private var previewStepPanelGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard effectivePreviewScale <= 1.01 else { return }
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

    private var previewZoomGesture: some Gesture {
        MagnificationGesture()
            .updating($previewPinchScale) { value, state, _ in
                state = value
            }
            .onEnded { value in
                previewBaseScale = clampedPreviewScale(previewBaseScale * value)
                if previewBaseScale <= 1.01 {
                    previewBaseOffset = .zero
                    previewPanStartOffset = .zero
                }
            }
    }

    private func clampedPreviewScale(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), Self.maxPreviewZoomScale)
    }

    private func resetPreviewZoom() {
        previewBaseScale = 1
        previewBaseOffset = .zero
        previewPanStartOffset = .zero
    }

    private func handleTwoFingerPan(translation: CGSize, canvasSize: CGSize, phase: TwoFingerPanPhase) {
        guard effectivePreviewScale > 1.01 else {
            previewBaseOffset = .zero
            previewPanStartOffset = .zero
            return
        }

        switch phase {
        case .began:
            previewPanStartOffset = previewBaseOffset
        case .changed, .ended:
            let rawOffset = CGSize(
                width: previewPanStartOffset.width + translation.width,
                height: previewPanStartOffset.height + translation.height
            )
            previewBaseOffset = clampedPreviewOffset(rawOffset, in: canvasSize, scale: effectivePreviewScale)
            if phase == .ended {
                previewPanStartOffset = previewBaseOffset
            }
        case .cancelled:
            previewPanStartOffset = previewBaseOffset
        }
    }

    private func clampedPreviewOffset(_ offset: CGSize, in canvasSize: CGSize, scale: CGFloat) -> CGSize {
        let maxX = max(0, (canvasSize.width * scale - canvasSize.width) * 0.5)
        let maxY = max(0, (canvasSize.height * scale - canvasSize.height) * 0.5)

        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func moveBaseIndex(by delta: Int) {
        guard !sourceImages.isEmpty else { return }
        baseImageIndex = min(max(baseImageIndex + delta, 0), sourceImages.count - 1)
    }

    private func toggleDetectedStarSelection(id: UUID) {
        guard let index = detectedStars.firstIndex(where: { $0.id == id }) else { return }
        pushStarSelectionUndoSnapshotIfNeeded()
        detectedStars[index].isSelected.toggle()
        persistProjectState()
    }

    private func clearDetectedStarSelection() {
        guard detectedStars.contains(where: \.isSelected) else { return }
        pushStarSelectionUndoSnapshotIfNeeded()
        for i in detectedStars.indices {
            detectedStars[i].isSelected = false
        }
        persistProjectState()
    }

    private func pushStarSelectionUndoSnapshotIfNeeded() {
        starSelectionUndoHistory.append(
            StarSelectionSnapshot(
                stars: detectedStars,
                detectedMaxDimension: lastDetectedStarMaxDimension
            )
        )
        if starSelectionUndoHistory.count > Self.brushHistoryLimit {
            starSelectionUndoHistory.removeFirst(starSelectionUndoHistory.count - Self.brushHistoryLimit)
        }
        starSelectionRedoHistory.removeAll(keepingCapacity: true)
    }

    private func undoStarSelection() {
        guard let previous = starSelectionUndoHistory.popLast() else { return }
        starSelectionRedoHistory.append(
            StarSelectionSnapshot(
                stars: detectedStars,
                detectedMaxDimension: lastDetectedStarMaxDimension
            )
        )
        detectedStars = previous.stars
        lastDetectedStarMaxDimension = previous.detectedMaxDimension
        persistProjectState(clampCurrentStep: false)
    }

    private func redoStarSelection() {
        guard let next = starSelectionRedoHistory.popLast() else { return }
        starSelectionUndoHistory.append(
            StarSelectionSnapshot(
                stars: detectedStars,
                detectedMaxDimension: lastDetectedStarMaxDimension
            )
        )
        if starSelectionUndoHistory.count > Self.brushHistoryLimit {
            starSelectionUndoHistory.removeFirst(starSelectionUndoHistory.count - Self.brushHistoryLimit)
        }
        detectedStars = next.stars
        lastDetectedStarMaxDimension = next.detectedMaxDimension
        persistProjectState(clampCurrentStep: false)
    }

    private func clearStarSelectionHistory() {
        starSelectionUndoHistory.removeAll(keepingCapacity: true)
        starSelectionRedoHistory.removeAll(keepingCapacity: true)
    }

    @MainActor
    private func runStarDetectionIfNeeded(force: Bool) async {
        if isDetectingStars { return }

        guard let image = baseImage else {
            detectedStars = []
            lastDetectedStarMaxDimension = nil
            clearStarSelectionHistory()
            return
        }

        if !force, !detectedStars.isEmpty { return }
        if force, !detectedStars.isEmpty {
            pushStarSelectionUndoSnapshotIfNeeded()
        }

        isDetectingStars = true
        defer { isDetectingStars = false }
        let maxDimension = Int(starDetectionMaxDimension.rounded())
        let points = await Task.detached(priority: .userInitiated) {
            ImageStackProcessor.detectStarsDoG(from: image, maxDimension: maxDimension)
        }.value
        lastDetectedStarMaxDimension = Double(maxDimension)

        let width = max(image.size.width, 1)
        let height = max(image.size.height, 1)
        detectedStars = points.map { point in
            DetectedStarState(
                x: min(max(Double(point.x) / Double(width), 0), 1),
                y: min(max(Double(point.y) / Double(height), 0), 1),
                brightness: Double(point.brightness),
                isSelected: true
            )
        }
        showStarOverview = true
        statusMessage = "DoGで星を\(detectedStars.count)個検出しました。タップで選択を調整できます。"
        persistProjectState()
    }

    private func applyBrush(at location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let adjustedLocation = locationInPreviewContent(from: location, canvasSize: size)
        guard let imageRect = previewImageRect(in: size), imageRect.contains(adjustedLocation) else { return }
        beginBrushStrokeIfNeeded()
        showGroundBrushSizePreview(at: location, canvasSize: size)

        let resolution = Self.brushMaskResolution
        let normalizedX = min(max((adjustedLocation.x - imageRect.minX) / imageRect.width, 0), 1)
        let normalizedY = min(max((adjustedLocation.y - imageRect.minY) / imageRect.height, 0), 1)
        let px = normalizedX * CGFloat(resolution - 1)
        let py = normalizedY * CGFloat(resolution - 1)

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

        stackedImage = nil

        // Avoid expensive preview image regeneration while painting unless overview is visible.
        guard showOverview else { return }

        let now = Date()
        if now.timeIntervalSince(lastBrushOverlayRefresh) > Self.brushOverlayRefreshInterval {
            refreshBrushOverlayImage()
            lastBrushOverlayRefresh = now
        }
    }

    private func beginBrushStrokeIfNeeded() {
        guard !brushStrokeStarted else { return }
        brushStrokeStarted = true
        strokeStartMask = groundBrushMask
    }

    private func finishBrushStroke() {
        let previousMask = strokeStartMask
        brushStrokeStarted = false
        strokeStartMask = nil

        if let previousMask, previousMask != groundBrushMask {
            brushUndoHistory.append(previousMask)
            if brushUndoHistory.count > Self.brushHistoryLimit {
                brushUndoHistory.removeFirst(brushUndoHistory.count - Self.brushHistoryLimit)
            }
            brushRedoHistory.removeAll(keepingCapacity: true)
        }

        refreshBrushOverlayImage()
        persistProjectState()
    }

    private func applyBrushMask(_ mask: [UInt8], recordHistory: Bool) {
        guard mask.count == Self.brushMaskResolution * Self.brushMaskResolution else { return }
        guard mask != groundBrushMask else { return }

        finishBrushStroke()

        if recordHistory {
            brushUndoHistory.append(groundBrushMask)
            if brushUndoHistory.count > Self.brushHistoryLimit {
                brushUndoHistory.removeFirst(brushUndoHistory.count - Self.brushHistoryLimit)
            }
            brushRedoHistory.removeAll(keepingCapacity: true)
        }

        groundBrushMask = mask
        stackedImage = nil
        refreshBrushOverlayImage()
        persistProjectState(clampCurrentStep: false)
    }

    private func undoBrushMask() {
        finishBrushStroke()
        guard let previous = brushUndoHistory.popLast() else { return }
        brushRedoHistory.append(groundBrushMask)
        groundBrushMask = previous
        stackedImage = nil
        refreshBrushOverlayImage()
        persistProjectState(clampCurrentStep: false)
    }

    private func redoBrushMask() {
        finishBrushStroke()
        guard let next = brushRedoHistory.popLast() else { return }
        brushUndoHistory.append(groundBrushMask)
        if brushUndoHistory.count > Self.brushHistoryLimit {
            brushUndoHistory.removeFirst(brushUndoHistory.count - Self.brushHistoryLimit)
        }
        groundBrushMask = next
        stackedImage = nil
        refreshBrushOverlayImage()
        persistProjectState(clampCurrentStep: false)
    }

    private func clearBrushHistory() {
        brushUndoHistory.removeAll(keepingCapacity: true)
        brushRedoHistory.removeAll(keepingCapacity: true)
        brushStrokeStarted = false
        strokeStartMask = nil
    }

    private func refreshBrushOverlayImage() {
        groundBrushOverlayImage = ImageStackProcessor.makeBrushOverlayImage(
            from: groundBrushMask,
            resolution: Self.brushMaskResolution
        )
    }

    private func previewImageRect(in canvasSize: CGSize) -> CGRect? {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return nil }
        guard let image = previewImageForDisplay, image.size.width > 0, image.size.height > 0 else { return nil }

        let scale = min(canvasSize.width / image.size.width, canvasSize.height / image.size.height)
        let fittedWidth = image.size.width * scale
        let fittedHeight = image.size.height * scale
        let originX = (canvasSize.width - fittedWidth) * 0.5
        let originY = (canvasSize.height - fittedHeight) * 0.5

        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }

    private func locationInPreviewContent(from location: CGPoint, canvasSize: CGSize) -> CGPoint {
        let scale = effectivePreviewScale
        guard scale > 1.001 || previewBaseOffset != .zero else { return location }

        let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
        let x = (location.x - center.x - previewBaseOffset.width) / scale + center.x
        let y = (location.y - center.y - previewBaseOffset.height) / scale + center.y
        return CGPoint(x: x, y: y)
    }

    private var groundOverlay: some View {
        GeometryReader { proxy in
            ZStack {
                if canShowOverviewOverlay,
                    let imageRect = previewImageRect(in: proxy.size)
                {
                    if let brushOverlay = groundBrushOverlayImage {
                        Image(stackImage: brushOverlay)
                            .resizable()
                            .interpolation(.none)
                            .antialiased(false)
                            .frame(width: imageRect.width, height: imageRect.height)
                            .position(x: imageRect.midX, y: imageRect.midY)
                            .allowsHitTesting(false)
                    }

                    if isShowingGroundBrushSizePreview {
                        let nx = min(max(groundBrushPreviewNormalizedLocation.x, 0), 1)
                        let ny = min(max(groundBrushPreviewNormalizedLocation.y, 0), 1)
                        let center = CGPoint(
                            x: imageRect.minX + nx * imageRect.width,
                            y: imageRect.minY + ny * imageRect.height
                        )
                        let ringRadius = max(4, imageRect.width * CGFloat(brushSize))

                        Circle()
                            .stroke(.white.opacity(0.98), lineWidth: 2)
                            .frame(width: ringRadius * 2, height: ringRadius * 2)
                            .position(center)
                            .allowsHitTesting(false)

                        Circle()
                            .fill(.white.opacity(0.98))
                            .frame(width: 4, height: 4)
                            .position(center)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func showGroundBrushSizePreview(at location: CGPoint? = nil, canvasSize: CGSize? = nil) {
        if let location, let canvasSize {
            updateGroundBrushPreviewLocation(at: location, canvasSize: canvasSize)
        }

        isShowingGroundBrushSizePreview = true
        groundBrushPreviewHideTask?.cancel()
        groundBrushPreviewHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            isShowingGroundBrushSizePreview = false
        }
    }

    private func updateGroundBrushPreviewLocation(at location: CGPoint, canvasSize: CGSize) {
        guard let imageRect = previewImageRect(in: canvasSize), imageRect.width > 0, imageRect.height > 0 else {
            return
        }

        let adjusted = locationInPreviewContent(from: location, canvasSize: canvasSize)
        let nx = min(max((adjusted.x - imageRect.minX) / imageRect.width, 0), 1)
        let ny = min(max((adjusted.y - imageRect.minY) / imageRect.height, 0), 1)
        groundBrushPreviewNormalizedLocation = CGPoint(x: nx, y: ny)
    }

    #if !os(macOS)
    private var stepPager: some View {
        TabView(selection: $currentStep) {
            ForEach(stepBannerItems, id: \.index) { step in
                stepPage(height: stepHeight(for: step.index)) {
                    stepContent(for: step.index)
                }
                .tag(step.index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: Self.stepBlockMaxHeight, alignment: .top)
    }
    #endif

    @ViewBuilder
    private func stepContent(for step: Int) -> some View {
        switch step {
        case 0:
            PhotoImportStepView(
                showAdvancedMetrics: appSettings.showAdvancedMetrics,
                sourceImageCount: sourceImages.count,
                baseImageName: sourceImages.isEmpty ? nil : baseImageName,
                baseExifSummary: baseExifSummaryText,
                currentSnrText: currentSnrText,
                idealSnrText: idealSnrText,
                remainingCountForIdeal: remainingCountForIdeal
            ) {
                #if os(macOS)
                Button {
                    showingFileImporter = true
                } label: {
                    Label("画像ファイルを選択", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing)

                if sourceImages.count > 1 {
                    HStack {
                        Button("前の写真", systemImage: "chevron.left") { moveBaseIndex(by: -1) }
                            .disabled(isProcessing || baseImageIndex == 0)
                        Button("次の写真", systemImage: "chevron.right") { moveBaseIndex(by: 1) }
                            .disabled(isProcessing || baseImageIndex >= sourceImages.count - 1)
                    }
                }
                #else
                PhotosPicker(
                    selection: $selectedItems,
                    maxSelectionCount: appSettings.maxImportSelectionCount,
                    matching: .images,
                    preferredItemEncoding: .automatic
                ) {
                    Label("写真を選択", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                #endif
            }
        case 1:
            StarDetectionStepView(
                starDetectionMaxDimension: $starDetectionMaxDimension,
                enableStarOverviewTapSelection: $appSettings.enableStarOverviewTapSelection,
                starTapSelectionMode: $starTapSelectionMode,
                starTapSelectionRadius: $starTapSelectionRadius,
                lastDetectedStarMaxDimension: lastDetectedStarMaxDimension,
                showStarOverview: $showStarOverview,
                isDetectingStars: isDetectingStars,
                detectedCount: detectedStars.count,
                canUndoSelection: !starSelectionUndoHistory.isEmpty,
                canRedoSelection: !starSelectionRedoHistory.isEmpty,
                onRedetect: {
                    Task { await runStarDetectionIfNeeded(force: true) }
                },
                onUndoSelection: {
                    undoStarSelection()
                },
                onRedoSelection: {
                    redoStarSelection()
                },
                onClearSelection: {
                    clearDetectedStarSelection()
                }
            ).padding(.trailing, 8)
        case 2:
            ForegroundProtectionStepView(
                showOverview: $showOverview,
                brushMode: $brushMode,
                brushSize: $brushSize,
                brushStrength: $brushStrength,
                canUndoBrush: !brushUndoHistory.isEmpty,
                canRedoBrush: !brushRedoHistory.isEmpty,
                onUndoBrush: {
                    undoBrushMask()
                },
                onRedoBrush: {
                    redoBrushMask()
                },
                onResetBrush: {
                    let emptyMask = Array(
                        repeating: UInt8(0), count: Self.brushMaskResolution * Self.brushMaskResolution)
                    applyBrushMask(emptyMask, recordHistory: true)
                }
            )
            .padding(.trailing, 8)
        case 3:
            VStack(alignment: .leading, spacing: 12) {
                StackSettingsStepView(
                    beginnerPreset: $beginnerPreset,
                    selectedCustomPresetID: $selectedCustomPresetID,
                    skyStackMode: $stackMode,
                    groundStackMode: $groundStackMode,
                    blendPolicy: $blendPolicy,
                    percentileValue: $percentileValue,
                    sigmaClipSigma: $sigmaClipSigma,
                    weightedStarBoost: $weightedStarBoost,
                    featherRadius: $featherRadius,
                    exposureCompensation: $exposureCompensation,
                    sourceImageCount: sourceImages.count,
                    estimatedNoisePercent: estimatedNoisePercent,
                    isProcessing: isProcessing,
                    customPresets: appSettings.customStackPresets,
                    canSaveCurrentAsCustomPreset: canSaveCurrentAsCustomPreset,
                    onApplyPreset: { preset in
                        applyBeginnerPreset(preset)
                    },
                    onApplyCustomPreset: { presetID in
                        applyCustomPreset(id: presetID)
                    },
                    onSaveCurrentAsCustomPreset: { name in
                        saveCurrentAsCustomPreset(named: name)
                    },
                    onStartStack: {
                        Task { await stackSelectedImages() }
                    }
                )

                if stackedImage != nil, baseImage != nil {
                    Toggle("Before / After プレビュー", isOn: $showBeforeAfter)
                }

                // Step4コンテンツ最下部に余白を置く。
                Color.clear.frame(height: 18)
            }
        case 4:
            ExportStepView(
                isProcessing: isProcessing,
                hasStackedImage: stackedImage != nil,
                preferredExportFormat: project.settings.defaultExportFormat,
                onSaveToCameraRoll: saveToCameraRollAction,
                onExportPreferred: {
                    exportCurrentImage(as: project.settings.defaultExportFormat)
                },
                onExport: { format in
                    exportCurrentImage(as: format)
                }
            )
        default:
            EmptyView()
        }
    }

    private func stepHeight(for step: Int) -> CGFloat {
        switch step {
        case 1: return 250
        case 2: return 390
        case 3: return 430
        case 4: return 220
        default: return 260
        }
    }

    // private func stepPage<Content: View>(height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
    //     VStack(alignment: .leading, spacing: 12) {
    //         ScrollView {
    //             VStack(alignment: .leading, spacing: 12) {
    //                 content()
    //             }
    //             .padding(.top, 6)
    //         }
    //         .scrollIndicators(.visible)
    //     }
    //     // .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
    //     .padding()
    //     .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    //     .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // }
    private func stepPage<Content: View>(
        height: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        //    let pageHeight = min(height, Self.stepBlockMaxHeight)

        return VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .padding(.top, 6)
                //    .padding(.bottom, stepScrollBottomInset)
            }
            .scrollIndicators(.visible)
        }
        //    .frame(maxWidth: .infinity, minHeight: pageHeight, maxHeight: pageHeight, alignment: .topLeading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    #if os(macOS)
    private func showFileError(_ message: String) {
        fileErrorMessage = message
        showingFileError = true
    }

    private func loadSelectedFiles(_ urls: [URL]) async {
        guard !isProcessing else { return }
        guard !urls.isEmpty else { return }
        let limit = appSettings.maxImportSelectionCount
        guard urls.count <= limit else {
            showFileError("\(limit)枚以下の画像を選択してください。")
            return
        }

        isProcessing = true
        defer { isProcessing = false }

        var images: [StackImage] = []
        var imageData: [Data] = []
        var names: [String] = []
        var properties: [[CFString: Any]] = []
        for url in urls {
            do {
                let (image, data) = try await Self.readImageFile(at: url)
                images.append(image)
                imageData.append(data)
                names.append(url.lastPathComponent)
                properties.append(imageProperties(from: data) ?? [:])
            } catch {
                showFileError("\(url.lastPathComponent) を読み込めませんでした: \(error.localizedDescription)")
                return
            }
        }

        selectedAssetIdentifiers = []
        stackedImage = nil
        resetPreviewZoom()
        applyImportedImages(
            images, data: imageData, names: names, exif: properties.map(exifSummary(from:)), properties: properties)
        if cachedImageFileNames.count != images.count {
            showFileError("画像は読み込まれましたが、プロジェクトのキャッシュに保存できませんでした。")
        }
        if images.count == 1 {
            statusMessage = "1枚を読み込みました。スタックには2枚以上必要です。"
        }
    }

    @concurrent private static func readImageFile(at url: URL) async throws -> (StackImage, Data) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: url)
        guard let image = StackImage(data: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (image, data)
    }
    #else
    @MainActor
    private func loadSelectedImages() async {
        isProcessing = true
        stackedImage = nil

        var loaded: [StackImage] = []
        var loadedData: [Data] = []
        var loadedNames: [String] = []
        var loadedExifSummaries: [PhotoExifSummary] = []
        var loadedProperties: [[CFString: Any]] = []

        for (index, item) in selectedItems.enumerated() {
            if let pickedFile = try? await item.loadTransferable(type: PickedImageFile.self),
                let data = try? Data(contentsOf: pickedFile.url),
                let image = UIImage(data: data)
            {
                loaded.append(image)
                loadedData.append(data)
                loadedNames.append(pickedFile.url.lastPathComponent)
                loadedExifSummaries.append(
                    exifSummary(from: pickedFile.url) ?? exifSummary(from: data)
                        ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil))
                loadedProperties.append(imageProperties(from: pickedFile.url) ?? imageProperties(from: data) ?? [:])
            } else if let data = try? await item.loadTransferable(type: Data.self),
                let image = UIImage(data: data)
            {
                loaded.append(image)
                loadedData.append(data)
                loadedNames.append(resolveDisplayName(for: item, fallbackIndex: index))
                loadedExifSummaries.append(
                    exifSummary(from: data)
                        ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil))
                loadedProperties.append(imageProperties(from: data) ?? [:])
            }
        }

        applyImportedImages(
            loaded, data: loadedData, names: loadedNames, exif: loadedExifSummaries, properties: loadedProperties)
        isProcessing = false
    }
    #endif

    private func applyImportedImages(
        _ images: [StackImage], data: [Data], names: [String], exif: [PhotoExifSummary], properties: [[CFString: Any]]
    ) {
        sourceImages = images
        sourceImageNames = names
        sourceExifSummaries = exif
        sourceImageProperties = properties
        hasAppliedSingleRotation = false
        detectedStars = []
        clearStarSelectionHistory()
        baseImageIndex = 0
        verticalAdjustment = 0
        manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
        clearBrushHistory()
        cachedImageFileNames = cacheSelectedImageData(data)
        refreshBrushOverlayImage()

        statusMessage = "\(images.count)枚を読み込みました。スタックできます。"
        syncNewProjectIfNeeded(hasLoadedImages: !images.isEmpty)
        persistProjectState()
    }

    @MainActor
    private func restoreProjectStateIfNeeded() async {
        guard !didRestoreProjectState else { return }
        didRestoreProjectState = true

        isHydratingProjectState = true
        defer { isHydratingProjectState = false }

        let state = project.editorState

        if state.hasSavedSession {
            selectedAssetIdentifiers = state.selectedAssetIdentifiers
            cachedImageFileNames = state.cachedImageFileNames
            detectedStars = state.detectedStars
            lastDetectedStarMaxDimension = state.lastDetectedStarMaxDimension
            starTapSelectionMode = state.starTapSelectionMode
            starTapSelectionRadius = min(max(state.starTapSelectionRadius, 4), 48)
            clearStarSelectionHistory()
            let restoredSensitivity = state.starDetectionSensitivity
            if restoredSensitivity < 128 {
                // 旧バージョン(0.20...0.95)保存値は新UIの既定へフォールバック。
                starDetectionMaxDimension = defaultStarDetectionMaxDimension
            } else {
                starDetectionMaxDimension = min(max(restoredSensitivity, 512), 4096)
            }
            showStarOverview = state.showStarOverview
            stackMode = state.stackMode
            groundStackMode = state.groundStackMode ?? project.settings.defaultGroundStackMode ?? .median
            blendPolicy = state.blendPolicy ?? project.settings.defaultBlendPolicy ?? .alphaBlend
            beginnerPreset = state.beginnerPreset ?? project.settings.defaultBeginnerPreset ?? .astroBalanced
            if let restoredCustomID = state.selectedCustomPresetID,
                appSettings.customStackPresets.contains(where: { $0.id == restoredCustomID })
            {
                selectedCustomPresetID = restoredCustomID
            } else {
                selectedCustomPresetID = nil
            }
            percentileValue = state.percentileValue ?? 0.85
            sigmaClipSigma = state.sigmaClipSigma ?? 2.5
            weightedStarBoost = state.weightedStarBoost ?? 1.3
            featherRadius = state.featherRadius ?? 0.018
            exposureCompensation = state.exposureCompensation ?? 0.35
            baseImageIndex = max(0, state.baseImageIndex)
            protectForeground = true
            showOverview = state.showOverview
            currentStep = max(0, state.currentStep)
            brushMode = state.brushMode
            brushSize = state.brushSize
            brushStrength = state.brushStrength

            let expectedMaskCount = Self.brushMaskResolution * Self.brushMaskResolution
            groundBrushMask =
                state.groundBrushMask.count == expectedMaskCount
                ? state.groundBrushMask
                : Array(repeating: 0, count: expectedMaskCount)
            clearBrushHistory()
            manualGroundPoints =
                state.manualGroundPoints.count == Self.groundPointCount
                ? state.manualGroundPoints
                : Array(repeating: 0.62, count: Self.groundPointCount)
            verticalAdjustment = state.verticalAdjustment
            showBeforeAfter = state.showBeforeAfter
            beforeAfterSplit = state.beforeAfterSplit
        } else {
            stackMode = project.settings.defaultStackMode
            groundStackMode = project.settings.defaultGroundStackMode ?? .median
            blendPolicy = project.settings.defaultBlendPolicy ?? .alphaBlend
            percentileValue = 0.85
            sigmaClipSigma = 2.5
            weightedStarBoost = 1.3
            featherRadius = 0.018
            exposureCompensation = 0.35
            selectedCustomPresetID = nil

            if appSettings.defaultPresetSource == .custom,
                let customID = appSettings.defaultCustomPresetID,
                appSettings.customStackPresets.contains(where: { $0.id == customID })
            {
                applyCustomPreset(id: customID)
            } else {
                let defaultPreset = appSettings.defaultBeginnerPreset
                beginnerPreset = defaultPreset
                applyBeginnerPreset(defaultPreset)
            }

            protectForeground = true
            showOverview = true
            showStarOverview = true
            starDetectionMaxDimension = defaultStarDetectionMaxDimension
            starTapSelectionMode = .deselect
            starTapSelectionRadius = 12
            detectedStars = []
            lastDetectedStarMaxDimension = nil
            clearStarSelectionHistory()
            selectedAssetIdentifiers = []
            groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
            clearBrushHistory()
        }

        refreshBrushOverlayImage()

        #if !os(macOS)
        if !selectedAssetIdentifiers.isEmpty {
            await loadImagesFromSavedAssets(selectedAssetIdentifiers)
            if !sourceImages.isEmpty {
                return
            }
        }
        #endif

        guard !cachedImageFileNames.isEmpty else { return }
        loadImagesFromCacheIfNeeded(cachedImageFileNames)
    }

    @MainActor
    private func persistProjectState(clampCurrentStep: Bool = true) {
        guard !isHydratingProjectState else { return }

        let savedStep: Int
        if clampCurrentStep {
            let clampedStep = min(max(currentStep, 0), maxAllowedStep)
            if currentStep != clampedStep {
                currentStep = clampedStep
            }
            savedStep = clampedStep
        } else {
            savedStep = max(0, currentStep)
        }

        let savedBaseImageIndex =
            sourceImages.isEmpty
            ? max(0, baseImageIndex)
            : min(max(baseImageIndex, 0), sourceImages.count - 1)

        var state = project.editorState
        state.hasSavedSession = true
        state.selectedAssetIdentifiers = selectedAssetIdentifiers
        state.cachedImageFileNames = cachedImageFileNames
        state.sourceImageNames = sourceImageNames
        state.detectedStars = detectedStars
        state.starDetectionSensitivity = starDetectionMaxDimension
        state.lastDetectedStarMaxDimension = lastDetectedStarMaxDimension
        state.starTapSelectionMode = starTapSelectionMode
        state.starTapSelectionRadius = starTapSelectionRadius
        state.showStarOverview = showStarOverview
        state.stackMode = stackMode
        state.groundStackMode = groundStackMode
        state.blendPolicy = blendPolicy
        state.beginnerPreset = beginnerPreset
        state.selectedCustomPresetID = selectedCustomPresetID
        state.percentileValue = percentileValue
        state.sigmaClipSigma = sigmaClipSigma
        state.weightedStarBoost = weightedStarBoost
        state.featherRadius = featherRadius
        state.exposureCompensation = exposureCompensation
        state.baseImageIndex = savedBaseImageIndex
        state.protectForeground = true
        state.showOverview = showOverview
        state.currentStep = savedStep
        state.brushMode = brushMode
        state.brushSize = brushSize
        state.brushStrength = brushStrength
        state.groundBrushMask = groundBrushMask
        state.manualGroundPoints = manualGroundPoints
        state.verticalAdjustment = verticalAdjustment
        state.showBeforeAfter = showBeforeAfter
        state.beforeAfterSplit = beforeAfterSplit

        project.editorState = state
        project.updatedAt = Date()

        if isNewProject {
            let hasLoadedImages =
                !sourceImages.isEmpty || !selectedAssetIdentifiers.isEmpty || !cachedImageFileNames.isEmpty
            syncNewProjectIfNeeded(hasLoadedImages: hasLoadedImages)
        }
    }

    private func syncNewProjectIfNeeded(hasLoadedImages: Bool) {
        guard isNewProject else { return }
        guard hasLoadedImages else { return }

        didAutoSaveNewProject = true
        onSaveNewProject?(project)
    }

    private func applyBeginnerPreset(_ preset: BeginnerPreset) {
        let recommendation = preset.recommendation
        selectedCustomPresetID = nil
        stackMode = recommendation.skyStackMode
        groundStackMode = recommendation.groundStackMode
        blendPolicy = recommendation.blendPolicy
        percentileValue = recommendation.percentile
        sigmaClipSigma = recommendation.sigmaClipSigma
        weightedStarBoost = recommendation.weightedStarBoost
        featherRadius = recommendation.featherRadius
        exposureCompensation = recommendation.exposureCompensation
    }

    private func applyCustomPreset(id: UUID) {
        guard let preset = appSettings.customStackPresets.first(where: { $0.id == id }) else { return }
        let recommendation = preset.recommendation
        selectedCustomPresetID = id
        stackMode = recommendation.skyStackMode
        groundStackMode = recommendation.groundStackMode
        blendPolicy = recommendation.blendPolicy
        percentileValue = recommendation.percentile
        sigmaClipSigma = recommendation.sigmaClipSigma
        weightedStarBoost = recommendation.weightedStarBoost
        featherRadius = recommendation.featherRadius
        exposureCompensation = recommendation.exposureCompensation
    }

    private func saveCurrentAsCustomPreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let preset = UserStackPreset(
            name: trimmed,
            recommendation: currentRecommendation
        )
        appSettings.customStackPresets.append(preset)
        selectedCustomPresetID = preset.id
        statusMessage = "\(trimmed) を保存しました。"
        persistProjectState()
    }

    #if !os(macOS)
    @MainActor
    private func loadImagesFromSavedAssets(_ localIdentifiers: [String]) async {
        guard !localIdentifiers.isEmpty else { return }

        let status = await requestReadWritePhotoPermissionIfNeeded()
        guard status == .authorized || status == .limited else {
            statusMessage = "写真アクセス権がないため、前回の画像を復元できませんでした。"
            return
        }

        isProcessing = true
        defer { isProcessing = false }

        var fetchedByID: [String: PHAsset] = [:]
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: localIdentifiers, options: nil)
        fetched.enumerateObjects { asset, _, _ in
            fetchedByID[asset.localIdentifier] = asset
        }

        var loadedImages: [UIImage] = []
        var loadedNames: [String] = []
        var loadedExifSummaries: [PhotoExifSummary] = []
        var loadedProperties: [[CFString: Any]] = []

        for identifier in localIdentifiers {
            guard let asset = fetchedByID[identifier] else { continue }
            if let payload = await loadImagePayload(from: asset) {
                loadedImages.append(payload.image)
                loadedNames.append(payload.name)
                loadedExifSummaries.append(payload.exif)
                loadedProperties.append(payload.properties)
            }
        }

        sourceImages = loadedImages
        sourceImageNames = loadedNames.isEmpty ? project.editorState.sourceImageNames : loadedNames
        sourceExifSummaries = loadedExifSummaries
        sourceImageProperties = loadedProperties
        hasAppliedSingleRotation = false

        if !sourceImages.isEmpty {
            baseImageIndex = min(max(project.editorState.baseImageIndex, 0), sourceImages.count - 1)
        }

        if sourceImages.isEmpty {
            currentStep = 0
        } else if sourceImages.count < 2 {
            currentStep = min(currentStep, 2)
        }

        statusMessage =
            sourceImages.isEmpty
            ? "前回の画像は見つかりませんでした。"
            : "前回の画像セットを復元しました（\(sourceImages.count)枚）。"
    }

    #endif

    private func cacheSelectedImageData(_ imageDataList: [Data]) -> [String] {
        let directory = projectCacheDirectoryURL()
        let fm = FileManager.default

        do {
            if fm.fileExists(atPath: directory.path) {
                let existing = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                for file in existing {
                    try? fm.removeItem(at: file)
                }
            } else {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            var fileNames: [String] = []
            for (index, data) in imageDataList.enumerated() {
                let fileName = String(format: "image_%03d.bin", index)
                let fileURL = directory.appendingPathComponent(fileName)
                try data.write(to: fileURL, options: .atomic)
                fileNames.append(fileName)
            }
            return fileNames
        } catch {
            return []
        }
    }

    private func loadImagesFromCacheIfNeeded(_ fileNames: [String]) {
        guard !fileNames.isEmpty else { return }

        let directory = projectCacheDirectoryURL()
        var loadedImages: [StackImage] = []
        var loadedNames: [String] = []
        var loadedExifSummaries: [PhotoExifSummary] = []
        var loadedProperties: [[CFString: Any]] = []

        for fileName in fileNames {
            let fileURL = directory.appendingPathComponent(fileName)
            guard let data = try? Data(contentsOf: fileURL),
                let image = StackImage(data: data)
            else {
                continue
            }

            loadedImages.append(image)
            loadedNames.append(fileName)
            loadedExifSummaries.append(
                exifSummary(from: data)
                    ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil))
            loadedProperties.append(imageProperties(from: data) ?? [:])
        }

        guard !loadedImages.isEmpty else { return }

        sourceImages = loadedImages
        sourceImageNames = loadedNames
        sourceExifSummaries = loadedExifSummaries
        sourceImageProperties = loadedProperties
        hasAppliedSingleRotation = false

        if !sourceImages.isEmpty {
            baseImageIndex = min(max(project.editorState.baseImageIndex, 0), sourceImages.count - 1)
        }

        if sourceImages.isEmpty {
            currentStep = 0
        } else if sourceImages.count < 2 {
            currentStep = min(currentStep, 2)
        }

        statusMessage = "前回の画像セットをキャッシュから復元しました（\(sourceImages.count)枚）。"
    }

    private func projectCacheDirectoryURL() -> URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return
            base
            .appendingPathComponent("ProjectImageCache", isDirectory: true)
            .appendingPathComponent(project.id.uuidString, isDirectory: true)
    }

    #if !os(macOS)
    @MainActor
    private func requestReadWritePhotoPermissionIfNeeded() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current != .notDetermined {
            return current
        }

        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func loadImagePayload(from asset: PHAsset) async -> (
        image: UIImage, name: String, exif: PhotoExifSummary, properties: [CFString: Any]
    )? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .none
            options.isNetworkAccessAllowed = true

            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                guard let data,
                    let image = UIImage(data: data)
                else {
                    continuation.resume(returning: nil)
                    return
                }

                let resources = PHAssetResource.assetResources(for: asset)
                let name =
                    resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })?.originalFilename
                    ?? resources.first?.originalFilename
                    ?? "復元画像"

                let exif =
                    exifSummary(from: data)
                    ?? PhotoExifSummary(iso: nil, exposureSeconds: nil, aperture: nil, focalLength: nil)
                let properties = imageProperties(from: data) ?? [:]
                continuation.resume(returning: (image: image, name: name, exif: exif, properties: properties))
            }
        }
    }

    #endif

    private func imageProperties(from url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return properties
    }

    private func imageProperties(from data: Data) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return properties
    }

    #if !os(macOS)
    private func resolveDisplayName(for item: PhotosPickerItem, fallbackIndex: Int) -> String {
        if let identifier = item.itemIdentifier {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
            if let asset = assets.firstObject {
                let resources = PHAssetResource.assetResources(for: asset)
                if let original = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })?
                    .originalFilename,
                    !original.isEmpty
                {
                    return original
                }

                if let anyName = resources.first?.originalFilename,
                    !anyName.isEmpty
                {
                    return anyName
                }

                if let filename = asset.value(forKey: "filename") as? String,
                    !filename.isEmpty
                {
                    return filename
                }
            }
        }

        return "元ファイル名不明_\(fallbackIndex + 1)"
    }
    #endif

    private func exifSummary(from url: URL) -> PhotoExifSummary? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return exifSummary(from: properties)
    }

    private func exifSummary(from data: Data) -> PhotoExifSummary? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return exifSummary(from: properties)
    }

    private func exportMetadataForCurrentImage() -> [CFString: Any]? {
        guard sourceImageProperties.indices.contains(baseImageIndex) else { return nil }
        var metadata = sourceImageProperties[baseImageIndex]
        // 出力画像は常に正立で書き出す。
        metadata[kCGImagePropertyOrientation] = 1
        return metadata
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
    private func stackSelectedImages() async {
        guard sourceImages.count >= 2 else {
            statusMessage = "2枚以上の写真を選んでください"
            return
        }

        isProcessing = true
        statusMessage = "解析→星位置合わせ→スタック処理中..."

        var images = sourceImages
        if images.indices.contains(baseImageIndex) {
            images.swapAt(0, baseImageIndex)
        }

        let mode = stackMode
        let groundMode = groundStackMode
        let preserveForeground = true
        let brushMask = groundBrushMask
        let selectedBlendPolicy = blendPolicy
        let selectedPercentile = percentileValue
        let selectedSigmaClip = sigmaClipSigma
        let selectedWeightedBoost = weightedStarBoost
        let selectedFeather = featherRadius
        let selectedExposure = exposureCompensation
        let selectedStars = detectedStars.filter(\.isSelected)

        let result = await Task.detached(priority: .userInitiated) {
            ImageStackProcessor.buildStackedImage(
                from: images,
                skyMode: mode,
                groundMode: groundMode,
                blendPolicy: selectedBlendPolicy,
                percentile: selectedPercentile,
                sigmaClipSigma: selectedSigmaClip,
                weightedStarBoost: selectedWeightedBoost,
                featherRadius: selectedFeather,
                exposureCompensation: selectedExposure,
                preserveForeground: preserveForeground,
                selectedDetectedStars: selectedStars,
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

    private var saveToCameraRollAction: (() -> Void)? {
        #if os(macOS)
        nil
        #else
        { Task { await saveToCameraRoll() } }
        #endif
    }

    #if !os(macOS)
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

        let metadata = exportMetadataForCurrentImage()
        guard let heifData = makeImageData(from: image, format: .heif, metadata: metadata) else {
            statusMessage = "保存用HEIFデータの生成に失敗しました"
            return
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("StarStacker_Save_\(Self.timestampString()).heic")
        do {
            try heifData.write(to: tempURL, options: .atomic)
        } catch {
            statusMessage = "一時ファイルの書き込みに失敗しました"
            return
        }

        let success = await saveImageFileToPhotoLibrary(tempURL)
        statusMessage =
            success
            ? "カメラロールに保存しました"
            : "保存に失敗しました"
    }
    #endif

    private func exportCurrentImage(as format: ExportFormat) {
        guard let image = stackedImage else {
            statusMessage = "書き出す画像がありません"
            return
        }

        let metadata = exportMetadataForCurrentImage()
        let fileData = makeImageData(from: image, format: format, metadata: metadata)

        guard let fileData else {
            #if os(macOS)
            showFileError("\(format.displayName)書き出しに失敗しました")
            #else
            statusMessage = "\(format.displayName)書き出しに失敗しました"
            #endif
            return
        }

        let fileName = "StarStacker_\(Self.timestampString()).\(format.fileExtension)"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.allowedContentTypes = [format.contentType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try fileData.write(to: url, options: .atomic)
            statusMessage = "\(format.displayName)を書き出しました。"
        } catch {
            showFileError("ファイル書き込みに失敗しました: \(error.localizedDescription)")
        }
        #else
        let exportURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        do {
            try fileData.write(to: exportURL, options: .atomic)
            shareItem = ExportShareItem(url: exportURL)
            statusMessage = "\(format.displayName)を書き出しました。共有先を選んでください。"
        } catch {
            statusMessage = "ファイル書き込みに失敗しました"
        }
        #endif
    }

    private func makeImageData(from image: StackImage, format: ExportFormat, metadata: [CFString: Any]?) -> Data? {
        #if os(macOS)
        let cgImage: CGImage
        if image.orientation == .up {
            cgImage = image.cgImage
        } else {
            let oriented = image.normalizedCIImage
            guard let rendered = CIContext().createCGImage(oriented, from: oriented.extent) else { return nil }
            cgImage = rendered
        }
        #else
        guard let cgImage = image.cgImage else { return nil }
        #endif
        switch format {
        case .jpeg:
            return encodeImage(cgImage, utType: format.contentType, quality: 0.95, metadata: metadata)
        case .heif:
            return encodeImage(cgImage, utType: format.contentType, quality: 0.92, metadata: metadata)
        case .tiff:
            return encodeImage(cgImage, utType: format.contentType, quality: nil, metadata: metadata)
        case .psd:
            return PSDExporter.makeFlattenedPSDData(from: cgImage)
        }
    }

    private func encodeImage(_ cgImage: CGImage, utType: UTType, quality: CGFloat?, metadata: [CFString: Any]?) -> Data?
    {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, utType.identifier as CFString, 1, nil)
        else {
            return nil
        }

        var options = metadata ?? [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        options[kCGImagePropertyOrientation] = 1

        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    #if !os(macOS)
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

    private func saveImageFileToPhotoLibrary(_ fileURL: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
    #endif

    private static func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    private func rotateImagesClockwise() {
        guard !sourceImages.isEmpty || stackedImage != nil else { return }
        guard !isProcessing else { return }

        let shouldRotateBack = hasAppliedSingleRotation

        var didRotateAnyImage = false

        if !sourceImages.isEmpty {
            for index in sourceImages.indices {
                sourceImages[index] = autoreleasepool {
                    shouldRotateBack
                        ? Self.rotatedCounterClockwise(sourceImages[index])
                        : Self.rotatedClockwise(sourceImages[index])
                }
                didRotateAnyImage = true
            }

            if didRotateAnyImage {
                // 星検出stepのoverviewを維持するため、検出座標も同方向へ回転する。
                detectedStars =
                    shouldRotateBack
                    ? Self.rotatedDetectedStarsCounterClockwise(detectedStars)
                    : Self.rotatedDetectedStarsClockwise(detectedStars)
                clearStarSelectionHistory()
                manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
                verticalAdjustment = 0

                // 回転時もoverviewが消えないようにブラシマスクを画像と同方向へ回す。
                groundBrushMask =
                    shouldRotateBack
                    ? Self.rotatedBrushMaskCounterClockwise(groundBrushMask, resolution: Self.brushMaskResolution)
                    : Self.rotatedBrushMaskClockwise(groundBrushMask, resolution: Self.brushMaskResolution)
                clearBrushHistory()
                refreshBrushOverlayImage()
            }
        }

        if let stackedImage {
            self.stackedImage = autoreleasepool {
                shouldRotateBack
                    ? Self.rotatedCounterClockwise(stackedImage)
                    : Self.rotatedClockwise(stackedImage)
            }
            didRotateAnyImage = true
        }

        if didRotateAnyImage {
            hasAppliedSingleRotation.toggle()
            resetPreviewZoom()
            statusMessage =
                shouldRotateBack
                ? "画像の角度を元に戻しました。"
                : "全画像を90度回転しました。"
            persistProjectState(clampCurrentStep: false)
        } else {
            statusMessage = "回転対象がありません。"
        }
    }

    private static func rotatedClockwise(_ image: StackImage) -> StackImage {
        #if os(macOS)
        return image.rotated(clockwise: true)
        #else
        if let cgImage = image.cgImage {
            switch image.imageOrientation {
            case .up, .right, .down, .left:
                return UIImage(
                    cgImage: cgImage,
                    scale: image.scale,
                    orientation: rotatedClockwiseOrientation(image.imageOrientation)
                )
            default:
                break
            }
        }

        let targetSize = CGSize(width: image.size.height, height: image.size.width)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: targetSize.width / 2, y: targetSize.height / 2)
            cg.rotate(by: .pi / 2)
            image.draw(
                in: CGRect(
                    x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width,
                    height: image.size.height))
        }
        #endif
    }

    private static func rotatedCounterClockwise(_ image: StackImage) -> StackImage {
        #if os(macOS)
        return image.rotated(clockwise: false)
        #else
        if let cgImage = image.cgImage {
            switch image.imageOrientation {
            case .up, .right, .down, .left:
                return UIImage(
                    cgImage: cgImage,
                    scale: image.scale,
                    orientation: rotatedCounterClockwiseOrientation(image.imageOrientation)
                )
            default:
                break
            }
        }

        let targetSize = CGSize(width: image.size.height, height: image.size.width)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: targetSize.width / 2, y: targetSize.height / 2)
            cg.rotate(by: -.pi / 2)
            image.draw(
                in: CGRect(
                    x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width,
                    height: image.size.height))
        }
        #endif
    }

    #if !os(macOS)
    private static func rotatedClockwiseOrientation(_ orientation: UIImage.Orientation) -> UIImage.Orientation {
        switch orientation {
        case .up:
            return .right
        case .right:
            return .down
        case .down:
            return .left
        case .left:
            return .up
        default:
            return .right
        }
    }

    private static func rotatedCounterClockwiseOrientation(_ orientation: UIImage.Orientation) -> UIImage.Orientation {
        switch orientation {
        case .up:
            return .left
        case .left:
            return .down
        case .down:
            return .right
        case .right:
            return .up
        default:
            return .left
        }
    }

    #endif

    private static func rotatedBrushMaskClockwise(_ mask: [UInt8], resolution: Int) -> [UInt8] {
        guard resolution > 0, mask.count == resolution * resolution else { return mask }
        var out = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<resolution {
            for x in 0..<resolution {
                let src = y * resolution + x
                let nx = resolution - 1 - y
                let ny = x
                out[ny * resolution + nx] = mask[src]
            }
        }
        return out
    }

    private static func rotatedBrushMaskCounterClockwise(_ mask: [UInt8], resolution: Int) -> [UInt8] {
        guard resolution > 0, mask.count == resolution * resolution else { return mask }
        var out = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<resolution {
            for x in 0..<resolution {
                let src = y * resolution + x
                let nx = y
                let ny = resolution - 1 - x
                out[ny * resolution + nx] = mask[src]
            }
        }
        return out
    }

    private static func rotatedDetectedStarsClockwise(_ stars: [DetectedStarState]) -> [DetectedStarState] {
        stars.map { star in
            var rotated = star
            rotated.x = min(max(1 - star.y, 0), 1)
            rotated.y = min(max(star.x, 0), 1)
            return rotated
        }
    }

    private static func rotatedDetectedStarsCounterClockwise(_ stars: [DetectedStarState]) -> [DetectedStarState] {
        stars.map { star in
            var rotated = star
            rotated.x = min(max(star.y, 0), 1)
            rotated.y = min(max(1 - star.x, 0), 1)
            return rotated
        }
    }

    private func handleClose() {
        persistProjectState()

        if isNewProject, didAutoSaveNewProject {
            onSaveNewProject?(project)
        }

        project.updatedAt = Date()
        dismiss()
    }
}

#Preview {
    ContentView(
        project: .constant(StackProject.makeDefault(name: "Preview Project")),
        appSettings: .constant(AppSettings()),
        isNewProject: false,
        onSaveNewProject: nil
    )
}
