//
//  Models.swift
//  Astrux
//

import Combine
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

enum StackMode: String, CaseIterable, Identifiable, Codable {
    case mean
    case median
    case max
    case percentile
    case sigmaClipMean
    case kappaSigmaClipping
    case weightedMean
    case drizzleIntegration
    case minHorizonNoise
    case maxHorizonAccuracy
    case sum
    case min
    case percentileClipMean
    case madClipMean
    case medianSigmaClipMean
    case winsorizedSigmaClipMean
    case linearFitClipMean
    case generalizedESDMean

    var id: String { rawValue }

    nonisolated func skySampling(using sampling: StarProtection.Sampling) -> StarProtection.Sampling {
        guard self == .drizzleIntegration, sampling.scale == 1 else { return sampling }
        return .drizzle2
    }

    var supportsSkyFrameWeighting: Bool {
        self == .mean || self == .weightedMean || self == .drizzleIntegration
    }

    nonisolated var horizonOverride: StarProtection.Horizon? {
        switch self {
        case .minHorizonNoise: .noise
        case .maxHorizonAccuracy: .accuracy
        default: nil
        }
    }

    nonisolated var isSkyOnly: Bool {
        self == .drizzleIntegration || horizonOverride != nil
    }

    nonisolated var usesSigmaClipping: Bool {
        switch self {
        case .sigmaClipMean, .kappaSigmaClipping, .minHorizonNoise, .maxHorizonAccuracy,
            .madClipMean, .medianSigmaClipMean, .winsorizedSigmaClipMean, .linearFitClipMean:
            true
        default:
            false
        }
    }

    var displayName: String {
        switch self {
        case .mean: return "mean"
        case .median: return "median"
        case .max: return "max"
        case .percentile: return "percentile(p)"
        case .sigmaClipMean: return "sigma_clip_mean"
        case .kappaSigmaClipping: return "Kappa-Sigma Clipping"
        case .weightedMean: return "weighted_mean"
        case .drizzleIntegration: return "Drizzle Integration"
        case .minHorizonNoise: return "Min Horizon Noise"
        case .maxHorizonAccuracy: return "Max Horizon Accuracy"
        case .sum: return "Sum"
        case .min: return "Pixel Minimum"
        case .percentileClipMean: return "Average + Percentile Clipping"
        case .madClipMean: return "Average + MAD Clipping"
        case .medianSigmaClipMean: return "Average + Median Sigma Clipping"
        case .winsorizedSigmaClipMean: return "Average + Winsorized Sigma Clipping"
        case .linearFitClipMean: return "Average + Linear Fit Clipping"
        case .generalizedESDMean: return "Average + Generalized ESD"
        }
    }

    var featureSummary: String {
        switch self {
        case .mean:
            return "平均化でランダムノイズを減らす基本手法。"
        case .median:
            return "外れ値に強く、飛行機や衛星の線を抑えやすい。"
        case .max:
            return "明るい信号を優先し、淡い星雲を強調しやすい。"
        case .percentile:
            return "上位p分位を使って強調と外れ値耐性を調整できる。"
        case .sigmaClipMean:
            return "σクリップ後の平均で外れ値除去と低ノイズを両立。"
        case .kappaSigmaClipping:
            return "平均からの偏差で外れ値を反復除外し、残った画素を平均化。"
        case .weightedMean:
            return "ノイズの少ない画像ほど重くして平均化。"
        case .drizzleIntegration:
            return "写真間のサブピクセルのずれを利用し、空をより細かい画素格子に再構成。"
        case .minHorizonNoise:
            return "外れ値除外後にトリム平均し、地平線を広くなじませてノイズを抑える。"
        case .maxHorizonAccuracy:
            return "外れ値除外後にトリム平均し、地平線付近で星の重複を抑える。"
        case .sum:
            return "有効な画素値を足し合わせる。表示・書き出し範囲を超える明部は白飛びする場合がある。"
        case .min:
            return "同じ位置の有効な画素値のうち、最も暗い値を残す。"
        case .percentileClipMean:
            return "中央値から一定の割合を超えて離れた値を除き、残りを平均する。"
        case .madClipMean:
            return "中央値からの絶対偏差の中央値でばらつきを推定し、外れ値を除いて平均する。"
        case .medianSigmaClipMean:
            return "外れ値を除かず中央値で置き換えてから平均する。"
        case .winsorizedSigmaClipMean:
            return "極端な値を丸めてばらつきを推定し、元の値から外れ値を除いて平均する。"
        case .linearFitClipMean:
            return "画素値を暗い順に並べ、当てはめた直線から離れる値を除いて平均する。"
        case .generalizedESDMean:
            return "正規分布を仮定した検定で外れ値を最大20%まで除いて平均する。"
        }
    }

