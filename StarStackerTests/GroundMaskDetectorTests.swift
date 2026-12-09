import CoreImage
import Foundation
import Testing

@testable import StarStacker

struct GroundMaskDetectorTests {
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

    #if os(macOS)
    @Test(.enabled(if: Bundle.main.url(forResource: "SkyWaterSeg", withExtension: "mlmodelc") != nil))
    func bundledModelSeparatesSkyAndGroundInNightPhoto() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(CIImage(contentsOf: root.appending(path: "testdata/stack/img1.jpg")))
        let result = try await GroundMaskDetector.detect(in: image, resolution: 128)
        #if arch(arm64)
        if #available(macOS 27, *),
            Bundle.main.url(forResource: "SkyWaterModels", withExtension: "bundle") != nil
        {
            #expect(result.engine == .coreAI)
        } else {
            #expect(result.engine == .coreML)
        }
        #endif
        try #require(result.mask.count == 128 * 128)
        #expect(result.mask[16 * 128 + 64] == 0)
        #expect(result.mask[116 * 128 + 64] == 255)
        #expect(result.mask.contains { $0 > 0 && $0 < 255 })
    }
    #endif
}
