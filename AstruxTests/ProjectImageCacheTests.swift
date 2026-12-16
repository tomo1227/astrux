import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Astrux

struct ProjectImageCacheTests {
    #if os(macOS) || targetEnvironment(simulator)
    private static let rawFixture =
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "testdata/raw/img1.ARW")

    @Test(
        .enabled(if: FileManager.default.fileExists(atPath: rawFixture.path), "Optional RAW fixture is not available")
    )
    func importsAndRestoresRawImage() async throws {
        let data = try Data(contentsOf: Self.rawFixture, options: .mappedIfSafe)
        #if os(macOS)
        let image = try #require(ImportedImageSource.decode(data: data, fileName: Self.rawFixture.lastPathComponent))
        let displayName = Self.rawFixture.lastPathComponent
        #else
        let picked = try #require(
            ImportedImageSource.decodePickedImage(
                data: data, fileName: "DSC03161.jpeg", supportedContentTypes: [.jpeg]))
        let image = picked.image
        let displayName = picked.fileName
        #expect(displayName.lowercased() == "dsc03161.arw")
        #endif
        #expect(image.size == CGSize(width: 7008, height: 4672))
        let source = try #require(ImportedImageSource.make(data: data, fileName: Self.rawFixture.lastPathComponent))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyExifDictionary] != nil)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Issue.record("Could not remove test cache: \(error)")
            }
        }
        let names = try await ProjectImageCache.replaceImportedImages([data], in: directory)
        let restored = await ProjectImageCache.loadImages(
            named: names, displayNames: [displayName], in: directory)
        let cached = try #require(restored.first)
        #expect(restored.count == 1)
        #expect(cached.image.size == image.size)
        #expect(cached.properties[kCGImagePropertyExifDictionary] != nil)
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        #if os(macOS)
        let cgImage = cached.image.cgImage
        #else
        let cgImage = try #require(cached.image.cgImage)
        #endif
        #expect(cgImage.bitsPerComponent == 16)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(context.makeImage() != nil)
        #expect(!(try ImageStackProcessor.detectStarsDoG(from: cached.image, maxDimension: 1024)).isEmpty)
    }
    #endif

    @Test func rejectsInvalidRawData() {
        #expect(ImportedImageSource.decode(data: Data([0, 1, 2, 3]), fileName: "invalid.ARW") == nil)
    }

    #if !os(macOS)
    @Test func keepsOrdinaryImageWhenPickerAlsoOffersRaw() throws {
        let data = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"))
        let rawType = try #require(UTType(filenameExtension: "ARW"))
        let picked = try #require(
            ImportedImageSource.decodePickedImage(data: data, fileName: "unknown", supportedContentTypes: [rawType]))
        #expect(picked.fileName == "unknown")
        #expect(picked.image.size == CGSize(width: 1, height: 1))
    }
    #endif

    @Test func replacesImportedFilesInSelectionOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Issue.record("Could not remove test cache: \(error)")
            }
        }

        let initial = try await ProjectImageCache.replaceImportedImages(
            [Data([1]), Data([2]), Data([3])], in: directory)
        let previousStack = directory.appendingPathComponent("stacked_image.tiff")
        try Data([4]).write(to: previousStack)
        let replacement = [Data([6]), Data([5])]
        let names = try await ProjectImageCache.replaceImportedImages(replacement, in: directory)

        #expect(names == Array(initial.prefix(2)))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == Set(names))
        let contents = try names.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
        #expect(contents == replacement)
    }

    @Test func restoresSharpenedImageSeparatelyInStackOrientation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Issue.record("Could not remove test cache: \(error)")
            }
        }

        func image(width: Int, height: Int) throws -> StackImage {
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            return StackImage(cgImage: try #require(context.makeImage()))
        }
        let original = try image(width: 6, height: 4)
        let sharpened = try image(width: 4, height: 6)
        try await ProjectImageCache.saveStackedImage(
            original.rotated(clockwise: true), rotated: true, named: "stacked_image.tiff", in: directory)
        try await ProjectImageCache.saveImage(sharpened, named: ProjectImageCache.sharpenedImageFileName, in: directory)

        let saved = ProjectEditorState.SavedSharpening(methods: [.unsharp], rotateClockwiseOnRestore: false)
        try await ProjectImageCache.saveImage(
            sharpened, named: ProjectImageCache.correctedImageFileNames[0], in: directory)
        try await ProjectImageCache.saveImage(
            sharpened, named: ProjectImageCache.denoisedImageFileName, in: directory)
        let corrected = try #require(
            await ProjectImageCache.loadCorrectedImage(
                saved, named: ProjectImageCache.correctedImageFileNames[0], in: directory))
        #expect(corrected.size == original.size)
        #expect(
            await ProjectImageCache.loadCorrectedImage(saved, named: "missing.tiff", in: directory) == nil)
        let restored = try #require(await ProjectImageCache.loadSharpenedImage(saved, in: directory))
        let restoredDenoised = try #require(await ProjectImageCache.loadDenoisedImage(saved, in: directory))
        let restoredStack = try #require(await ProjectImageCache.loadImage(named: "stacked_image.tiff", in: directory))
        #expect(restored.size == original.size)
        #expect(restoredDenoised.size == original.size)
        #expect(restoredStack.size == original.size)

        try await ProjectImageCache.saveImage(sharpened, named: "stacked_image.tiff", in: directory)
        let replacedStack = try #require(await ProjectImageCache.loadImage(named: "stacked_image.tiff", in: directory))
        #expect(replacedStack.size == sharpened.size)

        try await StackImageExporter.write(
            restored, format: .tiff, metadata: nil, to: directory.appendingPathComponent("export.tiff"))
        let exported = try #require(await ProjectImageCache.loadImage(named: "export.tiff", in: directory))
        #expect(exported.size == original.size)
    }

    @Test func savesAndRestoresStackedImage() async throws {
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
        let image = try #require(StackImage(data: imageData))
        try await ProjectImageCache.saveImage(image, named: "stacked_image.tiff", in: directory)

        let restored = await ProjectImageCache.loadImage(named: "stacked_image.tiff", in: directory)
        #expect(restored?.size.width == image.size.width)
        #expect(restored?.size.height == image.size.height)

        let context = try #require(
            CGContext(
                data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let replacement = StackImage(cgImage: try #require(context.makeImage()))
        try await ProjectImageCache.saveImage(replacement, named: "stacked_image.tiff", in: directory)
        let reopened = try #require(await ProjectImageCache.loadImage(named: "stacked_image.tiff", in: directory))
        #expect(reopened.size == replacement.size)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["stacked_image.tiff"])
    }

    @Test func savesAndRestoresLinearHalfFloatPixels() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Issue.record("Could not remove test cache: \(error)")
            }
        }

        let components: [Float16] = [0.1, 0.1, 0.1, 1, 0.4, 0.4, 0.4, 1]
        let pixels = components.withUnsafeBytes { Data($0) }
        let image = try #require(
            LinearStackImage(width: 2, height: 1, pixels: pixels, orientation: .right))
        try await ProjectImageCache.saveLinearImage(image, in: directory)

        let restored = try #require(
            await ProjectImageCache.loadLinearImage(
                named: ProjectImageCache.linearImageFileName, width: 2, height: 1, orientation: .right,
                in: directory))
        #expect(restored.pixels == pixels)
        #expect(restored.orientation == .right)
        #expect(restored.ciImage.extent.size == CGSize(width: 1, height: 2))
    }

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