    var pseudoFormula: String {
        switch self {
        case .mean:
            return "I = (1/N) * Σ F_i"
        case .median:
            return "I = median(F_1 ... F_N)"
        case .max:
            return "I = max(F_1 ... F_N)"
        case .percentile:
            return "I = percentile(F_1 ... F_N, p)"
        case .sigmaClipMean:
            return "S = {F_i | |F_i-median(S)| <= kσ} (反復), I = mean(S)"
        case .kappaSigmaClipping:
            return "S = {F_i | |F_i-mean(S)| <= kσ} (反復), I = mean(S)"
        case .weightedMean:
            return "I = Σ(w_i * F_i) / Σw_i"
        case .drizzleIntegration:
            return "I = Σ(A_i * w_i * F_i) / Σ(A_i * w_i)"
        case .minHorizonNoise, .maxHorizonAccuracy:
            return "S = sigma_clip(F), I = trimmed_mean(S, P25...P75)"
        case .sum: return "I = Σ F_i"
        case .min: return "I = min(F_1 ... F_N)"
        case .percentileClipMean: return "I = mean({F_i | |F_i-M| <= w|M|})"
        case .madClipMean: return "I = mean(MAD_clip(F))"
        case .medianSigmaClipMean: return "I = mean(sigma_replace_with_median(F))"
        case .winsorizedSigmaClipMean: return "I = mean(winsorized_sigma_clip(F))"
        case .linearFitClipMean: return "I = mean(linear_fit_clip(F))"
        case .generalizedESDMean: return "I = mean(ESD_clip(F))"
        }
    }
}

enum BlendPolicy: String, CaseIterable, Identifiable, Codable {
    case hardMask
    case alphaBlend
    case featherBlend
    case exposureMerge
    case luminanceGuidedBlend

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hardMask: return "hard_mask"
        case .alphaBlend: return "alpha_blend"
        case .featherBlend: return "feather_blend"
        case .exposureMerge: return "exposure_merge"
        case .luminanceGuidedBlend: return "luminance_guided_blend"
        }
    }

    var featureSummary: String {
        switch self {
        case .hardMask:
            return "境界を固定して空と地上を厳密に分離。"
        case .alphaBlend:
            return "一定アルファで自然に接続。"
        case .featherBlend:
            return "境界ぼかしで繋ぎ目を目立たなくする。"
        case .exposureMerge:
            return "空と地上の露出差をならして合成。"
        case .luminanceGuidedBlend:
            return "空の輝度に応じて空と地上の境界だけをなじませる。"
        }
    }
}

enum BeginnerPreset: String, CaseIterable, Identifiable, Codable {
    case milkyWayEmphasis
    case noiseMinimum
    case astroBalanced
    case landscapePriority

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .milkyWayEmphasis: return "天の川強調"
        case .noiseMinimum: return "ノイズ最小化"
        case .astroBalanced: return "天体写真バランス型"
        case .landscapePriority: return "地上風景重視"
        }
    }

    var recommendation: PresetRecommendation {
        switch self {
        case .milkyWayEmphasis:
            return PresetRecommendation(
                skyStackMode: .weightedMean,
                groundStackMode: .median,
                blendPolicy: .luminanceGuidedBlend,
                percentile: 0.88,
                sigmaClipSigma: 2.6,
                weightedStarBoost: 1.55,
                featherRadius: 0.016,
                exposureCompensation: 0.45
            )
        case .noiseMinimum:
            return PresetRecommendation(
                skyStackMode: .sigmaClipMean,
                groundStackMode: .sigmaClipMean,
                blendPolicy: .featherBlend,
                percentile: 0.80,
                sigmaClipSigma: 2.2,
                weightedStarBoost: 1.15,
                featherRadius: 0.022,
                exposureCompensation: 0.30
            )
        case .astroBalanced:
            return PresetRecommendation(
                skyStackMode: .mean,
                groundStackMode: .median,
                blendPolicy: .alphaBlend,
                percentile: 0.85,
                sigmaClipSigma: 2.5,
                weightedStarBoost: 1.30,
                featherRadius: 0.018,
                exposureCompensation: 0.35
            )
        case .landscapePriority:
            return PresetRecommendation(
                skyStackMode: .median,
                groundStackMode: .mean,
                blendPolicy: .hardMask,
                percentile: 0.75,
                sigmaClipSigma: 2.3,
                weightedStarBoost: 1.05,
                featherRadius: 0.012,
                exposureCompensation: 0.22
            )
        }
    }
}

