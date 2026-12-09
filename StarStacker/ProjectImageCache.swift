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

    private static let logger = Logger(subsystem: "StarStacker", category: "ProjectImageCache")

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
                guard let image = StackImage(data: data) else {
                    logger.error("Could not decode cached image \(name)")
                    continue
                }
                let source = CGImageSourceCreateWithData(data as CFData, nil)
                let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
                let displayName = hasMatchingNames ? displayNames[index] : "元ファイル名不明_\(index + 1)"
                loaded.append(CachedImage(image: image, name: displayName, properties: properties ?? [:]))
            } catch {
                logger.error("Could not read cached image \(name): \(error.localizedDescription)")
            }
        }
        return loaded
    }
}
