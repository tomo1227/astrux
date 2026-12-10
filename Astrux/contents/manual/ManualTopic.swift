import SwiftUI

enum ManualTopic: Int, Hashable, Identifiable {
    case source = 0
    case starDetection = 1
    case psf = 2
    case mask = 3
    case starProtection = 4
    case stack = 5
    case correction = 6
    case sharpening = 7
    case export = 8
    case gettingStarted
    case settings

    static let editorSteps: [Self] = [
        .source, .starDetection, .psf, .mask, .starProtection, .stack, .correction, .sharpening, .export,
    ]

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .gettingStarted: "はじめてのスタック"
        case .source: "素材"
        case .starDetection: "星検出"
        case .psf: "PSF推定"
        case .mask: "マスク"
        case .starProtection: "星像保護"
        case .stack: "スタック"
        case .correction: "収差補正・ノイズ除去"
        case .sharpening: "鮮鋭化・ノイズ除去"
        case .export: "書き出し"
        case .settings: "プロジェクト設定と全体設定"
        }
    }

    var systemImage: String {
        switch self {
        case .gettingStarted: "book"
        case .source: "photo.stack"
        case .starDetection: "sparkles"
        case .psf: "scope"
        case .mask: "paintbrush.pointed"
        case .starProtection: "sparkle.magnifyingglass"
        case .stack: "sparkles.rectangle.stack"
        case .correction: "slider.horizontal.3"
        case .sharpening: "wand.and.stars"
        case .export: "square.and.arrow.up"
        case .settings: "gearshape"
        }
    }
}