struct PresetRecommendation: Codable {
    let skyStackMode: StackMode
    let groundStackMode: StackMode
    let blendPolicy: BlendPolicy
    let percentile: Double
    let sigmaClipSigma: Double
    let weightedStarBoost: Double
    let featherRadius: Double
    let exposureCompensation: Double
    /// Nil when the limits are the defaults, including presets saved before they could be changed.
    var rejection: StackRejectionParameters?
}

extension PresetRecommendation: Equatable {}

struct UserStackPreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var recommendation: PresetRecommendation
    var createdAt: Date = Date()
}

enum DefaultPresetSource: String, Codable, CaseIterable, Identifiable {
    case beginner
    case custom

    var id: String { rawValue }
}

// Add-on実装に備えた拡張ポイント。現時点では組み込みアルゴリズムのみ返す。
enum AlgorithmRegistry {
    static let builtInStackPolicies: [StackMode] = StackMode.allCases
    static let builtInBlendPolicies: [BlendPolicy] = BlendPolicy.allCases

    static func availableStackPolicies(addons: [StackMode] = []) -> [StackMode] {
        builtInStackPolicies + addons
    }

    static func availableBlendPolicies(addons: [BlendPolicy] = []) -> [BlendPolicy] {
        builtInBlendPolicies + addons
    }
}

nonisolated struct StarPoint: Sendable {
    let x: Float
    let y: Float
    let brightness: Float
}

nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg
    case heif
    case tiff
    case psd

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heif: return "heic"
        case .tiff: return "tiff"
        case .psd: return "psd"
        }
    }

    var contentType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .heif: .heic
        case .tiff: .tiff
        case .psd: UTType(importedAs: "com.adobe.photoshop-image", conformingTo: .image)
        }
    }

    var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heif: return "HEIF"
        case .tiff: return "TIFF"
        case .psd: return "PSD"
        }
    }
}

struct ExportShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct GroundEstimate {
    let points: [Double]
}

enum StarTapSelectionMode: String, CaseIterable, Identifiable, Codable {
    case select
    case deselect

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .select:
            return "選択"
        case .deselect:
            return "削除"
        }
    }
}

enum GroundBrushMode: String, CaseIterable, Identifiable, Codable {
    case paintGround = "地上を塗る"
    case erase = "消しゴム"

    var id: String { rawValue }
}

struct ProjectSettings: Codable {
    var idealSnrGain: Double = 8.0
    var defaultStackMode: StackMode = .mean
    var defaultGroundStackMode: StackMode? = .median
    var defaultBlendPolicy: BlendPolicy? = .alphaBlend
    var defaultBeginnerPreset: BeginnerPreset? = .astroBalanced
    var defaultProtectForeground: Bool = true
    var defaultExportFormat: ExportFormat = .heif
}

struct AppSettings: Codable {
    var maxImportSelectionCount: Int = 100
    // 星検出DoGの既定max-dimension（Rust CLIの --max-dimension 相当）。
    var defaultStarDetectionMaxDimension: Double = 1536
    // Keep the legacy setting so older app versions can read saved settings.
    var enableStarOverviewTapSelection: Bool = false
    var showAdvancedMetrics: Bool = true
    var showStatusMessageInEditor: Bool = true
    var defaultProjectNamePrefix: String = "プロジェクト"
    var confirmBeforeDeletingProject: Bool = true
    var customStackPresets: [UserStackPreset] = []
    var defaultPresetSource: DefaultPresetSource = .beginner
    var defaultBeginnerPreset: BeginnerPreset = .astroBalanced
    var defaultCustomPresetID: UUID?
}

nonisolated enum AlignmentStarCountPreset: String, Codable, CaseIterable, Identifiable {
    case fast
    case standard
    case highQuality
    case maximum

    static let minimumStarCount = 6
    static let maximumStarCount = 300

    var id: Self { self }

    var displayName: String {
        switch self {
        case .fast: "高速"
        case .standard: "標準"
        case .highQuality: "高精度"
        case .maximum: "最高精度"
        }
    }

    var resolvedCount: Int {
        switch self {
        case .fast: 30
        case .standard: 80
        case .highQuality: 150
        case .maximum: Self.maximumStarCount
        }
    }
}

