import Foundation

/// Tells whether a rejection method can work at all with the chosen number of photos.
nonisolated enum StackRejectionGuide {
    private static let outlier: Float = 80
    private static let maximumSearchedCount = 200

    /// Runs the real combiner on ideal noise plus one bright outlier, such as a satellite trail in a single photo.
    static func rejectsOneOutlier(
        _ mode: StackMode, frameCount: Int, sigma: Double, rejection: StackRejectionParameters
    ) -> Bool {
        guard frameCount >= 3 else { return false }
        // Logistic quantiles are a close, closed-form stand-in for sorted Gaussian noise with a deviation of 1.
        let noise = (1..<frameCount).map { rank -> Float in
            let probability = (Float(rank) - 0.5) / Float(frameCount - 1)
            return log(probability / (1 - probability)) / 1.702
        }
        let clean = combine(noise, mode: mode, sigma: sigma, rejection: rejection)
        let contaminated = combine(noise + [outlier], mode: mode, sigma: sigma, rejection: rejection)
        // An outlier that survives shifts the mean by its full 1/N share.
        return abs(contaminated - clean) < 0.25 * outlier / Float(frameCount)
    }

    static func minimumFrameCount(_ mode: StackMode, sigma: Double, rejection: StackRejectionParameters) -> Int? {
        (3...maximumSearchedCount).first { rejectsOneOutlier(mode, frameCount: $0, sigma: sigma, rejection: rejection) }
    }

    static func warning(
        for mode: StackMode, frameCount: Int, sigma: Double, rejection: StackRejectionParameters
    ) -> String? {
        let rejectsBySpread = mode.usesSigmaClipping || mode == .linearFitClipMean || mode == .generalizedESDMean
        guard rejectsBySpread, frameCount >= 2,
            !rejectsOneOutlier(mode, frameCount: frameCount, sigma: sigma, rejection: rejection)
        else { return nil }
        let problem =
            minimumFrameCount(mode, sigma: sigma, rejection: rejection).map {
                String(localized: "\(frameCount)枚では、この方式は1枚だけに写った光跡も除けません。\($0)枚以上で働きます。")
            } ?? String(localized: "\(frameCount)枚では、この方式は1枚だけに写った光跡も除けません。")
        let alternatives = [StackMode.madClipMean, .winsorizedSigmaClipMean].filter {
            $0 != mode && rejectsOneOutlier($0, frameCount: frameCount, sigma: sigma, rejection: rejection)
        }
        guard !alternatives.isEmpty else { return problem }
        let names = alternatives.map(\.displayName).joined(separator: "、")
        return problem + String(localized: "この枚数で除ける方式: \(names)")
    }

    private static func combine(
        _ values: [Float], mode: StackMode, sigma: Double, rejection: StackRejectionParameters
    ) -> Float {
        var channel = [Float](repeating: 0, count: values.count)
        var scratch = channel
        let critical = mode == .generalizedESDMean ? StackRejection.esdCriticalValues(upTo: values.count) : []
        return StackPixelCombiner.combineSamples(
            values.map { SIMD3(repeating: $0) }, count: values.count, channel: &channel, scratch: &scratch,
            mode: mode, percentile: 0.5, sigma: Float(sigma),
            rejection: rejection, esdCritical: critical
        ).x
    }
}
