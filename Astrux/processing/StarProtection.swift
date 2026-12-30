import CoreImage
import Foundation

nonisolated struct StarProtection: Codable, Sendable, Equatable {
    enum Metric: String, CaseIterable, Codable, Identifiable, Sendable {
        case fwhm = "FWHM"
        case weightedFWHM = "Weighted FWHM"
        case roundness = "丸さ"
        case eccentricity = "離心率"
        case hfd = "HFD"
        case quality = "Quality（星数 / HFD）"
        case alignment = "位置合わせ精度（P90）"
        case rank = "Rank（SNR・FWHM・星数）"
        case custom = "カスタム評価式"

        var id: Self { self }
    }

    enum Weighting: String, CaseIterable, Codable, Identifiable, Sendable {
        case none = "なし"
        case weightedFWHM = "Weighted FWHM"
        case psfSignal = "PSF Signal（星の光の集中度）"

        var id: Self { self }
    }

    enum Sampling: String, CaseIterable, Codable, Identifiable, Sendable {
        case bicubic = "Bicubic"
        case bilinear = "Bilinear"
        case lanczos3 = "Lanczos-3"
        case lanczos4 = "Lanczos-4＋クランプ"
        case drizzle2 = "RGB Drizzle 2×"
        case drizzle3 = "RGB Drizzle 3×"

        var id: Self { self }
        var scale: CGFloat {
            switch self {
            case .drizzle2: 2
            case .drizzle3: 3
            default: 1
            }
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let name = try container.decode(String.self)
            // Projects saved before the choice of a default had a name follow the current default.
            guard let sampling = name == "標準" ? .bicubic : Self(rawValue: name) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown sampling: \(name)")
            }
            self = sampling
        }
    }

    enum Horizon: String, CaseIterable, Codable, Identifiable, Sendable {
        case standard = "標準"
        case noise = "Min Horizon Noise"
        case accuracy = "Max Horizon Accuracy"
        var id: Self { self }

        var displayName: String {
            switch self {
            case .standard: String(localized: "標準")
            case .noise: String(localized: "境界をなじませる")
            case .accuracy: String(localized: "境界をはっきり分ける")
            }
        }
    }

    var metrics: Set<Metric> = []
    var keepPercent = 100
    var snrWeight = 40
    var fwhmWeight = 40
    var countWeight = 20
    var excludedFrames: Set<Int> = []
    var weighting: Weighting = .none
    var sampling: Sampling = .bicubic
    var reduceDistortion = false
    var horizon: Horizon = .standard
    var freezeGround = true

    var performsAutomaticSelection: Bool { !metrics.isEmpty && keepPercent < 100 }
    var needsQuality: Bool { performsAutomaticSelection || weighting != .none }
}
