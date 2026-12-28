import Foundation
import Testing

@testable import Astrux

struct ProjectEditorStateTests {
    @Test(arguments: [
        ("Min Horizon Noise", "境界をなじませる"),
        ("Max Horizon Accuracy", "境界をはっきり分ける"),
    ])
    func restoresHorizonWithUpdatedDisplayName(saved: String, displayName: String) throws {
        let data = try JSONEncoder().encode(saved)
        let horizon = try JSONDecoder().decode(StarProtection.Horizon.self, from: data)
        #expect(horizon.displayName == displayName)
        #expect(try JSONDecoder().decode(String.self, from: JSONEncoder().encode(horizon)) == saved)
    }

    @MainActor
    @Test(arguments: [nil, .skyWater, .sam3] as [GroundDetectionModel?])
    func preservesGroundDetectionModelAndReadsLegacyState(model: GroundDetectionModel?) throws {
        var state = ProjectEditorState()
        state.groundDetectionModel = model
        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        #expect(restored.groundDetectionModel == model)
    }

    @MainActor
    @Test(arguments: [nil, .small, .medium, .full] as [SAM3InputResolution?])
    func preservesSAM3InputResolutionAndReadsLegacyState(size: SAM3InputResolution?) throws {
        var state = ProjectEditorState()
        state.sam3InputResolution = size
        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        #expect(restored.sam3InputResolution == size)
    }

