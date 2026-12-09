//
//  Models.swift
//  StarStacker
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
    case weightedMean

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mean: return "mean"
        case .median: return "median"
        case .max: return "max"
        case .percentile: return "percentile(p)"
        case .sigmaClipMean: return "sigma_clip_mean"
        case .weightedMean: return "weighted_mean"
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
        case .weightedMean:
            return "背景の明るさが基準フレームに近い画像を優先して平均化。"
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
        case .weightedMean:
            return "I = Σ(w_i * F_i) / Σw_i"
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
    // Step2で星オーバーレイを手動編集する機能。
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

struct ProjectEditorState: Codable {
    nonisolated struct SavedSharpening: Codable, Equatable {
        let methods: [SharpeningMethod]
        let rotateClockwiseOnRestore: Bool?
    }

    var hasSavedSession: Bool = false
    var selectedAssetIdentifiers: [String] = []
    var cachedImageFileNames: [String] = []
    var stackedImageFileName: String? = nil
    var sourceImageNames: [String] = []
    var hasAppliedSingleRotation: Bool?
    var detectedStars: [DetectedStarState] = []
    // 現在は --max-dimension 相当の値を保存する。
    var starDetectionSensitivity: Double = 1536
    // 最後に星検出を実行したときの解像度。
    var lastDetectedStarMaxDimension: Double?
    // Step1(星検出) のタップ適用モードと半径。
    var starTapSelectionMode: StarTapSelectionMode = .deselect
    var starTapSelectionRadius: Double = 12
    var showStarOverview: Bool = true
    var stackMode: StackMode = .mean
    var groundStackMode: StackMode? = .median
    var blendPolicy: BlendPolicy? = .alphaBlend
    var beginnerPreset: BeginnerPreset? = .astroBalanced
    var selectedCustomPresetID: UUID?
    var percentileValue: Double? = 0.85
    var sigmaClipSigma: Double? = 2.5
    var weightedStarBoost: Double? = 1.3
    var featherRadius: Double? = 0.018
    var exposureCompensation: Double? = 0.35
    var baseImageIndex: Int = 0
    var protectForeground: Bool = true
    var showOverview: Bool = true
    var currentStep: Int = 0
    var sharpeningMethods: [SharpeningMethod]?
    var savedSharpening: SavedSharpening?
    var starProtection: StarProtection?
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

struct DetectedStarState: Codable, Identifiable {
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

    private let projectsKey = "StarStacker.projects.v1"
    private let appSettingsKey = "StarStacker.appSettings.v1"
    private var isHydrating = false

    init() {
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

        let decoder = JSONDecoder()

        if let appData = UserDefaults.standard.data(forKey: appSettingsKey),
            let decodedAppSettings = try? decoder.decode(AppSettings.self, from: appData)
        {
            appSettings = decodedAppSettings
        } else {
            appSettings = AppSettings()
        }

        if let projectsData = UserDefaults.standard.data(forKey: projectsKey),
            let decodedProjects = try? decoder.decode([StackProject].self, from: projectsData)
        {
            projects = decodedProjects
        } else {
            projects = []
        }
    }

    private func persistProjects() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(projects) else { return }
        UserDefaults.standard.set(data, forKey: projectsKey)
    }

    private func persistAppSettings() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(appSettings) else { return }
        UserDefaults.standard.set(data, forKey: appSettingsKey)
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
