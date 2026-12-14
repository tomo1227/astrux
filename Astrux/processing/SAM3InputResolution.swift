import Foundation

nonisolated enum SAM3InputResolution: Int, CaseIterable, Identifiable, Codable, Sendable {
    case small = 336
    case medium = 672
    case full = 1008

    var id: Self { self }

    static let defaultResolution: Self = .full

    var bundleName: String {
        self == .small ? "SAM3GroundModels" : "SAM3GroundModels\(rawValue)"
    }

    var bundleURL: URL? {
        Bundle.main.url(forResource: bundleName, withExtension: "bundle")
    }

    var unavailabilityReason: String? {
        bundleURL == nil ? String(localized: "SAM 3の\(rawValue)×\(rawValue)モデルがアプリに含まれていません。") : nil
    }
}