    @MainActor
    @Test func preservesDetectionPercentageAndReadsLegacyState() throws {
        var state = ProjectEditorState()
        state.starDetectionSensitivity = 1536
        let legacy = try JSONEncoder().encode(state)
        let restoredLegacy = try JSONDecoder().decode(ProjectEditorState.self, from: legacy)
        #expect(restoredLegacy.starDetectionPercentage == nil)
        #expect(restoredLegacy.starDetectionSensitivity == 1536)

        state.starDetectionPercentage = 75
        state.starDetectionSensitivity = 90
        let updated = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: updated)
        #expect(restored.starDetectionPercentage == 75)
        #expect(restored.starDetectionSensitivity == 90)
    }

    @Test func resolvesAlignmentStarCountPresets() {
        #expect(AlignmentStarCountPreset.fast.resolvedCount == 30)
        #expect(AlignmentStarCountPreset.standard.resolvedCount == 80)
        #expect(AlignmentStarCountPreset.highQuality.resolvedCount == 150)
        #expect(AlignmentStarCountPreset.maximum.resolvedCount == 300)
    }

    @MainActor
    @Test func preservesAlignmentStarCountSettingsAndReadsMissingValues() throws {
        var state = ProjectEditorState()
        state.alignmentStarCountPreset = .highQuality
        state.alignmentLeastSquaresSolver = .svd
        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        #expect(restored.alignmentStarCountPreset == .highQuality)
        #expect(restored.alignmentLeastSquaresSolver == .svd)

        var legacyJSON = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacyJSON.removeValue(forKey: "alignmentStarCountPreset")
        legacyJSON.removeValue(forKey: "alignmentLeastSquaresSolver")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let legacy = try JSONDecoder().decode(ProjectEditorState.self, from: legacyData)
        #expect(legacy.alignmentStarCountPreset == nil)
        #expect(legacy.alignmentLeastSquaresSolver == nil)
    }

    #if os(macOS)
    @MainActor
    @Test(arguments: [
        (2.0, 4.0), (48.0, 48.0), (72.0, 72.0), (96.0, 96.0), (120.0, 96.0),
    ])
    func restoresStarSelectionRadius(saved: Double, expected: Double) throws {
        var state = ProjectEditorState()
        state.starTapSelectionRadius = saved
        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        #expect(restored.restoredStarTapSelectionRadius == expected)
    }
    #endif

    @MainActor
    @Test func preservesKappaSigmaStackPoliciesAndThreshold() throws {
        var state = ProjectEditorState()
        state.stackMode = .kappaSigmaClipping
        state.groundStackMode = .kappaSigmaClipping
        state.sigmaClipSigma = 1.8
        #expect(state.stackRejection == nil)
        state.stackRejection = StackRejectionParameters(percentileClipWidth: 0.35, linearFitFactor: 6)

        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        #expect(restored.stackMode == .kappaSigmaClipping)
        #expect(restored.groundStackMode == .kappaSigmaClipping)
        #expect(restored.sigmaClipSigma == 1.8)
        #expect(restored.stackRejection == state.stackRejection)
    }

    @MainActor
    @Test func readsPresetsSavedBeforeRejectionLimitsCouldBeChanged() throws {
        let preset = BeginnerPreset.astroBalanced.recommendation
        let data = try JSONEncoder().encode(preset)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["rejection"] == nil)
        #expect(try JSONDecoder().decode(PresetRecommendation.self, from: data) == preset)
        #expect(
            try JSONDecoder().decode(StackRejectionParameters.self, from: Data("{}".utf8))
                == StackRejectionParameters())
    }

    @MainActor
    @Test func preservesSharpeningOrderAndAcceptsOlderProjects() throws {
        var state = ProjectEditorState()
        let legacy = try JSONEncoder().encode(state)
        let restoredLegacy = try JSONDecoder().decode(ProjectEditorState.self, from: legacy)
        #expect(restoredLegacy.sharpeningMethods == nil)
        #expect(restoredLegacy.savedSharpening == nil)
        #expect(restoredLegacy.denoisingMethods == nil)
        #expect(restoredLegacy.savedDenoising == nil)
        #expect(restoredLegacy.correctionMethods == nil)
        #expect(restoredLegacy.savedCorrection == nil)
        #expect(restoredLegacy.correctedImageFileName == nil)
        #expect(restoredLegacy.stackedImageFileName == nil)
        state.sharpeningMethods = [.wiener, .nonLocalMeans, .blurXTerminator, .waveletDenoise]
        state.savedSharpening = .init(methods: [.unsharp, .wiener], rotateClockwiseOnRestore: false)
        state.denoisingMethods = [.bm3d, .waveletDenoise]
        state.savedDenoising = .init(methods: [.bm3d], rotateClockwiseOnRestore: true)
        state.stackedImageFileName = "stacked_image.tiff"
        state.correctionMethods = [.radialComa, .nonLocalMeans]
        state.savedCorrection = .init(methods: [.radialComa], rotateClockwiseOnRestore: true)
        state.correctedImageFileName = ProjectImageCache.correctedImageFileNames[0]
        let updated = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: updated)
        #expect(restored.sharpeningMethods == state.sharpeningMethods)
        #expect(restored.savedSharpening == state.savedSharpening)
        #expect(restored.denoisingMethods == state.denoisingMethods)
        #expect(restored.savedDenoising == state.savedDenoising)
        #expect(restored.stackedImageFileName == state.stackedImageFileName)
        #expect(restored.correctionMethods == state.correctionMethods)
        #expect(restored.savedCorrection == state.savedCorrection)
        #expect(restored.correctedImageFileName == state.correctedImageFileName)
    }

    @MainActor
    @Test func acceptsProjectStateWithoutStretchSettings() throws {
        let encoded = try JSONEncoder().encode(ProjectEditorState())
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "linearImageFileName")
        object.removeValue(forKey: "linearImageWidth")
        object.removeValue(forKey: "linearImageHeight")
        object.removeValue(forKey: "linearImageOrientation")
        object.removeValue(forKey: "stretchMethod")
        object.removeValue(forKey: "stretchParameters")
        object.removeValue(forKey: "hasAppliedStretch")
        object.removeValue(forKey: "displayAutoStretch")
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: legacy)
        #expect(restored.linearImageFileName == nil)
        #expect(restored.stretchMethod == nil)
        #expect(restored.stretchParameters == nil)
        #expect(restored.hasAppliedStretch == nil)
        #expect(restored.displayAutoStretch == nil)
    }

    @MainActor
    struct ProjectStoreTests {
        @Test func persistsProjectsAndSettingsUsingAstruxKeys() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let store = ProjectStore(defaults: defaults)
            let project = StackProject.makeDefault(name: "Astrux project")
            store.projects = [project]
            store.appSettings.defaultProjectNamePrefix = "Astrux"

            #expect(defaults.data(forKey: "Astrux.projects.v1") != nil)
            #expect(defaults.data(forKey: "Astrux.appSettings.v1") != nil)
            #expect(defaults.object(forKey: "StarStacker.projects.v1") == nil)
            #expect(defaults.object(forKey: "StarStacker.appSettings.v1") == nil)

            let reloaded = ProjectStore(defaults: defaults)
            #expect(reloaded.projects.map(\.id) == [project.id])
            #expect(reloaded.appSettings.defaultProjectNamePrefix == "Astrux")
        }

        @Test func persistsHighResolutionGroundMask() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            var project = StackProject.makeDefault(name: "High-resolution mask")
            let resolution = SAM3InputResolution.full.rawValue
            project.editorState.groundBrushMask = [UInt8](repeating: 255, count: resolution * resolution)
            let store = ProjectStore(defaults: defaults)
            store.projects = [project]

            let reloaded = ProjectStore(defaults: defaults)
            let mask = try #require(reloaded.projects.first?.editorState.groundBrushMask)
            #expect(mask == project.editorState.groundBrushMask)
            #expect(GroundBrushMask.resolution(of: mask) == resolution)
        }
    }

    @MainActor
    @Test(arguments: [true, false, nil] as [Bool?])
    func restoresOverlaysInOriginalOrientation(rotation: Bool?) throws {
        var state = ProjectEditorState()
        state.hasAppliedSingleRotation = rotation
        let savedStar = DetectedStarState(x: 0.75, y: 0.5, brightness: 1, isSelected: true)
        state.detectedStars = [savedStar]
        state.groundBrushMask = [0, 255, 0, 42]
        state.manualGroundPoints = [0.6, 0.7]
        state.verticalAdjustment = 0.1

        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(ProjectEditorState.self, from: data)
            .restoredInOriginalOrientation(brushMaskResolution: 2)

        #expect(restored.hasAppliedSingleRotation != true)
        let star = try #require(restored.detectedStars.first)
        #expect(star.id == savedStar.id && star.isSelected && star.brightness == savedStar.brightness)
        #expect(star.x == (rotation == true ? 0.5 : 0.75))
        #expect(star.y == (rotation == true ? 0.25 : 0.5))
        #expect(restored.groundBrushMask == (rotation == true ? [255, 42, 0, 0] : [0, 255, 0, 42]))
        #expect(restored.manualGroundPoints == (rotation == true ? [] : [0.6, 0.7]))
        #expect(restored.verticalAdjustment == (rotation == true ? 0 : 0.1))
    }
}
