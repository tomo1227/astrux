//
//  Models.swift
//  StarStacker
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum StackMode: String, CaseIterable, Identifiable {
    case maximum = "Lighten (星優先)"
    case average = "Average (ノイズ低減)"

    var id: String { rawValue }
}

enum ExportFormat {
    case jpg
    case psd

    var fileExtension: String {
        switch self {
        case .jpg: return "jpg"
        case .psd: return "psd"
        }
    }

    var displayName: String {
        switch self {
        case .jpg: return "JPG"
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
