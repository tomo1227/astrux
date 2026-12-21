import CoreImage
import Foundation
import Testing

@testable import Astrux

@Suite(.serialized)
struct GroundMaskDetectorTests {
    @Test func brushConnectsDistantSamplesAndErasesContinuously() {
        let resolution = 101
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        let start = CGPoint(x: 0.1, y: 0.5)
        let end = CGPoint(x: 0.9, y: 0.5)
        GroundBrushMask.paint(
            &mask, resolution: resolution, from: start, to: end,
            aspectRatio: 1, radius: 0.02, strength: 1, erase: false)
        for x in 10...90 {
            #expect(mask[50 * resolution + x] == 255)
        }
        #expect(mask[40 * resolution + 50] == 0)

        GroundBrushMask.paint(
            &mask, resolution: resolution, from: start, to: end,
            aspectRatio: 1, radius: 0.02, strength: 1, erase: true)
        for x in 10...90 {
            #expect(mask[50 * resolution + x] == 0)
        }
    }

    @Test func brushIsRoundInNonSquareImages() {
        let resolution = 101
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        let center = CGPoint(x: 0.5, y: 0.5)
        GroundBrushMask.paint(
            &mask, resolution: resolution, from: center, to: center,
            aspectRatio: 0.5, radius: 0.1, strength: 1, erase: false)
        #expect(mask[50 * resolution + 55] == mask[60 * resolution + 50])
        #expect(mask[50 * resolution + 62] == 0)
        #expect(mask[74 * resolution + 50] == 0)
    }

    @Test func legacyMaskIsPreservedBeforeRestoringRotation() {
        var legacy = [UInt8](repeating: 0, count: 128 * 128)
        legacy[0] = 255
        legacy[127 * 128 + 127] = 90
        var state = ProjectEditorState()
        state.hasAppliedSingleRotation = true
        state.groundBrushMask = GroundBrushMask.upscaleLegacy(legacy, to: 384)
        let restored = state.restoredInOriginalOrientation(brushMaskResolution: 384)
        #expect(restored.groundBrushMask[383 * 384] == 255)
        #expect(restored.groundBrushMask[383] == 90)
        #expect(restored.groundBrushMask[0] == 0)
    }

