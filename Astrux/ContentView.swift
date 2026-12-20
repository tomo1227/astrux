//
//  ContentView.swift
//  Astrux
//
//  Created by Tomoki Ota on 2026/06/06.
//

import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import os

#if os(macOS)
import AppKit
#else
import PhotosUI
import Photos
import UIKit
#endif

struct ContentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var project: StackProject
    @Binding var appSettings: AppSettings
    let isNewProject: Bool
    let onSaveNewProject: ((StackProject) -> Void)?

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

    private func cancelProcessing() {
        guard canCancelProcessing, !isCancellingProcessing else { return }
        isCancellingProcessing = true
        processingTask?.cancel()
    }

    private struct StarSelectionSnapshot {
        let stars: [DetectedStarState]
        let detectedMaxDimension: Double?
    }

    private struct SharpeningHandoff {
        let method: SharpeningMethod
        let input: StackImage
        let remaining: [SharpeningMethod]
    }

    nonisolated private static let groundPointCount = 9
    // Internal mask resolution only. Preview size is determined by the image view layout.
    nonisolated private static let brushMaskResolution = 384
    nonisolated private static let brushOverlayRefreshInterval: TimeInterval = 0.05
    nonisolated private static let brushHistoryLimit = 24
    nonisolated private static let stepBlockMaxHeight: CGFloat = 320

    #if os(macOS)
    @State private var showingFileImporter = false
    #else
    @State private var selectedItems: [PhotosPickerItem] = []
    #endif
    @State private var showingFileError = false
    @State private var fileErrorMessage = ""
    @State private var selectedAssetIdentifiers: [String] = []
    @State private var cachedImageFileNames: [String] = []
    @State private var stackedImageFileName: String?
    // The orientation delta from the persisted stack, not from the source photos.
    @State private var stackedImageRotation: Bool?
    @State private var sourceImages: [StackImage] = []
    @State private var sourceImageNames: [String] = []
    @State private var sourceExifSummaries: [PhotoExifSummary] = []
    @State private var sourceImageProperties: [[CFString: Any]] = []
    @State private var stackedImage: StackImage?
    @State private var linearStackImage: LinearStackImage?
    @State private var linearImagePersisted = false
    @State private var persistedLinearOrientation: CGImagePropertyOrientation = .up
    @State private var stretchPreviewImage: StackImage?
    @State private var stretchedImage: StackImage?
    @State private var stretchMethod: StretchMethod = .mtf
    @State private var stretchParameters = StretchParameters()
    @State private var hasAppliedStretch = false
    @State private var pixelMathMode = false
    @State private var pixelMathSettings = PixelMathSettings()
    @State private var appliedPixelMath: AppliedPixelMath?
    @State private var displayAutoStretch = true
    @State private var displayStretchPreview: StackImage?
    @State private var stretchPreviewTask: Task<Void, Never>?
    @State private var projectStatePersistenceTask: Task<Void, Never>?
    @State private var correctedImage: StackImage?
    @State private var correctedImageFileName: String?
    @State private var correctionMethods: [SharpeningMethod] = []
    @State private var savedCorrection: ProjectEditorState.SavedSharpening?
    @State private var denoisedImage: StackImage?
    @State private var denoisingMethods: [SharpeningMethod] = []
    @State private var savedDenoising: ProjectEditorState.SavedSharpening?
    @State private var sharpenedImage: StackImage?
    @State private var sharpeningMethods: [SharpeningMethod] = []
    @State private var starProtection = StarProtection()
    @State private var savedSharpening: ProjectEditorState.SavedSharpening?
    @State private var sharpeningHandoff: SharpeningHandoff?
    @State private var isSharpening = false
    @State private var showingSharpeningError = false
    @State private var sharpeningErrorMessage = ""
    @State private var stackErrorTitle = "スタックに失敗しました"
    @State private var stackErrorMessage: String?

    @State private var isProcessing = false
    @State private var processingTask: Task<Void, Never>?
    @State private var canCancelProcessing = false
    @State private var isCancellingProcessing = false
    @State private var isImportingImages = false
    @State private var stackProgress: ImageStackProcessor.Progress?
    @State private var correctionProgress: Double?
    @State private var isExporting = false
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
    @State private var manualTopic: ManualTopic?
    @State private var isDetectingStars = false
    @State private var starDetectionMaxDimension = 1536.0
    @State private var starDetectionPercentage: Double?
    @State private var starTapSelectionMode: StarTapSelectionMode = .deselect
    @State private var starTapSelectionRadius = ProjectEditorState.defaultStarTapSelectionRadius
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
    @State private var brushOverlayRefreshTask: Task<Void, Never>?
    @State private var brushUndoHistory: [[UInt8]] = []
    @State private var brushRedoHistory: [[UInt8]] = []
    @State private var brushStrokeStarted = false
    @State private var strokeStartMask: [UInt8]?
    @State private var previousBrushLocation: CGPoint?
    @State private var isDetectingGround = false
    @State private var groundDetectionModel = GroundDetectionModel.defaultModel
    @State private var sam3InputResolution = SAM3InputResolution.defaultResolution
    @State private var groundDetectionMessage: String?

    @State private var manualGroundPoints = Array(repeating: 0.62, count: groundPointCount)

    @State private var verticalAdjustment = 0.00

    @State private var showBeforeAfter = true
    @State private var comparisonMode: PreviewComparisonMode = .color
    @State private var isShowingLuminanceHistogram = false
    @State private var subtractionCache = ImageComparisonCache<CGImage>()
    @State private var histogramCache = ImageComparisonCache<LuminanceHistogram.Distribution>()
    @State private var beforeAfterSplit = 0.5

    #if !os(macOS)
    @State private var shareItem: ExportShareItem?
    @State private var isStepPanelSwipeArmed = false
    @State private var stepPanelSwipeHintID: UUID?
    #endif
    @State private var lastBrushOverlayRefresh = Date.distantPast
    @State private var isStepPanelCollapsed = false
    @State private var didRestoreProjectState = false
    @State private var isHydratingProjectState = false
    @State private var didAutoSaveNewProject = false
    @State private var hasAppliedSingleRotation = false
    @State private var previewBaseScale: CGFloat = 1
    @State private var previewBaseOffset: CGSize = .zero
    @State private var previewCanvasSize: CGSize = .zero
    @State private var previewPinchStartScale: CGFloat = 1
    @State private var previewPinchStartOffset: CGSize = .zero
    @State private var previewPinchStartAnchor: CGPoint = .zero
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
    @GestureState private var previewPinchAnchor = CGPoint(x: 0.5, y: 0.5)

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
        if (0...3).contains(currentStep), displayAutoStretch, let displayStretchPreview {
            return displayStretchPreview
        }
        if currentStep == 4 {
            return stackedImage ?? baseImage
        }
        if currentStep == 5 {
            return stretchPreviewImage ?? stretchedImage ?? stackedImage ?? baseImage
        }
        if currentStep == 6 {
            return correctedImage ?? stretchedImage ?? stackedImage
        }
        if currentStep == 7 {
            return denoisedImage ?? correctedImage ?? stretchedImage ?? stackedImage
        }
        if currentStep == 8 {
            return sharpenedImage ?? denoisedImage ?? correctedImage ?? stretchedImage ?? stackedImage
        }
        if currentStep == 9 {
            return exportImage
        }
        return Self.previewImage(
            forStep: currentStep, base: baseImage, stacked: stackedImage,
            corrected: correctedImage, denoised: denoisedImage, sharpened: sharpenedImage)
    }

    static func previewImage(
        forStep step: Int, base: StackImage?, stacked: StackImage?,
        corrected: StackImage?, denoised: StackImage?, sharpened: StackImage?
    ) -> StackImage? {
        if step >= 8, let sharpened { return sharpened }
        if step >= 7, let denoised { return denoised }
        if step >= 6, let corrected { return corrected }
        if (0...3).contains(step) { return base }
        return stacked ?? base
    }

    private var exportImage: StackImage? {
        sharpenedImage ?? denoisedImage ?? correctedImage ?? stretchedImage ?? stackedImage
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

    private var isPortraitStepPanelSwipeArmed: Bool {
        #if os(macOS)
        false
        #else
        hideNonPreviewContent && isStepPanelSwipeArmed
        #endif
    }

    private var maxAllowedStep: Int {
        if sourceImages.isEmpty { return 0 }
        if sourceImages.count == 1 { return 2 }
        return 9
    }

    private var selectedDetectedStarCount: Int {
        detectedStars.filter(\.isSelected).count
    }

    private var defaultStarDetectionMaxDimension: Double {
        min(max(appSettings.defaultStarDetectionMaxDimension, 512), 4096)
    }

    private var baseImagePixelSize: CGSize? {
        guard let baseImage, let image = ImageStackProcessor.normalizedCIImage(from: baseImage) else { return nil }
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        return extent.size
    }

    private func starDetectionPercentage(for dimension: Double) -> Double {
        guard let size = baseImagePixelSize else { return 100 }
        return StarDetectProcessor.percentage(
            forMaxDimension: dimension, imageLongSide: Int(max(size.width, size.height)))
    }

    private var defaultStarDetectionPercentage: Double {
        #if os(macOS)
        70
        #else
        starDetectionPercentage(for: defaultStarDetectionMaxDimension)
        #endif
    }

    private var currentStarDetectionPercentage: Double {
        #if os(macOS)
        min(max(starDetectionPercentage ?? defaultStarDetectionPercentage, 1), 100).rounded()
        #else
        min(max(starDetectionPercentage ?? starDetectionPercentage(for: starDetectionMaxDimension), 1), 100).rounded()
        #endif
    }

    private var defaultCustomStackPreset: UserStackPreset? {
        guard appSettings.defaultPresetSource == .custom else { return nil }
        return appSettings.customStackPresets.first { $0.id == appSettings.defaultCustomPresetID }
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
        currentStep == 1 && showStarOverview && baseImage != nil
    }

    private var beforeComparisonImage: StackImage? {
        guard showBeforeAfter else { return nil }
        if currentStep == 5, stretchPreviewImage != nil || stretchedImage != nil {
            return stackedImage
        }
        if currentStep == 6 { return correctedImage == nil ? nil : stretchedImage ?? stackedImage }
        if currentStep == 7 {
            return denoisedImage == nil ? nil : correctedImage ?? stretchedImage ?? stackedImage
        }
        if currentStep == 8 {
            return sharpenedImage == nil ? nil : denoisedImage ?? correctedImage ?? stretchedImage ?? stackedImage
        }
        guard currentStep == 4 || currentStep == 9, stackedImage != nil else { return nil }
        return baseImage
    }

    private var canShowBeforeAfterPreview: Bool {
        beforeComparisonImage != nil
    }

    private var canOpenStep2OrLater: Bool {
        !sourceImages.isEmpty
    }

    private func isStepLocked(_ index: Int) -> Bool {
        if index == 0 { return false }
        if sourceImages.isEmpty { return true }
        if sourceImages.count < 2 && index >= 4 { return true }
        return false
    }

    // private var stepScrollBottomInset: CGFloat {
    //     148
    // }

    private var effectivePreviewScale: CGFloat {
        clampedPreviewScale(previewBaseScale * previewPinchScale)
    }

    private var effectivePreviewOffset: CGSize {
        guard previewPinchScale != 1,
            previewCanvasSize.width > 0,
            previewCanvasSize.height > 0
        else {
            return previewBaseOffset
        }

        let offset = PhotoPreviewZoom.offsetAfterPinch(
            startingOffset: previewBaseOffset,
            startScale: previewBaseScale,
            endScale: effectivePreviewScale,
            normalizedAnchor: previewPinchAnchor,
            canvasSize: previewCanvasSize
        )
        return clampedPreviewOffset(offset, in: previewCanvasSize, scale: effectivePreviewScale)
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
        case 3: return "星像保護"
        case 4: return "スタック"
        case 5: return "Stretch"
        case 6: return "補正・復元"
        case 7: return "ノイズ除去"
        case 8: return "鮮鋭化"
        case 9: return "画像の保存"
        default: return ""
        }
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
        .sheet(item: $manualTopic) { topic in
            ManualView(initialTopic: topic)
        }
        .sheet(isPresented: $isShowingLuminanceHistogram) {
            if let before = beforeComparisonImage, let after = previewImageForDisplay {
                LuminanceHistogramView(before: before, after: after, cache: histogramCache)
                    .id(ImageComparisonKey(before: before, after: after))
            } else {
                ContentUnavailableView("比較できる画像がありません", systemImage: "chart.bar.xaxis")
            }
        }
        .alert("画像処理に失敗しました", isPresented: $showingSharpeningError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sharpeningErrorMessage)
        }
        .alert(
            stackErrorTitle,
            isPresented: Binding(
                get: { stackErrorMessage != nil },
                set: { if !$0 { stackErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(stackErrorMessage ?? "")
        }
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
        #else
        .sheet(item: $shareItem) { item in
            ActivityView(activityItems: [item.url])
        }
        #endif
        .alert("ファイル操作に失敗しました", isPresented: $showingFileError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(fileErrorMessage)
        }
        .onDisappear { persistProjectState() }
    }

    private func withCoreObservers<Content: View>(_ view: Content) -> some View {
        view
            .onAppear {
                Task {
                    await restoreProjectStateIfNeeded()
                    await refreshDisplayStretchPreview()
                }
            }
            #if !os(macOS)
        .onChange(of: selectedItems) { _, items in
            Task { await loadSelectedImages(items) }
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
            .onChange(of: currentStep) { previousStep, newStep in
                let clampedStep = min(newStep, maxAllowedStep)
                if clampedStep != newStep {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        currentStep = clampedStep
                    }
                }

                if clampedStep != previousStep {
                    resetPreviewZoom()
                }

                if currentStep == 2, !showOverview {
                    showOverview = true
                }
                if (0...3).contains(clampedStep), displayAutoStretch {
                    Task { await refreshDisplayStretchPreview() }
                } else if clampedStep == 4, linearStackImage != nil {
                    scheduleStretchPreview()
                }
                persistProjectState()
            }
            .onChange(of: sharpeningMethods) {
                persistProjectState()
            }
            .onChange(of: correctionMethods) {
                persistProjectState()
            }
            .onChange(of: denoisingMethods) {
                persistProjectState()
            }
            .onChange(of: starProtection) { persistProjectState() }
            .onChange(of: baseImageIndex) { _, _ in
                persistProjectState()
                resetPreviewZoom()
                if displayAutoStretch {
                    displayStretchPreview = nil
                    Task { await refreshDisplayStretchPreview() }
                }
            }
            .onChange(of: sourceImageNames) { _, _ in
                if displayAutoStretch {
                    displayStretchPreview = nil
                    Task { await refreshDisplayStretchPreview() }
                }
            }
            .onChange(of: displayAutoStretch) { _, enabled in
                persistProjectState()
                if enabled {
                    Task { await refreshDisplayStretchPreview() }
                } else {
                    displayStretchPreview = nil
                }
            }
            .onChange(of: stretchMethod) { _, _ in
                guard !isHydratingProjectState else { return }
                hasAppliedStretch = false
                stretchedImage = nil
                invalidateStretchOutputs()
                persistProjectState()
                scheduleStretchPreview()
            }
            .onChange(of: stretchParameters) { _, _ in
                guard !isHydratingProjectState else { return }
                hasAppliedStretch = false
                stretchedImage = nil
                invalidateStretchOutputs()
                persistProjectState()
                scheduleStretchPreview()
            }
            .onChange(of: pixelMathSettings) { _, _ in
                guard !isHydratingProjectState else { return }
                persistProjectState()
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
            .onChange(of: groundDetectionModel) { _, _ in
                groundDetectionMessage = nil
                persistProjectState()
            }
            .onChange(of: sam3InputResolution) { _, _ in
                groundDetectionMessage = nil
                persistProjectState()
            }
            .onChange(of: brushMode) { _, _ in persistProjectState() }
            .onChange(of: brushSize) { _, _ in
                scheduleProjectStatePersistence()
                guard canShowBrushEditingOverlay, showOverview else { return }
                showGroundBrushSizePreview()
            }
            .onChange(of: brushStrength) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: showStarOverview) { _, _ in persistProjectState() }
            .onChange(of: starDetectionMaxDimension) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: starDetectionPercentage) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: starTapSelectionMode) { _, _ in persistProjectState() }
            .onChange(of: starTapSelectionRadius) { _, _ in
                scheduleProjectStatePersistence()
                guard canShowStarOverviewOverlay else { return }
                showStarSelectionRadiusPreview()
            }
            .onChange(of: percentileValue) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: sigmaClipSigma) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: weightedStarBoost) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: featherRadius) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: exposureCompensation) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: verticalAdjustment) { _, _ in scheduleProjectStatePersistence() }
            .onChange(of: showBeforeAfter) { _, _ in persistProjectState() }
            .task(id: beforeAfterSplit) {
                await persistComparisonSplitAfterPause()
            }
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

                if canShowBeforeAfterPreview {
                    ToolbarItem(placement: editorActionPlacement) {
                        Menu("比較表示", systemImage: "circle.lefthalf.filled") {
                            Picker("比較表示", selection: $comparisonMode) {
                                Text("カラー").tag(PreviewComparisonMode.color)
                                Text("白黒").tag(PreviewComparisonMode.monochrome)
                                Text("減算（After − Before）").tag(PreviewComparisonMode.subtraction)
                            }
                            Button("輝度ヒストグラム", systemImage: "chart.bar.xaxis") {
                                isShowingLuminanceHistogram = true
                            }
                        }
                    }
                }

                if (0...3).contains(currentStep), baseImage != nil {
                    ToolbarItem(placement: editorActionPlacement) {
                        Toggle("表示用AutoStretch", systemImage: "wand.and.stars", isOn: $displayAutoStretch)
                            .toggleStyle(.button)
                            .labelStyle(.iconOnly)
                            .help("プレビュー表示だけを明るくします。元画像・スタック結果は変更しません。")
                    }
                }

                ToolbarItem(placement: editorActionPlacement) {
                    Button("この工程のマニュアル", systemImage: "book") {
                        manualTopic = ManualTopic(rawValue: currentStep)
                    }
                    .labelStyle(.iconOnly)
                    .help("この工程のマニュアル")
                }

                ToolbarItem(placement: editorActionPlacement) {
                    Button {
                        rotateImagesClockwise()
                    } label: {
                        Label("横向き", systemImage: "rotate.right")
                    }
                    .disabled((sourceImages.isEmpty && stackedImage == nil) || isProcessing)
                }
            }
    }

    private var editorActionPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }

    private var editorScaffold: some View {
        #if os(macOS)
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
        .padding()
        .safeAreaBar(edge: .bottom, spacing: 0) {
            stepBottomBar
        }
        #else
        GeometryReader { proxy in
            editorMainContent(for: proxy)
        }
        .overlay(alignment: .bottom) {
            stepFloatingLayer
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
        .overlay(alignment: .bottom) {
            if let hintID = stepPanelSwipeHintID, hideNonPreviewContent, isStepPanelCollapsed {
                Text(stepPanelSwipeHint)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    .padding()
                    .allowsHitTesting(false)
                    .task(id: hintID) {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        stepPanelSwipeHintID = nil
                    }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !isStepPanelCollapsed {
                stepBottomBar
            }
        }
        .onChange(of: hideNonPreviewContent) {
            isStepPanelSwipeArmed = false
            stepPanelSwipeHintID = nil
        }
        #endif
    }

    #if !os(macOS)
    private var stepPanelSwipeHint: String {
        String(localized: "工程パネルを表示するには、画像をタップしてから上にスワイプしてください。")
    }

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

    private var stepFloatingLayer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Step \(currentStep + 1) / \(ManualTopic.editorSteps.count)")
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
        .opacity(isStepPanelCollapsed ? 0 : 1)
        .allowsHitTesting(!isStepPanelCollapsed)
        .accessibilityHidden(isStepPanelCollapsed)
    }
    #endif

    private var stepBottomBar: some View {
        #if os(macOS)
        stepButtons
        #else
        ViewThatFits(in: .horizontal) {
            stepButtons.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) {
                stepButtons
            }
            .scrollIndicators(.hidden)
        }
        #endif
    }

    private var stepButtons: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(ManualTopic.editorSteps) { item in
                    let isSelected = currentStep == item.rawValue

                    Group {
                        if isSelected {
                            stepButton(for: item)
                                .buttonStyle(.glassProminent)
                                .tint(.accentColor)
                        } else {
                            stepButton(for: item)
                                .buttonStyle(.glass)
                        }
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .disabled(isStepLocked(item.rawValue) || isProcessing)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func stepButton(for item: ManualTopic) -> some View {
        Button {
            currentStep = item.rawValue
        } label: {
            Label(item.title, systemImage: item.systemImage)
                .prominentButtonForeground(isProminent: currentStep == item.rawValue)
                .fontWeight(currentStep == item.rawValue ? .semibold : .regular)
                #if os(macOS)
            .frame(maxWidth: .infinity)
                #else
            .labelStyle(.iconOnly)
            .frame(width: 24, height: 24)
                #endif
        }
        #if os(macOS)
        .buttonBorderShape(.capsule)
        #else
        .buttonBorderShape(.circle)
        #endif
    }

    @ViewBuilder
    private var previewArea: some View {
        if let image = previewImageForDisplay {
            previewWithInteraction(image)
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

    private func previewWithInteraction(_ image: StackImage) -> some View {
        EditorPreview(
            image: image,
            comparisonImage: beforeComparisonImage,
            comparisonMode: comparisonMode,
            subtractionCache: subtractionCache,
            isComparisonDragEnabled: !isPortraitStepPanelSwipeArmed,
            scale: effectivePreviewScale,
            offset: effectivePreviewOffset,
            overlay: previewOverlayContent,
            split: $beforeAfterSplit
        )
        .overlay {
            previewProcessingOverlay
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            previewCanvasSize = size
        }
        .overlay {
            #if os(macOS)
            macPreviewInteraction
            #else
            if canUseTwoFingerPanOverlay {
                TwoFingerPanOverlay(
                    onPan: { translation, canvasSize, phase in
                        handleTwoFingerPan(translation: translation, canvasSize: canvasSize, phase: phase)
                    },
                    onPinch: { scale, anchor, canvasSize, phase in
                        handleTwoFingerPinch(
                            scale: scale,
                            anchor: anchor,
                            canvasSize: canvasSize,
                            phase: phase
                        )
                    },
                    onSingleFingerDrag: singleFingerDragHandler(),
                    onSingleFingerDragEnd: {
                        if canShowBrushEditingOverlay {
                            finishBrushStroke()
                            return
                        }
                        if canShowStarOverviewOverlay {
                            finishStarSelectionStroke()
                        }
                    },
                    onSingleFingerTap: { location, canvasSize in
                        if hideNonPreviewContent, isStepPanelCollapsed, effectivePreviewScale <= 1.01 {
                            stepPanelSwipeHintID = nil
                            isStepPanelSwipeArmed.toggle()
                        }
                        guard canShowStarOverviewOverlay else { return }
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
        #if os(macOS)
        .background {
            MacPreviewInput(
                canPan: effectivePreviewScale > 1.01,
                canReset: previewBaseScale != 1 || previewBaseOffset != .zero,
                onPan: { delta in
                    let offset = CGSize(
                        width: previewBaseOffset.width + delta.width,
                        height: previewBaseOffset.height + delta.height)
                    previewBaseOffset = clampedPreviewOffset(
                        offset, in: previewCanvasSize, scale: effectivePreviewScale)
                    previewPanStartOffset = previewBaseOffset
                },
                onReset: { resetPreviewZoom() },
                onStep: { direction in
                    guard
                        let nextStep = Self.keyboardStep(
                            from: currentStep, direction: direction, maximum: maxAllowedStep,
                            isProcessing: isProcessing),
                        !isStepLocked(nextStep)
                    else { return false }
                    currentStep = nextStep
                    return true
                },
                onPhoto: { direction in
                    guard currentStep == 0, !isProcessing,
                        sourceImages.indices.contains(baseImageIndex + direction)
                    else { return false }
                    moveBaseIndex(by: direction)
                    return true
                },
                onToggleOverview: (currentStep == 1 || currentStep == 2)
                    ? {
                        if currentStep == 1 {
                            showStarOverview.toggle()
                        } else if currentStep == 2 {
                            showOverview.toggle()
                        }
                    } : nil,
                onHistory: { isRedo in
                    switch currentStep {
                    case 1:
                        guard !(isRedo ? starSelectionRedoHistory : starSelectionUndoHistory).isEmpty else {
                            return false
                        }
                        if isRedo { redoStarSelection() } else { undoStarSelection() }
                    case 2:
                        guard !(isRedo ? brushRedoHistory : brushUndoHistory).isEmpty else { return false }
                        if isRedo { redoBrushMask() } else { undoBrushMask() }
                    default:
                        return false
                    }
                    return true
                }
            )
        }
        .simultaneousGesture(previewZoomGesture)
        #else
        .simultaneousGesture(previewSwipeGesture)
        .simultaneousGesture(previewStepPanelGesture)
        #endif
    }

    #if os(macOS)
    static func keyboardStep(from current: Int, direction: Int, maximum: Int, isProcessing: Bool) -> Int? {
        guard !isProcessing, direction == -1 || direction == 1 else { return nil }
        let next = current + direction
        guard next >= 0, next <= maximum, ManualTopic.editorSteps.contains(where: { $0.rawValue == next }) else {
            return nil
        }
        return next
    }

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
        if isProcessing || isDetectingStars || isDetectingGround {
            VStack(spacing: 8) {
                if let stackProgress {
                    switch stackProgress {
                    case .aligning(let fraction):
                        ProgressView(value: fraction) {
                            Text("位置合わせ中…")
                        } currentValueLabel: {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                        }
                        .frame(width: 150)
                    case .combining(let fraction, let skyFrameCount):
                        ProgressView(value: fraction) {
                            Text("合成中…")
                        } currentValueLabel: {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                        }
                        .frame(width: 150)
                        Text("合成対象の空の写真: \(skyFrameCount)枚")
                            .foregroundStyle(.secondary)
                    case .saving:
                        ProgressView("スタック結果を保存中…")
                    }
                } else if let progress = correctionProgress {
                    ProgressView(value: progress) {
                        if progress >= 0.95 {
                            Text("補正結果を保存中…")
                        } else {
                            Text("補正・復元中…")
                        }
                    } currentValueLabel: {
                        Text(progress, format: .percent.precision(.fractionLength(0)))
                    }
                    .frame(width: 150)
                    .font(.caption)
                } else {
                    ProgressView()
                        .progressViewStyle(.circular)
                    Text(processingOverlayTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            .allowsHitTesting(false)
        }
    }

    private var processingOverlayTitle: LocalizedStringKey {
        if isExporting { return "画像を書き出し中..." }
        if isSharpening { return "画像処理中..." }
        if isImportingImages { return "画像を読み込み中..." }
        if isProcessing, isHydratingProjectState { return "画像を復元中..." }
        if isDetectingGround { return "地上を検出中…" }
        return isProcessing ? "スタック処理中..." : "星を検出中..."
    }

    private func singleFingerDragHandler() -> ((CGPoint, CGSize) -> Void)? {
        if canShowBeforeAfterPreview {
            guard comparisonMode != .subtraction else { return nil }
            return { location, canvasSize in
                guard !isPortraitStepPanelSwipeArmed else { return }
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

        if canShowStarOverviewOverlay {
            return { location, size in
                applyStarSelectionBrush(at: location, canvasSize: size)
            }
        }

        return nil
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
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                applyStarSelectionBrush(at: value.location, canvasSize: proxy.size)
                            }
                            .onEnded { value in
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

    #if !os(macOS)
    private var previewStepPanelGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard effectivePreviewScale <= 1.01 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dy) > abs(dx), abs(dy) > 70 else { return }

                let shouldCollapse = dy > 0
                guard shouldCollapse != isStepPanelCollapsed else { return }
                if !shouldCollapse, hideNonPreviewContent, !isStepPanelSwipeArmed {
                    if stepPanelSwipeHintID == nil {
                        AccessibilityNotification.Announcement(stepPanelSwipeHint).post()
                    }
                    stepPanelSwipeHintID = UUID()
                    return
                }

                isStepPanelSwipeArmed = false
                stepPanelSwipeHintID = nil
                withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9)) {
                    isStepPanelCollapsed = shouldCollapse
                }
            }
    }
    #endif

    private var previewZoomGesture: some Gesture {
        MagnifyGesture()
            .updating($previewPinchScale) { value, state, _ in
                state = value.magnification
            }
            .updating($previewPinchAnchor) { value, state, _ in
                state = CGPoint(x: value.startAnchor.x, y: value.startAnchor.y)
            }
            .onEnded { value in
                let newScale = clampedPreviewScale(previewBaseScale * value.magnification)
                let offset = PhotoPreviewZoom.offsetAfterPinch(
                    startingOffset: previewBaseOffset,
                    startScale: previewBaseScale,
                    endScale: newScale,
                    normalizedAnchor: CGPoint(x: value.startAnchor.x, y: value.startAnchor.y),
                    canvasSize: previewCanvasSize
                )
                previewBaseScale = newScale
                previewBaseOffset = clampedPreviewOffset(offset, in: previewCanvasSize, scale: newScale)
                if previewBaseScale <= 1.01 {
                    previewBaseOffset = .zero
                }
                previewPanStartOffset = previewBaseOffset
            }
    }

    private func clampedPreviewScale(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), PhotoPreviewZoom.maximumScale)
    }

    private func resetPreviewZoom() {
        #if !os(macOS)
        isStepPanelSwipeArmed = false
        stepPanelSwipeHintID = nil
        #endif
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

    private func handleTwoFingerPinch(scale: CGFloat, anchor: CGPoint, canvasSize: CGSize, phase: TwoFingerPanPhase) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }

        switch phase {
        case .began:
            previewPinchStartScale = previewBaseScale
            previewPinchStartOffset = previewBaseOffset
            previewPinchStartAnchor = anchor
        case .changed, .ended:
            let newScale = clampedPreviewScale(previewPinchStartScale * scale)
            let offset = PhotoPreviewZoom.offsetAfterPinch(
                startingOffset: previewPinchStartOffset,
                startScale: previewPinchStartScale,
                endScale: newScale,
                normalizedAnchor: CGPoint(
                    x: previewPinchStartAnchor.x / canvasSize.width,
                    y: previewPinchStartAnchor.y / canvasSize.height
                ),
                anchorMovement: CGSize(
                    width: anchor.x - previewPinchStartAnchor.x,
                    height: anchor.y - previewPinchStartAnchor.y
                ),
                canvasSize: canvasSize
            )
            previewBaseScale = newScale
            previewBaseOffset =
                newScale <= 1.01
                ? .zero
                : clampedPreviewOffset(offset, in: canvasSize, scale: newScale)
            if phase == .ended {
                previewPanStartOffset = previewBaseOffset
                #if !os(macOS)
                if newScale > 1.01 {
                    isStepPanelSwipeArmed = false
                }
                #endif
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
        guard let pixelSize = baseImagePixelSize else {
            sharpeningErrorMessage = StarDetectProcessor.ResolutionFailure.invalidImage.localizedDescription
            showingSharpeningError = true
            return
        }
        let maxDimension = StarDetectProcessor.maxDimension(
            forPercentage: currentStarDetectionPercentage, imageLongSide: Int(max(pixelSize.width, pixelSize.height)))
        do {
            try StarDetectProcessor.validateResolution(imageSize: pixelSize, maxDimension: maxDimension)
        } catch {
            sharpeningErrorMessage = error.localizedDescription
            showingSharpeningError = true
            return
        }
        isDetectingStars = true
        defer { isDetectingStars = false }
        let points: [StarPoint]
        do {
            points = try await Task.detached(priority: .userInitiated) {
                try ImageStackProcessor.detectStarsDoG(from: image, maxDimension: maxDimension)
            }.value
        } catch {
            sharpeningErrorMessage = "星検出に失敗しました: \(error.localizedDescription)"
            showingSharpeningError = true
            return
        }
        if force, !detectedStars.isEmpty {
            pushStarSelectionUndoSnapshotIfNeeded()
        }
        lastDetectedStarMaxDimension = Double(maxDimension)

        let width = pixelSize.width
        let height = pixelSize.height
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

    private func detectGround() async {
        guard !isDetectingGround, let reference = baseImage else { return }
        guard let input = ImageStackProcessor.normalizedCIImage(from: reference) else {
            groundDetectionMessage = GroundMaskDetector.Failure.invalidImage.localizedDescription
            return
        }

        finishBrushStroke()
        let originalMask = groundBrushMask
        let detectionModel = groundDetectionModel
        let inputResolution = sam3InputResolution
        isDetectingGround = true
        groundDetectionMessage = nil
        defer { isDetectingGround = false }

        do {
            let result = try await GroundMaskDetector.detect(
                in: input, resolution: Self.brushMaskResolution, model: detectionModel,
                sam3InputResolution: inputResolution)
            guard let current = baseImage, currentStep == 2 else { return }
            #if os(macOS)
            let sameReference = current.cgImage === reference.cgImage && current.orientation == reference.orientation
            #else
            let sameReference = current === reference
            #endif
            guard sameReference, originalMask == groundBrushMask, !brushStrokeStarted,
                detectionModel == groundDetectionModel, inputResolution == sam3InputResolution
            else {
                groundDetectionMessage = String(localized: "基準画像、マスク、検出モデル、または入力解像度が変更されたため、検出結果を適用しませんでした。")
                return
            }
            applyBrushMask(result.mask, recordHistory: true)
            showOverview = true
        } catch {
            groundDetectionMessage = error.localizedDescription
        }
    }

    private func applyBrush(at location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let adjustedLocation = locationInPreviewContent(from: location, canvasSize: size)
        guard let imageRect = previewImageRect(in: size), imageRect.contains(adjustedLocation) else {
            previousBrushLocation = nil
            return
        }
        beginBrushStrokeIfNeeded()
        showGroundBrushSizePreview(at: location, canvasSize: size)

        let normalizedX = min(max((adjustedLocation.x - imageRect.minX) / imageRect.width, 0), 1)
        let normalizedY = min(max((adjustedLocation.y - imageRect.minY) / imageRect.height, 0), 1)
        let point = CGPoint(x: normalizedX, y: normalizedY)
        var mask = groundBrushMask
        GroundBrushMask.paint(
            &mask, resolution: Self.brushMaskResolution, from: previousBrushLocation ?? point, to: point,
            aspectRatio: imageRect.height / imageRect.width, radius: CGFloat(brushSize),
            strength: brushStrength, erase: brushMode == .erase)
        groundBrushMask = mask
        previousBrushLocation = point

        replaceStack(with: nil)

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
        previousBrushLocation = nil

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
        replaceStack(with: nil)
        refreshBrushOverlayImage()
        persistProjectState(clampCurrentStep: false)
    }

    private func undoBrushMask() {
        finishBrushStroke()
        guard let previous = brushUndoHistory.popLast() else { return }
        brushRedoHistory.append(groundBrushMask)
        groundBrushMask = previous
        replaceStack(with: nil)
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
        replaceStack(with: nil)
        refreshBrushOverlayImage()
        persistProjectState(clampCurrentStep: false)
    }

    private func clearBrushHistory() {
        brushUndoHistory.removeAll(keepingCapacity: true)
        brushRedoHistory.removeAll(keepingCapacity: true)
        brushStrokeStarted = false
        strokeStartMask = nil
        previousBrushLocation = nil
    }

    private func refreshBrushOverlayImage() {
        brushOverlayRefreshTask?.cancel()
        let mask = groundBrushMask
        let resolution = Self.brushMaskResolution
        brushOverlayRefreshTask = Task { @MainActor in
            let image = await ImageStackProcessor.makeBrushOverlayImage(from: mask, resolution: resolution)
            guard !Task.isCancelled else { return }
            groundBrushOverlayImage = image
            brushOverlayRefreshTask = nil
        }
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
                            .interpolation(.high)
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
            ForEach(ManualTopic.editorSteps) { step in
                stepPage(height: stepHeight(for: step.rawValue)) {
                    stepContent(for: step.rawValue)
                }
                .tag(step.rawValue)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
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
                        .prominentButtonForeground()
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
                    preferredItemEncoding: .current
                ) {
                    Label("写真を選択", systemImage: "photo.on.rectangle.angled")
                        .prominentButtonForeground()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing)
                #endif
            }
        case 1:
            StarDetectionStepView(
                starDetectionPercentage: Binding(
                    get: { currentStarDetectionPercentage },
                    set: { starDetectionPercentage = $0 }),
                defaultStarDetectionPercentage: defaultStarDetectionPercentage,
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
            )
        case 2:
            ForegroundProtectionStepView(
                showOverview: $showOverview,
                brushMode: $brushMode,
                brushSize: $brushSize,
                brushStrength: $brushStrength,
                detectionModel: $groundDetectionModel,
                sam3InputResolution: $sam3InputResolution,
                canDetectGround: baseImage != nil && !isProcessing,
                isDetectingGround: isDetectingGround,
                detectionMessage: groundDetectionMessage,
                onDetectGround: {
                    Task { await detectGround() }
                },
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
        case 3:
            StarProtectionSettingsView(
                options: $starProtection, frames: sourceImages, frameNames: sourceImageNames
            )
            .disabled(isProcessing)
        case 4:
            StackSettingsStepView(
                beginnerPreset: $beginnerPreset,
                selectedCustomPresetID: $selectedCustomPresetID,
                skyStackMode: $stackMode,
                groundStackMode: $groundStackMode,
                skySampling: starProtection.sampling,
                blendPolicy: $blendPolicy,
                percentileValue: $percentileValue,
                sigmaClipSigma: $sigmaClipSigma,
                weightedStarBoost: $weightedStarBoost,
                featherRadius: $featherRadius,
                exposureCompensation: $exposureCompensation,
                defaultRecommendation: defaultCustomStackPreset?.recommendation
                    ?? appSettings.defaultBeginnerPreset.recommendation,
                sourceImageCount: sourceImages.count,
                estimatedNoisePercent: estimatedNoisePercent,
                isProcessing: isProcessing,
                canCancelProcessing: canCancelProcessing,
                isCancellingProcessing: isCancellingProcessing,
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
                    startCancellableProcessing { await stackSelectedImages() }
                },
                onCancelStack: cancelProcessing
            )

            if stackedImage != nil, baseImage != nil {
                Toggle("Before / After プレビュー", isOn: $showBeforeAfter)
            }

            Color.clear.frame(height: 18)
        case 5:
            if stackedImage != nil {
                Toggle(pixelMathMode ? "Pixel Math前後を比較" : "Stretch前後を比較", isOn: $showBeforeAfter)
            }
            StretchingStepView(
                method: $stretchMethod,
                parameters: $stretchParameters,
                pixelMathMode: Binding(
                    get: { pixelMathMode },
                    set: { setPixelMathMode($0) }),
                pixelMathSettings: $pixelMathSettings,
                sourceNames: sourceImageNames,
                canStretch: linearStackImage != nil,
                isProcessing: isProcessing,
                isApplied: hasAppliedStretch,
                onApply: { Task { await applyStretch() } },
                onReset: resetStretch
            )

            Color.clear.frame(height: 18)
        case 6:
            CorrectionStepView(
                methods: $correctionMethods, showBeforeAfter: $showBeforeAfter, hasStack: stackedImage != nil,
                applied: correctedImage == nil ? [] : savedCorrection?.methods ?? [],
                isProcessing: isProcessing,
                canCancelProcessing: canCancelProcessing,
                isCancellingProcessing: isCancellingProcessing,
                onApply: { startCancellableProcessing { await runCorrection() } },
                onCancelProcessing: cancelProcessing,
                onReset: {
                    correctedImage = nil
                    correctedImageFileName = nil
                    savedCorrection = nil
                    denoisedImage = nil
                    savedDenoising = nil
                    sharpenedImage = nil
                    savedSharpening = nil
                    sharpeningHandoff = nil
                    statusMessage = "補正前のスタックに戻しました。"
                    persistProjectState()
                }
            )
        case 7:
            DenoisingStepView(
                methods: $denoisingMethods, showBeforeAfter: $showBeforeAfter,
                hasStack: stackedImage != nil, applied: denoisedImage == nil ? [] : savedDenoising?.methods ?? [],
                isProcessing: isProcessing,
                canCancelProcessing: canCancelProcessing,
                isCancellingProcessing: isCancellingProcessing,
                onApply: { startCancellableProcessing { await runDenoising() } },
                onCancelProcessing: cancelProcessing,
                onReset: {
                    denoisedImage = nil
                    savedDenoising = nil
                    sharpenedImage = nil
                    savedSharpening = nil
                    sharpeningHandoff = nil
                    statusMessage = "ノイズ除去前に戻しました。"
                    persistProjectState()
                }
            )
        case 8:
            SharpeningStepView(
                methods: $sharpeningMethods, showBeforeAfter: $showBeforeAfter,
                hasStack: stackedImage != nil, applied: sharpenedImage == nil ? [] : savedSharpening?.methods ?? [],
                isProcessing: isProcessing,
                canCancelProcessing: canCancelProcessing,
                isCancellingProcessing: isCancellingProcessing,
                externalMethod: sharpeningHandoff?.method,
                onApply: { startCancellableProcessing { await runSharpening() } },
                onCancelProcessing: cancelProcessing,
                onReset: {
                    sharpenedImage = nil
                    savedSharpening = nil
                    statusMessage = "鮮鋭化前に戻しました。"
                    persistProjectState()
                },
                onExport: {
                    guard let handoff = sharpeningHandoff else { throw SharpeningProcessor.Failure.invalidImage }
                    return try await SharpeningProcessor.externalInput(handoff.input)
                },
                onImport: { url in startCancellableProcessing { await runSharpening(externalOutput: url) } },
                onCancel: {
                    sharpeningHandoff = nil
                    statusMessage = "画像処理を中止しました。"
                },
                onError: reportSharpeningError
            )
        case 9:
            if sharpeningHandoff != nil {
                Label("鮮鋭化ステップで処理後のTIFFを読み込むか、処理を中止してください。", systemImage: "info.circle")
            } else {
                ExportStepView(
                    isProcessing: isProcessing,
                    hasStackedImage: exportImage != nil,
                    preferredExportFormat: project.settings.defaultExportFormat,
                    onSaveToCameraRoll: saveToCameraRollAction,
                    onExportPreferred: exportPreferredFormat,
                    onExport: startExport
                )
            }
        default:
            EmptyView()
        }
    }

    private func stepHeight(for step: Int) -> CGFloat {
        switch step {
        case 1: return 250
        case 2: return 390
        case 3: return 430
        case 4: return 430
        case 5: return 430
        case 6: return 360
        case 7: return 360
        case 8: return 360
        case 9: return 220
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
            .contentMargins(.trailing, 8, for: .scrollContent)
            .scrollIndicators(.visible)
        }
        //    .frame(maxWidth: .infinity, minHeight: pageHeight, maxHeight: pageHeight, alignment: .topLeading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func showFileError(_ message: String) {
        fileErrorMessage = message
        showingFileError = true
    }

    #if os(macOS)
    private func loadSelectedFiles(_ urls: [URL]) async {
        guard !isProcessing else { return }
        guard !urls.isEmpty else { return }
        let limit = appSettings.maxImportSelectionCount
        guard urls.count <= limit else {
            showFileError("\(limit)枚以下の画像を選択してください。")
            return
        }

        isProcessing = true
        isImportingImages = true
        defer {
            isImportingImages = false
            isProcessing = false
        }

        var images: [StackImage] = []
        var imageData: [Data] = []
        var names: [String] = []
        var properties: [[CFString: Any]] = []
        for url in urls {
            do {
                let (image, data, metadata) = try await Self.readImageFile(at: url)
                images.append(image)
                imageData.append(data)
                names.append(url.lastPathComponent)
                properties.append(metadata)
            } catch {
                showFileError("\(url.lastPathComponent) を読み込めませんでした: \(error.localizedDescription)")
                return
            }
        }

        await applyImportedImages(images, data: imageData, names: names, properties: properties, assetIdentifiers: [])
    }
    #endif

    @concurrent private static func readImageFile(at url: URL, fileName: String? = nil) async throws
        -> sending (StackImage, Data, [CFString: Any])
    {
        #if os(macOS)
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        #endif
        let data = try Data(contentsOf: url)
        let (image, properties) = try decodeImportedImage(data, fileName: fileName ?? url.lastPathComponent)
        return (image, data, properties)
    }

    private nonisolated static func decodeImportedImage(
        _ data: Data, fileName: String? = nil
    ) throws -> (StackImage, [CFString: Any]) {
        let image = ImportedImageSource.decode(data: data, fileName: fileName)
        guard let image else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (image, imageProperties(from: data, fileName: fileName) ?? [:])
    }

    #if !os(macOS)
    @concurrent private static func readSelectedImageData(_ data: Data, fileName: String) async throws
        -> sending (StackImage, [CFString: Any])
    {
        try decodeImportedImage(data, fileName: fileName)
    }

    private nonisolated static func decodePickedImage(
        _ data: Data, fileName: String, supportedContentTypes: [UTType]
    ) throws -> (StackImage, [CFString: Any], String) {
        guard
            let decoded = ImportedImageSource.decodePickedImage(
                data: data, fileName: fileName, supportedContentTypes: supportedContentTypes)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (decoded.image, imageProperties(from: data, fileName: decoded.fileName) ?? [:], decoded.fileName)
    }

    @concurrent private static func readPickedImageData(
        _ data: Data, fileName: String, supportedContentTypes: [UTType]
    ) async throws -> sending (StackImage, [CFString: Any], String) {
        try decodePickedImage(data, fileName: fileName, supportedContentTypes: supportedContentTypes)
    }

    @concurrent private static func readPickedImageFile(
        at url: URL, fileName: String, supportedContentTypes: [UTType]
    ) async throws -> sending (StackImage, Data, [CFString: Any], String) {
        let data = try Data(contentsOf: url)
        let (image, properties, resolvedName) = try decodePickedImage(
            data, fileName: fileName, supportedContentTypes: supportedContentTypes)
        return (image, data, properties, resolvedName)
    }

    private func loadSelectedImages(_ items: [PhotosPickerItem]) async {
        guard !isProcessing, !items.isEmpty else { return }
        isProcessing = true
        isImportingImages = true
        defer {
            isImportingImages = false
            isProcessing = false
        }

        var loaded: [StackImage] = []
        var loadedData: [Data] = []
        var loadedNames: [String] = []
        var loadedProperties: [[CFString: Any]] = []
        var loadedIdentifiers: [String] = []
        var failureDetail: String?
        let logger = Logger(subsystem: "Astrux", category: "PhotoImport")

        for (index, item) in items.enumerated() {
            let displayName = resolveDisplayName(for: item, fallbackIndex: index)
            let contentTypes = item.supportedContentTypes
            var result: (StackImage, Data, [CFString: Any], String)?
            var itemError: String?
            do {
                if let pickedFile = try await item.loadTransferable(type: PickedImageFile.self) {
                    let pickedName =
                        UTType(filenameExtension: pickedFile.url.pathExtension)?.conforms(to: .image) == true
                        ? pickedFile.url.lastPathComponent : displayName
                    result = try await Self.readPickedImageFile(
                        at: pickedFile.url, fileName: pickedName, supportedContentTypes: contentTypes)
                }
            } catch {
                itemError = error.localizedDescription
                logger.error("Could not import photo file: \(error.localizedDescription)")
            }
            if result == nil {
                do {
                    if let data = try await item.loadTransferable(type: Data.self) {
                        let (image, properties, name) = try await Self.readPickedImageData(
                            data, fileName: displayName, supportedContentTypes: contentTypes)
                        result = (image, data, properties, name)
                    }
                } catch {
                    itemError = error.localizedDescription
                    logger.error("Could not import photo data: \(error.localizedDescription)")
                }
            }
            guard let (image, data, properties, name) = result else {
                failureDetail = itemError ?? "写真データを取得できませんでした。"
                continue
            }
            loaded.append(image)
            loadedData.append(data)
            loadedNames.append(name)
            loadedProperties.append(properties)
            if let identifier = item.itemIdentifier {
                loadedIdentifiers.append(identifier)
            }
        }

        guard !loaded.isEmpty else {
            showFileError("選択した写真を読み込めませんでした: \(failureDetail ?? "原因を特定できませんでした。")")
            return
        }
        await applyImportedImages(
            loaded, data: loadedData, names: loadedNames, properties: loadedProperties,
            assetIdentifiers: loadedIdentifiers)
        if loaded.count != items.count, !showingFileError {
            showFileError(
                "選択した写真のうち\(items.count - loaded.count)枚を読み込めませんでした: \(failureDetail ?? "原因を特定できませんでした。")")
        }
    }
    #endif

    private func applyImportedImages(
        _ images: [StackImage], data: [Data], names: [String], properties: [[CFString: Any]], assetIdentifiers: [String]
    ) async {
        do {
            cachedImageFileNames = try await ProjectImageCache.replaceImportedImages(
                data, in: projectCacheDirectoryURL())
        } catch {
            cachedImageFileNames = []
            showFileError("画像は読み込まれましたが、プロジェクトのキャッシュに保存できませんでした: \(error.localizedDescription)")
        }
        selectedAssetIdentifiers = assetIdentifiers
        replaceStack(with: nil)
        pixelMathSettings.imageIndices = []
        resetPreviewZoom()
        starProtection.excludedFrames = []
        sourceImages = images
        sourceImageNames = names
        sourceExifSummaries = properties.map(exifSummary(from:))
        sourceImageProperties = properties
        hasAppliedSingleRotation = false
        detectedStars = []
        clearStarSelectionHistory()
        baseImageIndex = 0
        verticalAdjustment = 0
        manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
        groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
        clearBrushHistory()
        refreshBrushOverlayImage()

        statusMessage =
            images.count == 1
            ? "1枚を読み込みました。スタックには2枚以上必要です。"
            : "\(images.count)枚を読み込みました。スタックできます。"
        persistProjectState(importedImageNames: names)
    }

    @MainActor
    private func restoreProjectStateIfNeeded() async {
        guard !didRestoreProjectState else { return }
        didRestoreProjectState = true

        isHydratingProjectState = true
        defer { isHydratingProjectState = false }

        var state = project.editorState
        state.groundBrushMask = GroundBrushMask.upscaleLegacy(state.groundBrushMask, to: Self.brushMaskResolution)
        state = state.restoredInOriginalOrientation(brushMaskResolution: Self.brushMaskResolution)

        if state.hasSavedSession {
            selectedAssetIdentifiers = state.selectedAssetIdentifiers
            cachedImageFileNames = state.cachedImageFileNames
            stackedImageFileName = state.stackedImageFileName
            stretchMethod = state.stretchMethod ?? .mtf
            stretchParameters = state.stretchParameters ?? StretchParameters()
            hasAppliedStretch = state.hasAppliedStretch ?? false
            pixelMathMode = state.pixelMathMode ?? false
            pixelMathSettings = state.pixelMathSettings ?? PixelMathSettings()
            appliedPixelMath = state.appliedPixelMath
            displayAutoStretch = state.displayAutoStretch ?? true
            savedCorrection = state.savedCorrection
            correctedImageFileName = state.correctedImageFileName
            savedDenoising = state.savedDenoising
            savedSharpening = state.savedSharpening
            detectedStars = state.detectedStars
            lastDetectedStarMaxDimension = state.lastDetectedStarMaxDimension
            starTapSelectionMode = state.starTapSelectionMode
            starTapSelectionRadius = state.restoredStarTapSelectionRadius
            clearStarSelectionHistory()
            let restoredSensitivity = state.starDetectionSensitivity
            starDetectionPercentage = state.starDetectionPercentage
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
            currentStep = Self.editorStep(forStoredStep: state.currentStep)
            let savedCorrectionMethods = state.correctionMethods ?? []
            let savedDenoisingMethods = state.denoisingMethods ?? []
            let savedSharpeningMethods = state.sharpeningMethods ?? []
            func uniqueMethods(
                from candidates: [SharpeningMethod], matching predicate: (SharpeningMethod) -> Bool
            ) -> [SharpeningMethod] {
                var seen = Set<SharpeningMethod>()
                return candidates.filter { predicate($0) && seen.insert($0).inserted }
            }
            correctionMethods = uniqueMethods(
                from: savedCorrectionMethods + savedDenoisingMethods + savedSharpeningMethods,
                matching: \.isCorrection)
            denoisingMethods = uniqueMethods(
                from: savedDenoisingMethods + savedCorrectionMethods + savedSharpeningMethods,
                matching: \.isDenoising)
            sharpeningMethods = uniqueMethods(
                from: savedSharpeningMethods + savedCorrectionMethods + savedDenoisingMethods,
                matching: \.isSharpening)
            starProtection = state.starProtection ?? StarProtection()
            groundDetectionModel = state.groundDetectionModel ?? GroundDetectionModel.defaultModel
            sam3InputResolution = state.sam3InputResolution ?? .defaultResolution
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
            starProtection = StarProtection()
            groundDetectionModel = GroundDetectionModel.defaultModel
            sam3InputResolution = .defaultResolution
            groundStackMode = project.settings.defaultGroundStackMode ?? .median
            blendPolicy = project.settings.defaultBlendPolicy ?? .alphaBlend
            percentileValue = 0.85
            sigmaClipSigma = 2.5
            weightedStarBoost = 1.3
            featherRadius = 0.018
            exposureCompensation = 0.35
            selectedCustomPresetID = nil

            if let defaultCustomStackPreset {
                applyCustomPreset(id: defaultCustomStackPreset.id)
            } else {
                let defaultPreset = appSettings.defaultBeginnerPreset
                beginnerPreset = defaultPreset
                applyBeginnerPreset(defaultPreset)
            }

            protectForeground = true
            showOverview = true
            showStarOverview = true
            starDetectionMaxDimension = defaultStarDetectionMaxDimension
            starDetectionPercentage = nil
            starTapSelectionMode = .deselect
            starTapSelectionRadius = ProjectEditorState.defaultStarTapSelectionRadius
            detectedStars = []
            lastDetectedStarMaxDimension = nil
            clearStarSelectionHistory()
            selectedAssetIdentifiers = []
            groundBrushMask = Array(repeating: 0, count: Self.brushMaskResolution * Self.brushMaskResolution)
            clearBrushHistory()
        }

        refreshBrushOverlayImage()

        #if !os(macOS)
        if !cachedImageFileNames.isEmpty,
            state.sourceImageNames.count == cachedImageFileNames.count,
            state.sourceImageNames.contains(where: ImportedImageSource.isRaw)
        {
            let cached = await ProjectImageCache.loadImages(
                named: cachedImageFileNames, displayNames: state.sourceImageNames, in: projectCacheDirectoryURL())
            guard !Task.isCancelled else { return }
            if cached.count == cachedImageFileNames.count {
                applyCachedImages(cached)
                isHydratingProjectState = false
                await restoreStackedImageIfNeeded()
                return
            }
        }
        if !selectedAssetIdentifiers.isEmpty {
            await loadImagesFromSavedAssets(selectedAssetIdentifiers)
            if !sourceImages.isEmpty {
                isHydratingProjectState = false
                await restoreStackedImageIfNeeded()
                return
            }
        }
        #endif

        if !cachedImageFileNames.isEmpty {
            await loadImagesFromCacheIfNeeded(cachedImageFileNames)
        }
        isHydratingProjectState = false
        await restoreStackedImageIfNeeded()
    }

    private func persistComparisonSplitAfterPause() async {
        guard project.editorState.beforeAfterSplit != beforeAfterSplit else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected comparison save delay error: \(error)")
            return
        }
        guard !Task.isCancelled, project.editorState.beforeAfterSplit != beforeAfterSplit else { return }
        persistProjectState()
    }

    private func scheduleProjectStatePersistence() {
        projectStatePersistenceTask?.cancel()
        projectStatePersistenceTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected project save delay error: \(error)")
                return
            }

            guard !Task.isCancelled else { return }
            projectStatePersistenceTask = nil
            persistProjectState()
        }
    }

    @MainActor
    private func persistProjectState(clampCurrentStep: Bool = true, importedImageNames: [String]? = nil) {
        projectStatePersistenceTask?.cancel()
        projectStatePersistenceTask = nil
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
        state.stackedImageFileName = stackedImageFileName
        state.linearImageFileName = linearImagePersisted ? ProjectImageCache.linearImageFileName : nil
        state.linearImageWidth = linearImagePersisted ? linearStackImage?.width : nil
        state.linearImageHeight = linearImagePersisted ? linearStackImage?.height : nil
        state.linearImageOrientation = linearImagePersisted ? persistedLinearOrientation.rawValue : nil
        state.stretchMethod = stretchMethod
        state.stretchParameters = stretchParameters
        state.hasAppliedStretch = hasAppliedStretch
        state.pixelMathMode = pixelMathMode
        state.pixelMathSettings = pixelMathSettings
        state.appliedPixelMath = appliedPixelMath
        state.displayAutoStretch = displayAutoStretch
        state.hasAppliedSingleRotation = hasAppliedSingleRotation
        if let importedImageNames {
            state.sourceImageNames = importedImageNames
        }
        state.detectedStars = detectedStars
        if starDetectionPercentage != nil, let size = baseImagePixelSize {
            state.starDetectionSensitivity = Double(
                StarDetectProcessor.maxDimension(
                    forPercentage: currentStarDetectionPercentage, imageLongSide: Int(max(size.width, size.height))))
        } else {
            state.starDetectionSensitivity = starDetectionMaxDimension
        }
        state.starDetectionPercentage = starDetectionPercentage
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
        state.currentStep = Self.storedStep(forEditorStep: savedStep)
        state.correctionMethods = correctionMethods
        state.savedCorrection = savedCorrection
        state.correctedImageFileName = correctedImageFileName
        state.denoisingMethods = denoisingMethods
        state.savedDenoising = savedDenoising
        state.sharpeningMethods = sharpeningMethods
        state.savedSharpening = savedSharpening
        state.starProtection = starProtection
        state.groundDetectionModel = groundDetectionModel
        state.sam3InputResolution = sam3InputResolution
        state.brushMode = brushMode
        state.brushSize = brushSize
        state.brushStrength = brushStrength
        state.groundBrushMask = groundBrushMask
        state.manualGroundPoints = manualGroundPoints
        state.verticalAdjustment = verticalAdjustment
        state.showBeforeAfter = showBeforeAfter
        state.beforeAfterSplit = beforeAfterSplit

        var updatedProject = project
        updatedProject.editorState = state
        updatedProject.updatedAt = Date()
        project = updatedProject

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
        if !sourceImages.isEmpty {
            baseImageIndex = min(max(project.editorState.baseImageIndex, 0), sourceImages.count - 1)
        }

        if sourceImages.isEmpty {
            currentStep = 0
        } else if sourceImages.count < 2 {
            currentStep = min(currentStep, 3)
        }

        statusMessage =
            sourceImages.isEmpty
            ? "前回の画像は見つかりませんでした。"
            : "前回の画像セットを復元しました（\(sourceImages.count)枚）。"
    }

    #endif

    private func loadImagesFromCacheIfNeeded(_ fileNames: [String]) async {
        isProcessing = true
        defer { isProcessing = false }
        let loaded = await ProjectImageCache.loadImages(
            named: fileNames, displayNames: project.editorState.sourceImageNames, in: projectCacheDirectoryURL())
        guard !Task.isCancelled else { return }
        guard !loaded.isEmpty else {
            statusMessage = "キャッシュから画像を復元できませんでした。"
            return
        }
        applyCachedImages(loaded)
    }

    private func applyCachedImages(_ loaded: [ProjectImageCache.CachedImage]) {
        sourceImages = loaded.map(\.image)
        sourceImageNames = loaded.map(\.name)
        sourceImageProperties = loaded.map(\.properties)
        sourceExifSummaries = sourceImageProperties.map(exifSummary(from:))
        baseImageIndex = min(max(project.editorState.baseImageIndex, 0), sourceImages.count - 1)
        if sourceImages.count < 2 {
            currentStep = min(currentStep, 3)
        }

        statusMessage = "前回の画像セットをキャッシュから復元しました（\(sourceImages.count)枚）。"
    }

    private func restoreStackedImageIfNeeded() async {
        guard stackedImage == nil, let stackedImageFileName else { return }
        isProcessing = true
        defer { isProcessing = false }
        let directory = projectCacheDirectoryURL()
        let restoredStack = await ProjectImageCache.loadImage(named: stackedImageFileName, in: directory)
        guard !Task.isCancelled else { return }
        guard let image = restoredStack else {
            self.stackedImageFileName = nil
            savedCorrection = nil
            correctedImageFileName = nil
            savedDenoising = nil
            savedSharpening = nil
            persistProjectState()
            statusMessage = "保存済みのスタック結果を復元できませんでした。"
            return
        }

        stackedImage = image
        if let fileName = project.editorState.linearImageFileName,
            let width = project.editorState.linearImageWidth,
            let height = project.editorState.linearImageHeight
        {
            linearStackImage = await ProjectImageCache.loadLinearImage(
                named: fileName, width: width, height: height,
                orientation: CGImagePropertyOrientation(rawValue: project.editorState.linearImageOrientation ?? 1)
                    ?? .up,
                in: directory)
            linearImagePersisted = linearStackImage != nil
            persistedLinearOrientation = linearStackImage?.orientation ?? .up
            if linearStackImage == nil {
                if pixelMathMode && hasAppliedStretch {
                    hasAppliedStretch = false
                    appliedPixelMath = nil
                    invalidateStretchOutputs()
                    persistProjectState()
                    reportSharpeningError(PixelMathProcessor.Failure.changedSources)
                    return
                }
                hasAppliedStretch = false
                statusMessage = "保存済みのLinear画像を復元できませんでした。Stretchを再適用できません。"
            }
        }
        if pixelMathMode, hasAppliedStretch, linearStackImage == nil {
            hasAppliedStretch = false
            appliedPixelMath = nil
            invalidateStretchOutputs()
            persistProjectState()
            reportSharpeningError(PixelMathProcessor.Failure.changedSources)
            return
        }
        if hasAppliedStretch || currentStep == 5 {
            await refreshStretchPreview()
            if hasAppliedStretch {
                stretchedImage = stretchPreviewImage
                if pixelMathMode && stretchedImage == nil {
                    hasAppliedStretch = false
                    appliedPixelMath = nil
                    invalidateStretchOutputs()
                    persistProjectState()
                    return
                }
            }
        }
        if let savedCorrection {
            let restoredCorrection: StackImage?
            if let correctedImageFileName {
                restoredCorrection = await ProjectImageCache.loadCorrectedImage(
                    savedCorrection, named: correctedImageFileName, in: directory)
            } else {
                restoredCorrection = nil
            }
            guard !Task.isCancelled else { return }
            guard let restoredCorrection else {
                self.savedCorrection = nil
                correctedImageFileName = nil
                savedDenoising = nil
                savedSharpening = nil
                persistProjectState()
                sharpeningErrorMessage = "保存済みの補正結果を復元できませんでした。後続の処理結果も使用できません。"
                statusMessage = sharpeningErrorMessage
                showingSharpeningError = true
                return
            }
            correctedImage = restoredCorrection
        }
        if let savedDenoising {
            let restoredDenoising = await ProjectImageCache.loadDenoisedImage(savedDenoising, in: directory)
            guard !Task.isCancelled else { return }
            guard let restoredDenoising else {
                self.savedDenoising = nil
                savedSharpening = nil
                persistProjectState()
                sharpeningErrorMessage = "保存済みのノイズ除去結果を復元できませんでした。鮮鋭化結果も使用できません。"
                statusMessage = sharpeningErrorMessage
                showingSharpeningError = true
                return
            }
            denoisedImage = restoredDenoising
        }
        guard let savedSharpening else { return }
        let restoredSharpening = await ProjectImageCache.loadSharpenedImage(savedSharpening, in: directory)
        guard !Task.isCancelled else { return }
        guard let restoredSharpening else {
            sharpeningErrorMessage = "保存済みの画像処理結果を復元できませんでした。"
            statusMessage = sharpeningErrorMessage
            showingSharpeningError = true
            return
        }
        sharpenedImage = restoredSharpening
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
        let resources = PHAssetResource.assetResources(for: asset)
        let name =
            resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })?.originalFilename
            ?? resources.first?.originalFilename
            ?? "復元画像"
        let data: Data? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .none
            options.isNetworkAccessAllowed = true

            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        guard let data else { return nil }
        do {
            let (image, properties) = try await Self.readSelectedImageData(data, fileName: name)
            return (image: image, name: name, exif: exifSummary(from: properties), properties: properties)
        } catch {
            Logger(subsystem: "Astrux", category: "PhotoImport").error(
                "Could not decode restored photo: \(error.localizedDescription)")
            return nil
        }
    }

    #endif

    private nonisolated static func imageProperties(from data: Data, fileName: String? = nil) -> [CFString: Any]? {
        guard let source = ImportedImageSource.make(data: data, fileName: fileName),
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

    private func exportMetadata(as format: ExportFormat) throws -> Data? {
        guard format != .psd, sourceImageProperties.indices.contains(baseImageIndex) else { return nil }
        let properties = sourceImageProperties[baseImageIndex]
        return try PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0)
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
    private var stackImageOrder: [Int] {
        var order = Array(sourceImages.indices)
        if order.indices.contains(baseImageIndex) {
            order.swapAt(0, baseImageIndex)
        }
        return order
    }

    private func startCancellableProcessing(_ operation: @escaping @MainActor () async -> Void) {
        guard processingTask == nil, !isProcessing else { return }
        canCancelProcessing = true
        isCancellingProcessing = false
        processingTask = Task {
            defer {
                processingTask = nil
                canCancelProcessing = false
                isCancellingProcessing = false
            }
            await operation()
        }
    }

    private func stackSelectedImages() async {
        guard !isProcessing else { return }
        guard sourceImages.count >= 2 else {
            statusMessage = "2枚以上の写真を選んでください"
            return
        }

        isProcessing = true
        defer {
            stackProgress = nil
            isProcessing = false
        }
        statusMessage = "解析→星位置合わせ→スタック処理中..."
        stackProgress = .aligning(fraction: 0)

        let order = stackImageOrder
        let images = order.map { sourceImages[$0] }
        var options = starProtection
        options.excludedFrames = Set(order.indices.filter { starProtection.excludedFrames.contains(order[$0]) })
        if !stackMode.supportsSkyFrameWeighting { options.weighting = .none }
        guard images.count - options.excludedFrames.count >= 2 else {
            reportStackError("空のスタックには、除外していない写真が2枚以上必要です。")
            return
        }
        let selectedProtection = options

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

        let (updates, continuation) = AsyncStream<ImageStackProcessor.Progress>.makeStream()
        let task = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return try ImageStackProcessor.buildStackedImage(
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
                brushMaskResolution: Self.brushMaskResolution,
                starProtection: selectedProtection,
                progress: { continuation.yield($0) }
            )
        }
        let result = await withTaskCancellationHandler {
            for await progress in updates {
                stackProgress = progress
            }
            return await task.result
        } onCancel: {
            task.cancel()
        }

        guard !Task.isCancelled else {
            statusMessage = "スタックをキャンセルしました。"
            return
        }
        switch result {
        case .success(.some(let result)):
            canCancelProcessing = false
            replaceStack(with: result.image, linearImage: result.linearImage)
            statusMessage = "スタック完了: 空 \(result.alignedFrameCount)/\(images.count)枚 (ベース: \(baseImageIndex + 1)枚目)"
            stackProgress = .saving
            await persistStackedImage(result.image, linearImage: result.linearImage)
            scheduleStretchPreview()
        case .success(.none):
            reportStackError("合成に失敗しました。共通の星が写っていて、選別条件を満たす写真が2枚以上あることを確認してください。")
        case .failure(let error):
            reportStackError(error.localizedDescription)
        }
    }

    private func reportStackError(_ message: String) {
        stackErrorTitle = "スタックに失敗しました"
        stackErrorMessage = message
        statusMessage = message
    }

    private func reportStackPersistenceError(_ error: Error) {
        let message = "スタックは完了しましたが、結果を保存できませんでした: \(error.localizedDescription)"
        stackErrorTitle = "結果の保存に失敗しました"
        stackErrorMessage = message
        statusMessage = message
    }

    static func editorStep(forStoredStep step: Int) -> Int {
        switch step {
        case 2: 2
        case 3: 4
        case 4: 9
        case 5: 8
        case 6: 3
        case 7: 2
        case 8: 6
        case 9: 7
        case 10: 5
        default: min(max(0, step), 1)
        }
    }

    static func storedStep(forEditorStep step: Int) -> Int {
        switch step {
        case 2: 2
        case 3: 6
        case 4: 3
        case 5: 10
        case 6: 8
        case 7: 9
        case 8: 5
        case 9: 4
        default: min(max(0, step), 1)
        }
    }

    private func replaceStack(with image: StackImage?, linearImage: LinearStackImage? = nil) {
        stackedImage = image
        linearStackImage = linearImage
        linearImagePersisted = false
        persistedLinearOrientation = .up
        stretchPreviewImage = nil
        stretchedImage = nil
        hasAppliedStretch = false
        appliedPixelMath = nil
        stretchPreviewTask?.cancel()
        stackedImageRotation = nil
        if image == nil {
            stackedImageFileName = nil
        }
        sharpenedImage = nil
        correctedImage = nil
        denoisedImage = nil
        correctedImageFileName = nil
        savedCorrection = nil
        savedDenoising = nil
        savedSharpening = nil
        sharpeningHandoff = nil
    }

    private func scheduleStretchPreview() {
        stretchPreviewTask?.cancel()
        guard linearStackImage != nil, !pixelMathMode else { return }
        stretchPreviewTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(180))
            } catch is CancellationError {
                return
            } catch {
                reportSharpeningError(error)
                return
            }

            await refreshStretchPreview()
        }
    }

    private func setPixelMathMode(_ enabled: Bool) {
        guard pixelMathMode != enabled else { return }
        pixelMathMode = enabled
        stretchPreviewTask?.cancel()
        hasAppliedStretch = false
        appliedPixelMath = nil
        stretchedImage = nil
        stretchPreviewImage = nil
        invalidateStretchOutputs()
        persistProjectState()
        scheduleStretchPreview()
    }

    private func refreshStretchPreview() async {
        guard let linearStackImage, currentStep == 5 || hasAppliedStretch else { return }
        let method = stretchMethod
        let parameters = stretchParameters
        let isPixelMath = pixelMathMode
        let applied = appliedPixelMath
        do {
            let result: StackImage
            if isPixelMath {
                guard hasAppliedStretch else { return }
                guard let applied,
                    applied.settings.imageIndices.isEmpty
                        || (applied.sourceNames == sourceImageNames && sourceImageNames.count == sourceImages.count)
                else {
                    throw PixelMathProcessor.Failure.changedSources
                }
                result = try await PixelMathProcessor.applyForDisplay(
                    applied.settings, target: linearStackImage, sources: sourceImages)
            } else {
                result = try await ImageStretchProcessor.apply(method, to: linearStackImage, parameters: parameters)
            }
            guard !Task.isCancelled, self.pixelMathMode == isPixelMath, self.stretchMethod == method,
                self.stretchParameters == parameters, self.appliedPixelMath == applied
            else { return }
            stretchPreviewImage = result
            if hasAppliedStretch {
                stretchedImage = result
            }
        } catch is CancellationError {
            return
        } catch {
            reportSharpeningError(error)
        }
    }

    private func applyStretch() async {
        guard !isProcessing, let linearStackImage else { return }
        isProcessing = true
        statusMessage = pixelMathMode ? "Pixel Math処理中..." : "Stretch処理中..."
        defer { isProcessing = false }
        do {
            let result: StackImage
            let applied: AppliedPixelMath?
            if pixelMathMode {
                let settings = pixelMathSettings
                guard settings.imageIndices.isEmpty || sourceImageNames.count == sourceImages.count else {
                    throw PixelMathProcessor.Failure.changedSources
                }
                result = try await PixelMathProcessor.applyForDisplay(
                    settings, target: linearStackImage, sources: sourceImages)
                applied = AppliedPixelMath(
                    settings: settings, sourceNames: settings.imageIndices.isEmpty ? [] : sourceImageNames)
            } else {
                result = try await ImageStretchProcessor.apply(
                    stretchMethod, to: linearStackImage, parameters: stretchParameters)
                applied = nil
            }
            try Task.checkCancellation()
            appliedPixelMath = applied
            stretchPreviewImage = result
            stretchedImage = result
            hasAppliedStretch = true
            correctedImage = nil
            correctedImageFileName = nil
            savedCorrection = nil
            denoisedImage = nil
            savedDenoising = nil
            sharpenedImage = nil
            savedSharpening = nil
            sharpeningHandoff = nil
            persistProjectState()
            statusMessage =
                pixelMathMode
                ? "Pixel Mathを適用しました。Linear画像は保持されています。"
                : "Stretchを適用しました。Linear画像は保持されています。"
        } catch {
            reportSharpeningError(error)
        }
    }

    private func resetStretch() {
        if pixelMathMode {
            pixelMathSettings = PixelMathSettings()
        } else {
            stretchMethod = .mtf
            stretchParameters = StretchParameters()
        }
        hasAppliedStretch = false
        appliedPixelMath = nil
        stretchedImage = nil
        stretchPreviewImage = nil
        invalidateStretchOutputs()
        persistProjectState()
        scheduleStretchPreview()
    }

    private func invalidateStretchOutputs() {
        correctedImage = nil
        correctedImageFileName = nil
        savedCorrection = nil
        denoisedImage = nil
        savedDenoising = nil
        sharpenedImage = nil
        savedSharpening = nil
        sharpeningHandoff = nil
    }

    private func refreshDisplayStretchPreview() async {
        guard displayAutoStretch, (0...3).contains(currentStep), let baseImage else { return }
        let index = baseImageIndex
        let name = baseImageName
        do {
            let image = try await ImageStretchProcessor.autoStretch(baseImage)
            guard displayAutoStretch, currentStep < 4, baseImageIndex == index, baseImageName == name else { return }
            displayStretchPreview = image
        } catch is CancellationError {
            return
        } catch {
            reportSharpeningError(error)
        }
    }

    private func persistStackedImage(_ image: StackImage, linearImage: LinearStackImage) async {
        let fileName = "stacked_image.tiff"
        stackedImageRotation = hasAppliedSingleRotation ? true : nil
        stackedImageFileName = nil

        do {
            try await ProjectImageCache.saveStackedImage(
                image, rotated: hasAppliedSingleRotation, named: fileName, in: projectCacheDirectoryURL())
            let persistedLinearImage = hasAppliedSingleRotation ? linearImage.rotated(clockwise: false) : linearImage
            try await ProjectImageCache.saveLinearImage(persistedLinearImage, in: projectCacheDirectoryURL())
            guard
                let mappedLinearImage = await ProjectImageCache.loadLinearImage(
                    named: ProjectImageCache.linearImageFileName, width: linearImage.width, height: linearImage.height,
                    orientation: linearImage.orientation, in: projectCacheDirectoryURL())
            else { throw ImageStretchProcessor.Failure.invalidImage }
            linearStackImage = mappedLinearImage
            stackedImageFileName = fileName
            linearImagePersisted = true
            persistedLinearOrientation = persistedLinearImage.orientation
            persistProjectState()
        } catch {
            linearImagePersisted = false
            persistProjectState()
            reportStackPersistenceError(error)
        }
    }

    private func runCorrection() async {
        guard !isProcessing, let stackedImage, !correctionMethods.isEmpty else { return }
        let input = stretchedImage ?? stackedImage
        let methods = correctionMethods
        let stars = detectedStars.filter(\.isSelected)
            .sorted { $0.brightness > $1.brightness }
            .map { CGPoint(x: $0.x, y: $0.y) }
        isProcessing = true
        isSharpening = true
        correctionProgress = 0
        statusMessage = "補正処理中..."
        defer {
            correctionProgress = nil
            isSharpening = false
            isProcessing = false
        }
        do {
            let restorationInput = restorationInput(for: methods)
            let (updates, continuation) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let task = Task {
                defer { continuation.finish() }
                return try await SharpeningProcessor.apply(
                    methods, to: input, stars: stars, restorationInput: restorationInput,
                    progress: { continuation.yield($0 * 0.95) })
            }
            let result = try await withTaskCancellationHandler {
                for await progress in updates {
                    correctionProgress = progress
                }
                return try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            canCancelProcessing = false
            correctionProgress = 0.95
            let fileName =
                correctedImageFileName == ProjectImageCache.correctedImageFileNames[0]
                ? ProjectImageCache.correctedImageFileNames[1] : ProjectImageCache.correctedImageFileNames[0]
            try await ProjectImageCache.saveImage(
                result, named: fileName, in: projectCacheDirectoryURL())
            correctedImage = result
            correctedImageFileName = fileName
            savedCorrection = .init(methods: methods, rotateClockwiseOnRestore: stackedImageRotation.map { !$0 })
            denoisedImage = nil
            savedDenoising = nil
            sharpenedImage = nil
            savedSharpening = nil
            sharpeningHandoff = nil
            persistProjectState()
            correctionProgress = 1
            statusMessage = "補正が完了しました。"
        } catch {
            if Task.isCancelled {
                statusMessage = "補正・復元をキャンセルしました。"
            } else {
                reportSharpeningError(error)
            }
        }
    }

    private func runDenoising() async {
        guard !isProcessing, let stackedImage, !denoisingMethods.isEmpty else { return }
        let methods = denoisingMethods
        let input = correctedImage ?? stretchedImage ?? stackedImage
        isProcessing = true
        isSharpening = true
        statusMessage = "ノイズ除去処理中..."
        defer {
            isSharpening = false
            isProcessing = false
        }
        do {
            let result = try await SharpeningProcessor.apply(methods, to: input)
            try Task.checkCancellation()
            canCancelProcessing = false
            try await ProjectImageCache.saveImage(
                result, named: ProjectImageCache.denoisedImageFileName, in: projectCacheDirectoryURL())
            denoisedImage = result
            savedDenoising = .init(methods: methods, rotateClockwiseOnRestore: stackedImageRotation.map { !$0 })
            sharpenedImage = nil
            savedSharpening = nil
            sharpeningHandoff = nil
            persistProjectState()
            statusMessage = "ノイズ除去が完了しました。"
        } catch {
            if Task.isCancelled {
                statusMessage = "ノイズ除去をキャンセルしました。"
            } else {
                reportSharpeningError(error)
            }
        }
    }

    private func runSharpening(externalOutput: URL? = nil) async {
        guard !isProcessing, let stackedImage, !sharpeningMethods.isEmpty else { return }
        let methods = sharpeningMethods
        isProcessing = true
        isSharpening = true
        statusMessage = "画像処理中..."
        defer {
            isSharpening = false
            isProcessing = false
        }
        do {
            let input: StackImage
            let pending: [SharpeningMethod]
            if let externalOutput {
                guard let handoff = sharpeningHandoff else { throw SharpeningProcessor.Failure.invalidExternalImage }
                input = try await SharpeningProcessor.readExternalOutput(externalOutput, matching: handoff.input)
                pending = handoff.remaining
            } else {
                input = denoisedImage ?? correctedImage ?? stretchedImage ?? stackedImage
                pending = methods
            }

            let native = pending.prefix { !$0.isExternal }
            let stars = detectedStars.filter(\.isSelected)
                .sorted { $0.brightness > $1.brightness }
                .map { CGPoint(x: $0.x, y: $0.y) }
            let result = try await SharpeningProcessor.apply(
                Array(native), to: input, stars: stars, restorationInput: restorationInput(for: Array(native)))
            try Task.checkCancellation()
            canCancelProcessing = false
            if let next = pending.dropFirst(native.count).first {
                sharpeningHandoff = SharpeningHandoff(
                    method: next, input: result, remaining: Array(pending.dropFirst(native.count + 1)))
                statusMessage = "\(next.rawValue)の処理後のTIFFを読み込んでください。"
            } else {
                sharpeningHandoff = nil
                try await ProjectImageCache.saveImage(
                    result, named: ProjectImageCache.sharpenedImageFileName, in: projectCacheDirectoryURL())
                sharpenedImage = result
                savedSharpening = .init(methods: methods, rotateClockwiseOnRestore: stackedImageRotation.map { !$0 })
                persistProjectState()
                statusMessage = "画像処理が完了しました。"
            }
        } catch {
            if Task.isCancelled {
                statusMessage = "鮮鋭化をキャンセルしました。"
            } else {
                reportSharpeningError(error)
            }
        }
    }

    private func reportSharpeningError(_ error: Error) {
        sharpeningErrorMessage = error.localizedDescription
        showingSharpeningError = true
        statusMessage = "画像処理に失敗しました: \(sharpeningErrorMessage)"
    }

    private func restorationInput(for methods: [SharpeningMethod]) -> SharpeningProcessor.RestorationInput? {
        guard methods.contains(.multiFrameRestoration) else { return nil }
        let order = stackImageOrder
        var options = starProtection
        options.excludedFrames = Set(order.indices.filter { starProtection.excludedFrames.contains(order[$0]) })
        return .init(
            images: order.map { sourceImages[$0] },
            groundBrushMask: options.freezeGround ? groundBrushMask : [],
            brushMaskResolution: Self.brushMaskResolution,
            options: options)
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
        guard !isProcessing else { return }
        guard let image = exportImage else {
            statusMessage = "保存する画像がありません"
            return
        }

        isProcessing = true
        isExporting = true
        defer {
            isExporting = false
            isProcessing = false
        }

        let permission = await requestAddOnlyPhotoPermission()
        guard permission == .authorized || permission == .limited else {
            statusMessage = "写真保存の権限がありません。設定アプリで許可してください。"
            return
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Astrux_Save_\(Self.timestampString()).heic")
        do {
            try await StackImageExporter.write(image, format: .heif, metadata: exportMetadata(as: .heif), to: tempURL)
        } catch StackImageExporter.ExportError.encodingFailed {
            statusMessage = "保存用HEIFデータの生成に失敗しました"
            return
        } catch {
            statusMessage = "保存用ファイルの作成に失敗しました: \(error.localizedDescription)"
            return
        }

        let success = await saveImageFileToPhotoLibrary(tempURL)
        statusMessage =
            success
            ? "カメラロールに保存しました"
            : "保存に失敗しました"
    }
    #endif

    private func exportPreferredFormat() {
        startExport(project.settings.defaultExportFormat)
    }

    private func startExport(_ format: ExportFormat) {
        Task { await exportCurrentImage(as: format) }
    }

    private func exportCurrentImage(as format: ExportFormat) async {
        guard !isProcessing else { return }
        guard let image = exportImage else {
            statusMessage = "書き出す画像がありません"
            return
        }

        let fileName = "Astrux_\(Self.timestampString()).\(format.fileExtension)"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.allowedContentTypes = [format.contentType]
        guard panel.runModal() == .OK, let exportURL = panel.url else { return }
        #else
        let exportURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        #endif

        isProcessing = true
        isExporting = true
        defer {
            isExporting = false
            isProcessing = false
        }

        do {
            try await StackImageExporter.write(
                image, format: format, metadata: exportMetadata(as: format), to: exportURL)
            #if os(macOS)
            statusMessage = "\(format.displayName)を書き出しました。"
            #else
            shareItem = ExportShareItem(url: exportURL)
            statusMessage = "\(format.displayName)を書き出しました。共有先を選んでください。"
            #endif
        } catch StackImageExporter.ExportError.encodingFailed {
            reportExportError("\(format.displayName)書き出しに失敗しました")
        } catch {
            reportExportError("ファイルの作成に失敗しました: \(error.localizedDescription)")
        }
    }

    private func reportExportError(_ message: String) {
        #if os(macOS)
        showFileError(message)
        #else
        statusMessage = message
        #endif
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
                    sourceImages[index].rotated(clockwise: !shouldRotateBack)
                }
                didRotateAnyImage = true
            }

            if didRotateAnyImage {
                // 星検出stepのoverviewを維持するため、検出座標も同方向へ回転する。
                detectedStars = ProjectEditorState.rotatedDetectedStars(detectedStars, clockwise: !shouldRotateBack)
                clearStarSelectionHistory()
                manualGroundPoints = Array(repeating: 0.62, count: Self.groundPointCount)
                verticalAdjustment = 0

                // 回転時もoverviewが消えないようにブラシマスクを画像と同方向へ回す。
                groundBrushMask = ProjectEditorState.rotatedBrushMask(
                    groundBrushMask, resolution: Self.brushMaskResolution, clockwise: !shouldRotateBack)
                clearBrushHistory()
                refreshBrushOverlayImage()
            }
        }

        if let stackedImage {
            self.stackedImage = autoreleasepool {
                stackedImage.rotated(clockwise: !shouldRotateBack)
            }
            stackedImageRotation = if stackedImageRotation == nil { !shouldRotateBack } else { nil }
            linearStackImage = linearStackImage?.rotated(clockwise: !shouldRotateBack)
            stretchPreviewImage = stretchPreviewImage?.rotated(clockwise: !shouldRotateBack)
            stretchedImage = stretchedImage?.rotated(clockwise: !shouldRotateBack)
            sharpenedImage = sharpenedImage?.rotated(clockwise: !shouldRotateBack)
            correctedImage = correctedImage?.rotated(clockwise: !shouldRotateBack)
            denoisedImage = denoisedImage?.rotated(clockwise: !shouldRotateBack)
            sharpeningHandoff = nil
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
