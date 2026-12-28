import Foundation

/// Limits for the rejection methods whose scale differs from the shared sigma factor.
nonisolated struct StackRejectionParameters: Codable, Equatable, Sendable {
    static let percentileClipWidthRange = 0.05...0.5

    /// Percentile Clipping keeps values within this fraction of the median, equally on both sides.
    var percentileClipWidth = 0.2

    var isFinite: Bool { percentileClipWidth.isFinite }
}
