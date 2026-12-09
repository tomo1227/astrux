import Foundation
import Testing

@testable import StarStacker

struct ProjectImageCacheTests {
    @Test(arguments: [true, false])
    func restoresDisplayNameAtOriginalIndex(hasSavedNames: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Issue.record("Could not remove test cache: \(error)")
            }
        }

        let imageData = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"))
        let cacheFileNames = ["image_000.bin", "image_001.bin", "image_002.bin"]
        try imageData.write(to: directory.appendingPathComponent(cacheFileNames[0]))
        try imageData.write(to: directory.appendingPathComponent(cacheFileNames[2]))

        let displayNames = hasSavedNames ? ["IMG_1234.HEIC", "IMG_1235.HEIC", "星空.jpg"] : []
        let loaded = await ProjectImageCache.loadImages(
            named: cacheFileNames, displayNames: displayNames, in: directory)

        let expectedNames = hasSavedNames ? ["IMG_1234.HEIC", "星空.jpg"] : ["元ファイル名不明_1", "元ファイル名不明_3"]
        #expect(loaded.map(\.name) == expectedNames)
    }
}
