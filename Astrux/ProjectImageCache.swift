import Foundation
import ImageIO
import os

#if !os(macOS)
import UIKit
#endif

nonisolated enum ProjectImageCache {
    struct CachedImage {
        let image: StackImage
        let name: String
        let properties: [CFString: Any]
    }

    private static let logger = Logger(subsystem: "Astrux", category: "ProjectImageCache")
    static let denoisedImageFileName = "denoised_image.tiff"
    static let sharpenedImageFileName = "sharpened_image.tiff"
    static let correctedImageFileNames = ["corrected_image_a.tiff", "corrected_image_b.tiff"]
    /// The name is kept for existing projects; `LinearStackImage` tells the precision from the file size.
    static let linearImageFileName = "linear_image_rgba16f.bin"

    @concurrent static func replaceImportedImages(_ images: [Data], in directory: URL) async throws -> [String] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try files.removeItem(at: file)
        }
        return try images.enumerated().map { index, data in
            let name = String(format: "image_%03d.bin", index)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            return name
        }
    }

    @concurrent static func loadImages(
        named fileNames: [String], displayNames: [String], in directory: URL
    ) async -> sending [CachedImage] {
        var loaded: [CachedImage] = []
        let hasMatchingNames = displayNames.count == fileNames.count
        for (index, name) in fileNames.enumerated() {
            guard !Task.isCancelled else { break }
            let url = directory.appendingPathComponent(name)
            do {
                let data = try Data(contentsOf: url)
                let displayName = hasMatchingNames ? displayNames[index] : "元ファイル名不明_\(index + 1)"
                let image = ImportedImageSource.decode(data: data, fileName: displayName)
                guard let image else {
                    logger.error("Could not decode cached image \(name)")
                    continue
                }
                let source = ImportedImageSource.make(data: data, fileName: displayName)
                let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
                loaded.append(CachedImage(image: image, name: displayName, properties: properties ?? [:]))
            } catch {
                logger.error("Could not read cached image \(name): \(error.localizedDescription)")
            }
        }
        return loaded
    }

    @concurrent static func loadImage(named fileName: String, in directory: URL) async -> StackImage? {
        let url = directory.appendingPathComponent(fileName)
        do {
            let data = try Data(contentsOf: url)
            guard let image = StackImage(data: data) else {
                logger.error("Could not decode cached image \(fileName)")
                return nil
            }
            return image
        } catch {
            logger.error("Could not read cached image \(fileName): \(error.localizedDescription)")
            return nil
        }
    }

    @concurrent static func saveImage(_ image: StackImage, named fileName: String, in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await StackImageExporter.write(
            image, format: .tiff, metadata: nil, to: directory.appendingPathComponent(fileName))
    }

    @concurrent static func saveLinearImage(_ image: LinearStackImage, in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try image.pixels.write(to: directory.appendingPathComponent(linearImageFileName), options: .atomic)
    }

    @concurrent static func loadLinearImage(
        named fileName: String, width: Int, height: Int, orientation: CGImagePropertyOrientation = .up,
        in directory: URL
    ) async -> LinearStackImage? {
        let url = directory.appendingPathComponent(fileName)
        do {
            let pixels = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let image = LinearStackImage(width: width, height: height, pixels: pixels, orientation: orientation)
            else {
                logger.error("Could not decode linear image \(fileName)")
                return nil
            }
            return image
        } catch {
            logger.error("Could not read linear image \(fileName): \(error.localizedDescription)")
            return nil
        }
    }

    @MainActor static func saveStackedImage(
        _ image: StackImage, rotated: Bool, named fileName: String, in directory: URL
    ) async throws {
        try await saveImage(rotated ? image.rotated(clockwise: false) : image, named: fileName, in: directory)
    }

    @MainActor static func loadSharpenedImage(
        _ saved: ProjectEditorState.SavedSharpening, in directory: URL
    ) async -> StackImage? {
        guard let image = await loadImage(named: sharpenedImageFileName, in: directory) else { return nil }
        if let clockwise = saved.rotateClockwiseOnRestore {
            return image.rotated(clockwise: clockwise)
        }
        return image
    }

    @MainActor static func loadDenoisedImage(
        _ saved: ProjectEditorState.SavedSharpening, in directory: URL
    ) async -> StackImage? {
        guard let image = await loadImage(named: denoisedImageFileName, in: directory) else { return nil }
        if let clockwise = saved.rotateClockwiseOnRestore {
            return image.rotated(clockwise: clockwise)
        }
        return image
    }

    @MainActor static func loadCorrectedImage(
        _ saved: ProjectEditorState.SavedSharpening, named fileName: String, in directory: URL
    ) async -> StackImage? {
        guard correctedImageFileNames.contains(fileName),
            let image = await loadImage(named: fileName, in: directory)
        else { return nil }
        if let clockwise = saved.rotateClockwiseOnRestore {
            return image.rotated(clockwise: clockwise)
        }
        return image
    }
}