nonisolated enum AlignmentLeastSquaresSolver: String, Codable, CaseIterable, Identifiable, Sendable {
    case qr
    case svd
    case normalEquations

    var id: Self { self }

    var displayName: String {
        switch self {
        case .qr: "QR Decomposition"
        case .svd: "SVD"
        case .normalEquations: "Normal Equations"
        }
    }
}

struct ProjectEditorState: Codable {
    #if os(macOS)
    static let starTapSelectionRadiusRange: ClosedRange<Double> = 4...96
    static let defaultStarTapSelectionRadius = 60.0
    #else
    static let starTapSelectionRadiusRange: ClosedRange<Double> = 4...48
    static let defaultStarTapSelectionRadius = 12.0
    #endif

    nonisolated struct SavedSharpening: Codable, Equatable {
        let methods: [SharpeningMethod]
        let rotateClockwiseOnRestore: Bool?
    }

    var hasSavedSession: Bool = false
    var selectedAssetIdentifiers: [String] = []
    var cachedImageFileNames: [String] = []
    var stackedImageFileName: String? = nil
    var linearImageFileName: String? = nil
    var linearImageWidth: Int?
    var linearImageHeight: Int?
    var linearImageOrientation: UInt32?
    var stretchMethod: StretchMethod?
    var stretchParameters: StretchParameters?
    var hasAppliedStretch: Bool?
    var displayAutoStretch: Bool?
    var sourceImageNames: [String] = []
    var hasAppliedSingleRotation: Bool?
    var detectedStars: [DetectedStarState] = []
    var alignmentStarCountPreset: AlignmentStarCountPreset?
    var alignmentLeastSquaresSolver: AlignmentLeastSquaresSolver?
    // 現在は --max-dimension 相当の値を保存する。
    var starDetectionSensitivity: Double = 1536
    var starDetectionPercentage: Double?
    // 最後に星検出を実行したときの解像度。
    var lastDetectedStarMaxDimension: Double?
    // Step1(星検出) のタップ適用モードと半径。
    var starTapSelectionMode: StarTapSelectionMode = .deselect
    #if os(macOS)
    var starTapSelectionRadius: Double = 60
    #else
    var starTapSelectionRadius: Double = 12
    #endif
    var restoredStarTapSelectionRadius: Double {
        min(
            max(starTapSelectionRadius, Self.starTapSelectionRadiusRange.lowerBound),
            Self.starTapSelectionRadiusRange.upperBound
        )
    }
    var showStarOverview: Bool = true
    var stackMode: StackMode = .mean
    var groundStackMode: StackMode? = .median
    var blendPolicy: BlendPolicy? = .alphaBlend
    var beginnerPreset: BeginnerPreset? = .astroBalanced
    var selectedCustomPresetID: UUID?
    var percentileValue: Double? = 0.85
    var sigmaClipSigma: Double? = 2.5
    var stackRejection: StackRejectionParameters?
    var weightedStarBoost: Double? = 1.3
    var featherRadius: Double? = 0.018
    var exposureCompensation: Double? = 0.35
    var baseImageIndex: Int = 0
    var protectForeground: Bool = true
    var showOverview: Bool = true
    var currentStep: Int = 0
    var correctionMethods: [SharpeningMethod]?
    var savedCorrection: SavedSharpening?
    var correctedImageFileName: String?
    var sharpeningMethods: [SharpeningMethod]?
    var savedSharpening: SavedSharpening?
    var denoisingMethods: [SharpeningMethod]?
    var savedDenoising: SavedSharpening?
    var starProtection: StarProtection?
    var groundDetectionModel: GroundDetectionModel?
    var sam3InputResolution: SAM3InputResolution?
    var brushMode: GroundBrushMode = .paintGround
    var brushSize: Double = 0.06
    var brushStrength: Double = 0.9
    var groundBrushMask: [UInt8] = []
    var manualGroundPoints: [Double] = []
    var verticalAdjustment: Double = 0.00
    var showBeforeAfter: Bool = true
    var beforeAfterSplit: Double = 0.5

