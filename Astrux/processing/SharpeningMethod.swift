nonisolated enum SharpeningMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case richardsonLucy = "Richardson–Lucy"
    case splitBregman = "Split Bregman"
    case wiener = "Wiener"
    case spatialPSF = "空間変動PSF"
    case unsharp = "アンシャープマスク"
    case atrous = "À Trous Wavelets Transform"
    case multiscaleLinear = "Multiscale Linear Transform"
    case multiscaleMedian = "Multiscale Median Transform"
    case blurXTerminator = "BlurXTerminator"
    case cosmicClarity = "Cosmic Clarity Sharpen"

    var id: Self { self }

    var isExternal: Bool {
        self == .blurXTerminator || self == .cosmicClarity
    }
}