    @MainActor
    @Test(arguments: [336, 384, 672, 1008])
    func masksRetainResolutionAcrossEditingAndProjectRestore(resolution: Int) throws {
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        let point = CGPoint(x: 0, y: 0)
        GroundBrushMask.paint(
            &mask, resolution: resolution, from: point, to: point,
            aspectRatio: 1, radius: 0.02, strength: 1, erase: false)
        #expect(mask[0] == 255)
        #expect(GroundBrushMask.resolution(of: mask) == resolution)

        var state = ProjectEditorState()
        state.hasAppliedSingleRotation = true
        state.groundBrushMask = mask
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(ProjectEditorState.self, from: data)
        let savedResolution = try #require(GroundBrushMask.resolution(of: decoded.groundBrushMask))
        let restored = decoded.restoredInOriginalOrientation(brushMaskResolution: savedResolution)
        #expect(restored.groundBrushMask.count == resolution * resolution)
        #expect(restored.groundBrushMask[(resolution - 1) * resolution] == 255)
        #expect(restored.groundBrushMask[0] == 0)
        #expect(
            ImageStackProcessor.makeGroundMask(
                extent: CGRect(x: 0, y: 0, width: 64, height: 64),
                groundBrushMask: restored.groundBrushMask, brushMaskResolution: savedResolution) != nil)
    }

    @Test func maskResolutionRejectsNonSquareMasks() {
        #expect(GroundBrushMask.resolution(of: []) == nil)
        #expect(GroundBrushMask.resolution(of: [0]) == nil)
        #expect(GroundBrushMask.resolution(of: [0, 0, 0]) == nil)
    }

    @Test(arguments: [336, 672, 1008])
    func automaticMaskProtectsGroundWithoutFillingSkyGaps(resolution: Int) throws {
        let center = resolution / 2
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        mask[center * resolution + center] = 128
        mask[center * resolution + center + 1] = 16
        mask[center * resolution + center + 5] = 32

        let protected = try GroundBrushMask.protectDetectedGround(mask, resolution: resolution)
        #expect(protected[center * resolution + center] == 255)
        #expect(protected[(center - 1) * resolution + center - 1] == 0)
        #expect(protected[(center + 1) * resolution + center + 1] == 0)
        #expect(protected[center * resolution + center + 1] == 0)
        #expect(protected[center * resolution + center + 2] == 0)
        #expect(protected[center * resolution + center + 5] == 0)
        #expect(protected[0] == 0)
    }

    @Test func automaticMaskPreservesEmptyAndFullMasks() throws {
        for value: UInt8 in [0, 255] {
            let mask = [UInt8](repeating: value, count: 16)
            #expect(try GroundBrushMask.protectDetectedGround(mask, resolution: 4) == mask)
        }
    }

    @Test(arguments: [336, 384, 672, 1008])
    func automaticMaskExcludesSelectedStarsAtEveryResolution(resolution: Int) throws {
        let stars = [
            DetectedStarState(x: 0.25, y: 0.3, brightness: 1, isSelected: true),
            DetectedStarState(x: 0, y: 1, brightness: 1, isSelected: true),
            DetectedStarState(x: 0.75, y: 0.8, brightness: 1, isSelected: false),
        ]
        let mask = [UInt8](repeating: 255, count: resolution * resolution)
        let result = try GroundMaskDetector.excludingStars(from: mask, resolution: resolution, stars: stars)
        let x = Int(0.25 * Double(resolution))
        let y = Int(0.3 * Double(resolution))
        #expect(result[y * resolution + x] == 0)
        #expect(result[(resolution - 1) * resolution] == 0)
        #expect(result[Int(0.8 * Double(resolution)) * resolution + Int(0.75 * Double(resolution))] == 255)
        #expect(result[0] == 255)
    }

    @Test func excludedStarRemainsClearAfterMaskInterpolation() throws {
        let resolution = 8
        let star = DetectedStarState(x: 0.3125, y: 0.3125, brightness: 1, isSelected: true)
        let mask = try GroundMaskDetector.excludingStars(
            from: [UInt8](repeating: 255, count: resolution * resolution), resolution: resolution, stars: [star])
        let extent = CGRect(x: 0, y: 0, width: 160, height: 80)
        let image = try #require(
            ImageStackProcessor.makeGroundMask(
                extent: extent, groundBrushMask: mask, brushMaskResolution: resolution))
        var pixels = [UInt8](repeating: 0, count: 160 * 80)
        CIContext().render(
            image, toBitmap: &pixels, rowBytes: 160, bounds: extent, format: .L8,
            colorSpace: CGColorSpaceCreateDeviceGray())
        #expect(pixels[25 * 160 + 50] == 0)
        #expect(pixels[55 * 160 + 50] == 255)
    }

    @Test func automaticMaskRejectsInvalidSelectedStarPosition() {
        let star = DetectedStarState(x: .nan, y: 0.5, brightness: 1, isSelected: true)
        #expect(throws: GroundMaskDetector.Failure.self) {
            try GroundMaskDetector.excludingStars(from: [0, 0, 0, 0], resolution: 2, stars: [star])
        }
    }

    @Test func automaticMaskRemovesFaintHazeWithoutRemovingStrongerGround() throws {
        let mask: [UInt8] = [
            0, 1, 8, 9,
            47, 16, 48, 127,
            0, 8, 128, 255,
            0, 0, 0, 0,
        ]
        let protected = try GroundBrushMask.protectDetectedGround(mask, resolution: 4)
        #expect(protected[0] == 0)
        #expect(protected[1] == 0)
        #expect(protected[2] == 0)
        #expect(protected[3] == 0)
        #expect(protected[4] == 0)
        #expect(protected[5] == 0)
        #expect(protected[6] >= 96)
        #expect(protected[10] == 255)
        #expect(protected[11] == 255)
    }

    @Test func automaticMaskRemovesWeakValuesEvenNextToGround() throws {
        let resolution = 32
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        for y in 2..<6 {
            for x in 2..<6 {
                mask[y * resolution + x] = 47
            }
        }
        mask[20 * resolution + 20] = 48
        mask[20 * resolution + 21] = 47
        mask[20 * resolution + 22] = 16
        mask[20 * resolution + 23] = 0
        let protected = try GroundBrushMask.protectDetectedGround(mask, resolution: resolution)
        #expect(protected[3 * resolution + 3] == 0)
        #expect(protected[20 * resolution + 20] >= 96)
        #expect(protected[20 * resolution + 21] == 0)
        #expect(protected[20 * resolution + 22] == 0)
        #expect(protected[20 * resolution + 23] == 0)
    }

    @Test func automaticMaskDoesNotExpandIntoSkyAtImageCorners() throws {
        let resolution = 336
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        mask[0] = 128
        let protected = try GroundBrushMask.protectDetectedGround(mask, resolution: resolution)
        #expect(protected[0] == 255)
        #expect(protected[resolution + 1] == 0)
        #expect(protected[2] == 0)
        #expect(protected[2 * resolution] == 0)
    }

    @Test func stackingInterpolatesMaskBoundaries() throws {
        let extent = CGRect(x: 0, y: 0, width: 100, height: 100)
        let image = try #require(
            ImageStackProcessor.makeGroundMask(
                extent: extent, groundBrushMask: [0, 255, 0, 255], brushMaskResolution: 2))
        var pixels = [UInt8](repeating: 0, count: 100 * 100)
        CIContext().render(
            image, toBitmap: &pixels, rowBytes: 100, bounds: extent, format: .L8,
            colorSpace: CGColorSpaceCreateDeviceGray())
        #expect(pixels[50 * 100 + 10] == 0)
        #expect(pixels[50 * 100 + 90] == 255)
        #expect((110...145).contains(Int(pixels[50 * 100 + 50])))
    }

    @Test func skyClassIsInvertedAndBoundaryCoverageIsPreserved() throws {
        let sky = [
            true, true, true, false,
            true, true, true, false,
            false, false, false, false,
            false, false, false, false,
        ]
        let mask = try GroundMaskDetector.groundMask(width: 4, height: 4, resolution: 2) { channel, x, y in
            channel == (sky[y * 4 + x] ? 1 : 2) ? 1 : 0
        }
        #expect(mask == [0, 128, 255, 255])
    }

    @Test func modelInputKeepsTopRowFirstAndUsesRGBChannels() throws {
        let top = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 10, y: 21, width: 2, height: 1))
        let bottom = CIImage(color: CIColor(red: 0, green: 0, blue: 1))
            .cropped(to: CGRect(x: 10, y: 20, width: 2, height: 1))
        let input = try GroundMaskDetector.makeInput(from: top.composited(over: bottom))
        let pixels = 384 * 384
        try #require(input.count == pixels * 3)
        #expect(input[0] > 2)
        #expect(input[pixels] < -2)
        #expect(input[2 * pixels] < -1)
        #expect(input[pixels - 1] < -2)
        #expect(input[3 * pixels - 1] > 2)
    }

    @Test(arguments: SAM3InputResolution.allCases)
    func sam3InputUsesSelectedResolutionAndNormalization(size: SAM3InputResolution) throws {
        let top = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 10, y: 120, width: 200, height: 100))
        let bottom = CIImage(color: CIColor(red: 0, green: 0, blue: 1))
            .cropped(to: CGRect(x: 10, y: 20, width: 200, height: 100))
        let input = try SAM3GroundMaskDetector.makeInput(from: top.composited(over: bottom), size: size.rawValue)
        let pixels = size.rawValue * size.rawValue
        try #require(input.count == pixels * 3)
        #expect(input[0] == 1)
        #expect(input[pixels] == -1)
        #expect(input[2 * pixels] == -1)
        #expect(input[pixels - 1] == -1)
        #expect(input[3 * pixels - 1] == 1)
    }

    @Test func sam3InputMirrorsImageEdges() throws {
        let background = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 10, y: 20, width: 200, height: 200))
        let edge = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 10, y: 20, width: 10, height: 200))
        let input = try SAM3GroundMaskDetector.makeInput(from: edge.composited(over: background), size: 336)
        let row = 168 * 336
        #expect(input[row] == -1)
        #expect(input[row + 28] > 0.7)
        #expect(input[row + 56] == -1)
    }

    @Test func sam3InvertsSkyProbabilitiesAndInterpolatesBoundaries() throws {
        let mask = try SAM3GroundMaskDetector.groundMask(width: 2, height: 2, resolution: 4) { _, y in
            y == 0 ? 100 : -100
        }
        #expect(
            mask == [
                0, 0, 0, 0,
                64, 64, 64, 64,
                191, 191, 191, 191,
                255, 255, 255, 255,
            ])
    }

    @Test func sam3CropsPaddingWithoutRemovingGroundAtImageEdges() throws {
        let mask = try SAM3GroundMaskDetector.groundMask(width: 6, height: 6, resolution: 4, padding: 0.25) { x, y in
            x == 0 || x == 5 || y == 0 || y == 5 ? 100 : -100
        }
        #expect(mask == [UInt8](repeating: 255, count: 16))
    }

    @Test func sam3RejectsNonFiniteLogitsAndInvalidDimensions() {
        #expect(throws: GroundMaskDetector.Failure.self) {
            try SAM3GroundMaskDetector.groundMask(width: 1, height: 1, resolution: 1) { _, _ in .nan }
        }
        #expect(throws: GroundMaskDetector.Failure.self) {
            try SAM3GroundMaskDetector.groundMask(width: 0, height: 1, resolution: 1) { _, _ in 0 }
        }
    }

    @Test func sam3RefinesBoundaryWithoutChangingUniformRegions() throws {
        let resolution = 32
        let original = (0..<(resolution * resolution)).map { index in
            UInt8(index / resolution < 16 ? 0 : 255)
        }
        let tiles = SAM3GroundMaskDetector.boundaryTiles(mask: original, resolution: resolution)
        let top = try #require(tiles.first { $0.coreX.lowerBound == 8 && $0.coreY.lowerBound == 8 })
        let bottom = try #require(tiles.first { $0.coreX.lowerBound == 8 && $0.coreY.lowerBound == 16 })
        var accumulator = SAM3GroundMaskDetector.RefinementAccumulator(mask: original, resolution: resolution)
        try accumulator.add([UInt8](repeating: 255, count: 16 * 16), maskResolution: 16, tile: top)
        try accumulator.add([UInt8](repeating: 0, count: 16 * 16), maskResolution: 16, tile: bottom)
        let result = accumulator.result()
        #expect(result[14 * resolution + 12] == 255)
        #expect(result[17 * resolution + 12] == 0)
        #expect(result[15 * resolution + 12] == 128)
        #expect(result[16 * resolution + 12] == 128)
        #expect(result[12 * resolution + 12] == 0)
        #expect(result[20 * resolution + 12] == 255)
        let crop = top.imageRect(in: CGRect(x: 10, y: 20, width: 320, height: 160), resolution: resolution)
        #expect(crop == CGRect(x: 50, y: 80, width: 160, height: 80))
    }

    @Test func sam3DoesNotRefineUniformMasks() {
        for value: UInt8 in [0, 255] {
            #expect(
                SAM3GroundMaskDetector.boundaryTiles(mask: [UInt8](repeating: value, count: 64), resolution: 8).isEmpty)
        }
    }

    @Test func sam3RefinedTileMapsImageCoordinatesWithoutFlipping() throws {
        let resolution = 32
        let original = (0..<(resolution * resolution)).map { index in
            UInt8(index / resolution < 16 ? 0 : 255)
        }
        let tile = try #require(
            SAM3GroundMaskDetector.boundaryTiles(mask: original, resolution: resolution)
                .first { $0.coreX.lowerBound == 8 && $0.coreY.lowerBound == 8 })
        let detailed = (0..<256).map { UInt8($0) }
        var accumulator = SAM3GroundMaskDetector.RefinementAccumulator(mask: original, resolution: resolution)
        try accumulator.add(detailed, maskResolution: 16, tile: tile)
        let result = accumulator.result()
        #expect(result[14 * resolution + 12] == detailed[10 * 16 + 8])
        #expect(result[14 * resolution + 13] == detailed[10 * 16 + 9])
    }

    @Test func sam3DoesNotTurnIsolatedNoiseIntoLargeSkyArtifact() throws {
        let resolution = 64
        var original = [UInt8](repeating: 0, count: resolution * resolution)
        original[0] = 255
        let tile = try #require(
            SAM3GroundMaskDetector.boundaryTiles(mask: original, resolution: resolution)
                .first { $0.coreX.lowerBound == 0 && $0.coreY.lowerBound == 0 })
        var accumulator = SAM3GroundMaskDetector.RefinementAccumulator(mask: original, resolution: resolution)
        try accumulator.add([UInt8](repeating: 255, count: 32 * 32), maskResolution: 32, tile: tile)
        let result = accumulator.result()
        #expect(result[2 * resolution + 2] < 32)
        #expect(result[8 * resolution + 8] == 0)
    }

    #if os(macOS)
    @Test(arguments: GroundDetectionModel.allCases.filter { $0.unavailabilityReason == nil })
    func bundledModelSeparatesSkyAndGroundInNightPhoto(model: GroundDetectionModel) async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(CIImage(contentsOf: root.appending(path: "testdata/stack/img1.jpg")))
        let availableResolution = SAM3InputResolution.allCases.first { $0.bundleURL != nil } ?? .full
        let result = try await GroundMaskDetector.detect(
            in: image, resolution: 128, model: model, sam3InputResolution: availableResolution)
        #if arch(arm64)
        if model == .sam3 {
            #expect(result.engine == .sam3)
        } else if #available(macOS 27, *),
            Bundle.main.url(forResource: "SkyWaterModels", withExtension: "bundle") != nil
        {
            #expect(result.engine == .coreAI)
        } else {
            #expect(result.engine == .coreML)
        }
        #endif
        try #require(result.mask.count == 128 * 128)
        #expect(result.mask[16 * 128 + 64] < 32)
        #expect(result.mask[116 * 128 + 64] > 223)
        if model == .sam3 {
            #expect(result.mask[0] < 32)
            #expect(result.mask[127] < 32)
            #expect(result.mask[32 * 128] < 32)
            #expect(result.mask[32 * 128 + 127] < 32)
            #expect(result.mask[127 * 128] > 223)
            #expect(result.mask[128 * 128 - 1] > 223)
        }
        #expect(result.mask.contains { $0 > 0 && $0 < 255 })
    }

    @Test(.serialized, arguments: SAM3InputResolution.allCases.filter { $0.bundleURL != nil })
    func sam3ModelUsesSelectedInputResolution(size: SAM3InputResolution) async throws {
        guard GroundDetectionModel.sam3.unavailabilityReason == nil else { return }
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(CIImage(contentsOf: root.appending(path: "testdata/stack/img1.jpg")))
        let resolution = size.rawValue
        let result = try await GroundMaskDetector.detect(
            in: image, resolution: resolution, model: .sam3, sam3InputResolution: size)
        #expect(result.engine == .sam3)
        try #require(result.mask.count == resolution * resolution)
        #expect(result.mask[(resolution / 8) * resolution + resolution / 2] < 64)
        #expect(result.mask[(resolution * 29 / 32) * resolution + resolution / 2] > 192)
    }

    @Test func sam3RejectsMissingSelectedResolution() async throws {
        guard GroundDetectionModel.sam3.unavailabilityReason == nil,
            let missing = SAM3InputResolution.allCases.first(where: { $0.bundleURL == nil })
        else { return }
        let image = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        await #expect(throws: GroundMaskDetector.Failure.self) {
            try await GroundMaskDetector.detect(in: image, resolution: 128, model: .sam3, sam3InputResolution: missing)
        }
    }

    #if canImport(CoreAI) && arch(arm64)
    @available(macOS 27, *)
    @Test func sam3DetectionProtectsTheModelBoundary() async throws {
        guard let bundle = SAM3InputResolution.small.bundleURL else { return }
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(CIImage(contentsOf: root.appending(path: "testdata/stack/img1.jpg")))
        let resolution = SAM3InputResolution.small.rawValue
        let rawMask = try await SAM3GroundMaskDetector.detect(
            in: image, resolution: resolution, inputSize: resolution, bundle: bundle, refineBoundaries: false)
        let result = try await GroundMaskDetector.detect(
            in: image, resolution: resolution, model: .sam3, sam3InputResolution: .small)
        let previous = try GroundBrushMask.protectDetectedGround(rawMask, resolution: resolution)
        #expect(result.mask.count == previous.count)
        #expect(result.mask != previous)
        #expect(result.mask[resolution / 2] < 32)
        #expect(result.mask[(resolution - 1) * resolution + resolution / 2] > 223)
    }

    @available(macOS 27, *)
    @Test func sam3RejectsModelWithWrongInputResolution() async throws {
        guard let bundle = SAM3InputResolution.small.bundleURL else { return }
        let image = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        await #expect(throws: GroundMaskDetector.Failure.self) {
            try await SAM3GroundMaskDetector.detect(in: image, resolution: 128, inputSize: 1008, bundle: bundle)
        }
    }
    #endif
    #endif
}
