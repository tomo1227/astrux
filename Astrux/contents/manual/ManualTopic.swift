import SwiftUI

enum ManualTopic: Int, Hashable, Identifiable {
    case source = 0
    case starDetection = 1
    case mask = 2
    case starProtection = 3
    case stack = 4
    case sharpening = 5
    case export = 6
    case gettingStarted
    case settings

    static let editorSteps: [Self] = [.source, .starDetection, .mask, .starProtection, .stack, .sharpening, .export]

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .gettingStarted: "はじめてのスタック"
        case .source: "素材"
        case .starDetection: "星検出"
        case .mask: "マスク"
        case .starProtection: "星像保護"
        case .stack: "スタック"
        case .sharpening: "鮮鋭化"
        case .export: "書き出し"
        case .settings: "プロジェクト設定と全体設定"
        }
    }

    var systemImage: String {
        switch self {
        case .gettingStarted: "book"
        case .source: "photo.stack"
        case .starDetection: "sparkles"
        case .mask: "paintbrush.pointed"
        case .starProtection: "sparkle.magnifyingglass"
        case .stack: "sparkles.rectangle.stack"
        case .sharpening: "wand.and.stars"
        case .export: "square.and.arrow.up"
        case .settings: "gearshape"
        }
    }
}