    func restoredInOriginalOrientation(brushMaskResolution: Int) -> Self {
        guard hasAppliedSingleRotation == true else { return self }
        var restored = self
        restored.hasAppliedSingleRotation = false
        restored.detectedStars = Self.rotatedDetectedStars(detectedStars, clockwise: false)
        restored.groundBrushMask = Self.rotatedBrushMask(
            groundBrushMask, resolution: brushMaskResolution, clockwise: false)
        restored.manualGroundPoints = []
        restored.verticalAdjustment = 0
        return restored
    }

    static func rotatedDetectedStars(_ stars: [DetectedStarState], clockwise: Bool) -> [DetectedStarState] {
        stars.map { star in
            var rotated = star
            rotated.x = min(max(clockwise ? 1 - star.y : star.y, 0), 1)
            rotated.y = min(max(clockwise ? star.x : 1 - star.x, 0), 1)
            return rotated
        }
    }

    static func rotatedBrushMask(_ mask: [UInt8], resolution: Int, clockwise: Bool) -> [UInt8] {
        guard resolution > 0, mask.count == resolution * resolution else { return mask }
        var rotated = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<resolution {
            for x in 0..<resolution {
                let nx = clockwise ? resolution - 1 - y : y
                let ny = clockwise ? x : resolution - 1 - x
                rotated[ny * resolution + nx] = mask[y * resolution + x]
            }
        }
        return rotated
    }
}

struct DetectedStarState: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var x: Double
    var y: Double
    var brightness: Double
    var isSelected: Bool
}

struct StackProject: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var notes: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var settings: ProjectSettings = ProjectSettings()
    var editorState: ProjectEditorState = ProjectEditorState()

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case notes
        case createdAt
        case updatedAt
        case settings
        case editorState
    }

    init(
        id: UUID = UUID(),
        name: String,
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        settings: ProjectSettings = ProjectSettings(),
        editorState: ProjectEditorState = ProjectEditorState()
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.settings = settings
        self.editorState = editorState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        settings = try container.decodeIfPresent(ProjectSettings.self, forKey: .settings) ?? ProjectSettings()
        editorState =
            try container.decodeIfPresent(ProjectEditorState.self, forKey: .editorState) ?? ProjectEditorState()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(notes, forKey: .notes)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(settings, forKey: .settings)
        try container.encode(editorState, forKey: .editorState)
    }

    static func makeDefault(name: String = "My Project") -> StackProject {
        StackProject(name: name)
    }
}

@MainActor
final class ProjectStore: ObservableObject {
    @Published var projects: [StackProject] = [] {
        didSet {
            if isHydrating { return }
            persistProjects()
        }
    }

    @Published var appSettings: AppSettings = AppSettings() {
        didSet {
            if isHydrating { return }
            persistAppSettings()
        }
    }

    private let projectsKey = "Astrux.projects.v1"
    private let appSettingsKey = "Astrux.appSettings.v1"
    private let defaults: UserDefaults
    private var isHydrating = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hydrate()
    }

    func addProject(named name: String? = nil, seedSettings: ProjectSettings? = nil) {
        let prefix = appSettings.defaultProjectNamePrefix
        let resolvedName =
            (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "\(prefix)\(projects.count)"

        var project = StackProject.makeDefault(name: resolvedName)
        if let seedSettings {
            project.settings = seedSettings
        }
        projects.insert(project, at: 0)
    }

    func duplicateProject(_ project: StackProject) {
        var copy = project
        copy.id = UUID()
        copy.name = "\(project.name) Copy"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        projects.insert(copy, at: 0)
    }

    func deleteProjects(at offsets: IndexSet) {
        projects.remove(atOffsets: offsets)
    }

    func touchProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].updatedAt = Date()
    }

    private func hydrate() {
        isHydrating = true
        defer { isHydrating = false }

        if let savedSettings = load(AppSettings.self, key: appSettingsKey) {
            appSettings = savedSettings
        }
        if let savedProjects = load([StackProject].self, key: projectsKey) {
            projects = savedProjects
        }
    }

    private func load<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func persistProjects() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(projects) else { return }
        defaults.set(data, forKey: projectsKey)
    }

    private func persistAppSettings() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(appSettings) else { return }
        defaults.set(data, forKey: appSettingsKey)
    }
}

struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let tempDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

            let targetURL = tempDirectory.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: targetURL)
            return PickedImageFile(url: targetURL)
        }
    }
}
