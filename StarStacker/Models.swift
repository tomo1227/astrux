//
//  Models.swift
//  StarStacker
//

import SwiftUI
import Combine
import PhotosUI
import UniformTypeIdentifiers

enum StackMode: String, CaseIterable, Identifiable, Codable {
    case maximum = "Lighten (星優先)"
    case mean = "Mean (ノイズ低減)"

    var id: String { rawValue }
}

struct StarPoint {
    let x: Float
    let y: Float
    let brightness: Float
}

struct Transform {
    let dx: Float
    let dy: Float
    let rotation: Float

    static let identity = Transform(dx: 0, dy: 0, rotation: 0)
}

enum ExportFormat: String, CaseIterable, Identifiable, Codable {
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

enum GroundBrushMode: String, CaseIterable, Identifiable, Codable {
    case paintGround = "地上を塗る"
    case erase = "消しゴム"

    var id: String { rawValue }
}

struct ProjectSettings: Codable {
    var idealSnrGain: Double = 8.0
    var defaultStackMode: StackMode = .mean
    var defaultProtectForeground: Bool = true
    var defaultUseAutoGroundDetection: Bool = true
    var defaultExportFormat: ExportFormat = .heif
}

struct AppSettings: Codable {
    var maxImportSelectionCount: Int = 100
    var showAdvancedMetrics: Bool = true
    var showStatusMessageInEditor: Bool = true
    var defaultProjectNamePrefix: String = "プロジェクト"
    var confirmBeforeDeletingProject: Bool = true
}

struct ProjectEditorState: Codable {
    var hasSavedSession: Bool = false
    var selectedAssetIdentifiers: [String] = []
    var cachedImageFileNames: [String] = []
    var sourceImageNames: [String] = []
    var detectedStars: [DetectedStarState] = []
    var starDetectionSensitivity: Double = 0.55
    var showStarOverview: Bool = true
    var stackMode: StackMode = .mean
    var baseImageIndex: Int = 0
    var protectForeground: Bool = true
    var useAutoGroundDetection: Bool = true
    var showOverview: Bool = true
    var currentStep: Int = 0
    var brushMode: GroundBrushMode = .paintGround
    var brushSize: Double = 0.06
    var brushStrength: Double = 0.9
    var groundBrushMask: [UInt8] = []
    var manualGroundPoints: [Double] = []
    var verticalAdjustment: Double = 0.00
    var showBeforeAfter: Bool = true
    var beforeAfterSplit: Double = 0.5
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
        editorState = try container.decodeIfPresent(ProjectEditorState.self, forKey: .editorState) ?? ProjectEditorState()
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
        let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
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
           let decodedAppSettings = try? decoder.decode(AppSettings.self, from: appData) {
            appSettings = decodedAppSettings
        } else {
            appSettings = AppSettings()
        }

        if let projectsData = UserDefaults.standard.data(forKey: projectsKey),
           let decodedProjects = try? decoder.decode([StackProject].self, from: projectsData) {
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
