import CoreImage
import Foundation
import Testing

@testable import Astrux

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

    @Test func sam3InputUsesItsOwnResolutionAndNormalization() throws {
        let top = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 10, y: 21, width: 2, height: 1))
        let bottom = CIImage(color: CIColor(red: 0, green: 0, blue: 1))
            .cropped(to: CGRect(x: 10, y: 20, width: 2, height: 1))
        let input = try SAM3GroundMaskDetector.makeInput(from: top.composited(over: bottom))
        let pixels = 336 * 336
        try #require(input.count == pixels * 3)
        #expect(input[0] == 1)
        #expect(input[pixels] == -1)
        #expect(input[2 * pixels] == -1)
        #expect(input[pixels - 1] == -1)
        #expect(input[3 * pixels - 1] == 1)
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

    @Test func sam3RejectsNonFiniteLogitsAndInvalidDimensions() {
        #expect(throws: GroundMaskDetector.Failure.self) {
            try SAM3GroundMaskDetector.groundMask(width: 1, height: 1, resolution: 1) { _, _ in .nan }
        }
        #expect(throws: GroundMaskDetector.Failure.self) {
            try SAM3GroundMaskDetector.groundMask(width: 0, height: 1, resolution: 1) { _, _ in 0 }
        }
    }

    #if os(macOS)
    @Test(arguments: GroundDetectionModel.allCases.filter { $0.unavailabilityReason == nil })
    func bundledModelSeparatesSkyAndGroundInNightPhoto(model: GroundDetectionModel) async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(CIImage(contentsOf: root.appending(path: "testdata/stack/img1.jpg")))
        let result = try await GroundMaskDetector.detect(in: image, resolution: 128, model: model)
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
        #expect(result.mask.contains { $0 > 0 && $0 < 255 })
    }
    #endif
}
