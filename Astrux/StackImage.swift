import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum ImportedImageSource {
    #if !os(macOS)
    private static let rawContext = CIContext(options: [.cacheIntermediates: false])
    #endif

    static func make(data: Data, fileName: String? = nil) -> CGImageSource? {
        let fileExtension = fileName.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        let type = UTType(filenameExtension: fileExtension)
        let options: CFDictionary? =
            if let type, type.conforms(to: .rawImage) {
                [kCGImageSourceTypeIdentifierHint: type.identifier] as CFDictionary
            } else {
                nil
            }
        return CGImageSourceCreateWithData(data as CFData, options)
    }

    static func isRaw(fileName: String) -> Bool {
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension
        return UTType(filenameExtension: fileExtension)?.conforms(to: .rawImage) == true
    }

    static func decode(data: Data, fileName: String? = nil) -> StackImage? {
        #if os(macOS)
        return StackImage(data: data, fileName: fileName)
        #else
        let fileExtension = fileName.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        if let type = UTType(filenameExtension: fileExtension), type.conforms(to: .rawImage) {
            return decodeRaw(data: data, type: type)
        }
        return UIImage(data: data)
        #endif
    }

    #if !os(macOS)
    private static func decodeRaw(data: Data, type: UTType) -> StackImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: type.identifier),
            let image = filter.outputImage,
            !image.extent.isEmpty, !image.extent.isInfinite,
            let rendered = rawContext.createCGImage(
                image, from: image.extent.integral, format: .RGBA16, colorSpace: image.colorSpace)
        else { return nil }
        return UIImage(cgImage: rendered)
    }

    static func decodePickedImage(
        data: Data, fileName: String, supportedContentTypes: [UTType]
    ) -> (image: StackImage, fileName: String)? {
        if let image = decode(data: data, fileName: fileName) {
            return (image, fileName)
        }
        let systemTypes = (CGImageSourceCopyTypeIdentifiers() as NSArray).compactMap { identifier -> UTType? in
            guard let identifier = identifier as? String else { return nil }
            return UTType(identifier)
        }
        for type in supportedContentTypes + systemTypes where type.conforms(to: .rawImage) {
            guard let fileExtension = type.preferredFilenameExtension,
                UTType(filenameExtension: fileExtension) == type
            else { continue }
            if let image = autoreleasepool(invoking: { decodeRaw(data: data, type: type) }) {
                let rawFileName = "\((fileName as NSString).deletingPathExtension).\(fileExtension)"
                return (image, rawFileName)
            }
        }
        return nil
    }
    #endif
}

#if os(macOS)

nonisolated struct StackImage: Sendable {
    let cgImage: CGImage
    let orientation: CGImagePropertyOrientation

    init(cgImage: CGImage, orientation: CGImagePropertyOrientation = .up) {
        self.cgImage = cgImage
        self.orientation = orientation
    }

    init?(data: Data, fileName: String? = nil) {
        guard let source = ImportedImageSource.make(data: data, fileName: fileName),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawOrientation = properties?[kCGImagePropertyOrientation] as? UInt32
        self.init(
            cgImage: cgImage, orientation: rawOrientation.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up)
    }

    var size: CGSize {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            CGSize(width: cgImage.height, height: cgImage.width)
        default:
            CGSize(width: cgImage.width, height: cgImage.height)
        }
    }

    var normalizedCIImage: CIImage {
        CIImage(cgImage: cgImage).oriented(orientation)
    }

    func rotated(clockwise: Bool) -> Self {
        let next: CGImagePropertyOrientation =
            switch orientation {
            case .up: clockwise ? .right : .left
            case .right: clockwise ? .down : .up
            case .down: clockwise ? .left : .right
            case .left: clockwise ? .up : .down
            case .upMirrored: clockwise ? .rightMirrored : .leftMirrored
            case .rightMirrored: clockwise ? .downMirrored : .upMirrored
            case .downMirrored: clockwise ? .leftMirrored : .rightMirrored
            case .leftMirrored: clockwise ? .upMirrored : .downMirrored
            @unknown default: clockwise ? .right : .left
            }
        return Self(cgImage: cgImage, orientation: next)
    }

    var displayOrientation: Image.Orientation {
        switch orientation {
        case .up: .up
        case .right: .right
        case .down: .down
        case .left: .left
        case .upMirrored: .upMirrored
        case .rightMirrored: .rightMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        @unknown default: .up
        }
    }
}
#else
import UIKit

typealias StackImage = UIImage

extension StackImage {
    func rotated(clockwise: Bool) -> StackImage {
        let orientation: UIImage.Orientation? =
            switch imageOrientation {
            case .up: clockwise ? .right : .left
            case .right: clockwise ? .down : .up
            case .down: clockwise ? .left : .right
            case .left: clockwise ? .up : .down
            default: nil
            }
        if let cgImage, let orientation {
            return UIImage(cgImage: cgImage, scale: scale, orientation: orientation)
        }

        let targetSize = CGSize(width: size.height, height: size.width)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: targetSize.width / 2, y: targetSize.height / 2)
            cg.rotate(by: clockwise ? .pi / 2 : -.pi / 2)
            draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        }
    }
}
#endif

extension Image {
    init(stackImage: StackImage) {
        #if os(macOS)
        self.init(decorative: stackImage.cgImage, scale: 1, orientation: stackImage.displayOrientation)
        #else
        self.init(uiImage: stackImage)
        #endif
    }
}
