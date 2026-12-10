import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

#if !os(macOS)
import UIKit
#endif

nonisolated enum StackImageExporter {
    enum ExportError: Error {
        case encodingFailed
    }

    private static let context = CIContext()

    @concurrent static func write(
        _ image: StackImage, format: ExportFormat, metadata: Data?, to url: URL
    ) async throws {
        let cgImage: CGImage
        #if os(macOS)
        if image.orientation == .up {
            cgImage = image.cgImage
        } else {
            let oriented = image.normalizedCIImage
            guard let rendered = context.createCGImage(oriented, from: oriented.extent) else {
                throw ExportError.encodingFailed
            }
            cgImage = rendered
        }
        #else
        if image.imageOrientation == .up, let source = image.cgImage {
            cgImage = source
        } else {
            guard let oriented = ImageStackProcessor.normalizedCIImage(from: image),
                let rendered = context.createCGImage(oriented, from: oriented.extent)
            else { throw ExportError.encodingFailed }
            cgImage = rendered
        }
        #endif

        if format == .psd {
            guard let data = PSDExporter.makeFlattenedPSDData(from: cgImage) else {
                throw ExportError.encodingFailed
            }
            try data.write(to: url, options: .atomic)
            return
        }

        var options: [String: Any] = [:]
        if let metadata {
            let decoded = try PropertyListSerialization.propertyList(from: metadata, format: nil)
            guard let properties = decoded as? [String: Any] else {
                throw ExportError.encodingFailed
            }
            options = properties
        }
        switch format {
        case .jpeg: options[kCGImageDestinationLossyCompressionQuality as String] = 0.95
        case .heif: options[kCGImageDestinationLossyCompressionQuality as String] = 0.92
        case .tiff, .psd: break
        }
        options[kCGImagePropertyOrientation as String] = 1

        if format == .tiff {
            try writeTIFF(cgImage, options: options, to: url)
            return
        }

        let mutableData = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                mutableData, format.contentType.identifier as CFString, 1, nil
            )
        else { throw ExportError.encodingFailed }
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.encodingFailed
        }
        try (mutableData as Data).write(to: url, options: .atomic)
    }

    private static func writeTIFF(_ image: CGImage, options: [String: Any], to url: URL) throws {
        let files = FileManager.default
        let directory = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: directory) }
        let temporaryURL = directory.appendingPathComponent("image.tiff")
        guard
            let destination = CGImageDestinationCreateWithURL(
                temporaryURL as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw ExportError.encodingFailed }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encodingFailed }
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temporaryURL)
        } else {
            try files.moveItem(at: temporaryURL, to: url)
        }
    }
}
