//
//  Models.swift
//  StarStacker
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum StackMode: String, CaseIterable, Identifiable {
    case maximum = "Lighten (星優先)"
    case mean = "Mean (ノイズ低減)"

    var id: String { rawValue }
}

struct StarPoint {
    let x: Float
    let y: Float
    let brightness: Float
}

struct Transform {
    let dx: Float
    let dy: Float
    let rotation: Float

    static let identity = Transform(dx: 0, dy: 0, rotation: 0)
}

enum ExportFormat {
    case jpeg
    case heif
    case tiff
    case psd

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heif: return "heic"
        case .tiff: return "tiff"
        case .psd: return "psd"
        }
    }

    var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heif: return "HEIF"
        case .tiff: return "TIFF"
        case .psd: return "PSD"
        }
    }
}

struct ExportShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct GroundEstimate {
    let points: [Double]
    let feather: Double
}

enum GroundBrushMode: String, CaseIterable, Identifiable {
    case paintGround = "地上を塗る"
    case erase = "消しゴム"

    var id: String { rawValue }
}

struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let tempDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

            let targetURL = tempDirectory.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: targetURL)
            return PickedImageFile(url: targetURL)
        }
    }
}
