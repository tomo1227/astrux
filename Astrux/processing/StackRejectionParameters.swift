import Foundation

/// Limits for the rejection methods whose scale differs from the shared sigma factor.
nonisolated struct StackRejectionParameters: Codable, Equatable, Sendable {
    static let percentileClipWidthRange = 0.05...0.5
    static let linearFitFactorRange = 2.5...10.0

    /// Percentile Clipping keeps values within this fraction of the median, equally on both sides.
    var percentileClipWidth = 0.2
    /// Linear Fit Clipping measures the mean absolute residual, which needs a larger factor than sigma does.
    var linearFitFactor = 5.0

    var isFinite: Bool { percentileClipWidth.isFinite && linearFitFactor.isFinite }
}

nonisolated extension StackRejectionParameters {
    private enum CodingKeys: String, CodingKey {
        case percentileClipWidth
        case linearFitFactor
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        percentileClipWidth =
            try container.decodeIfPresent(Double.self, forKey: .percentileClipWidth) ?? defaults.percentileClipWidth
        linearFitFactor =
            try container.decodeIfPresent(Double.self, forKey: .linearFitFactor) ?? defaults.linearFitFactor
    }
}
