nonisolated enum SharpeningMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case richardsonLucy = "Richardson–Lucy"
    case splitBregman = "Split Bregman"
    case wiener = "Wiener"
    case spatialPSF = "空間変動PSF"
    case radialComa = "コマ収差：放射状PSF Richardson–Lucy"
    case sagittalFlare = "サジタルコマフレア：二方向PSF Richardson–Lucy"
    case estimatedBlur = "撮影ブレ：星像カーネル推定＋Richardson–Lucy"
    case blindDeconvolution = "撮影ブレ：ブラインド逆畳み込み"
    case rgbRegistration = "色収差：RGB位置合わせ（平行移動）"
    case channelPSF = "色収差：チャンネル別Gaussian PSF逆畳み込み"
    case astigmatismHorizontal = "非点収差：楕円Gaussian Wiener（横長）"
    case astigmatismVertical = "非点収差：楕円Gaussian Wiener（縦長）"
    case spatialAstigmatism = "非点収差：放射状PSF Richardson–Lucy"
    case multiFrameRestoration = "シーイング：複数フレーム Richardson–Lucy"
    case trackingHorizontal = "追尾ズレ：Wiener（水平・7 px）"
    case trackingVertical = "追尾ズレ：Wiener（垂直・7 px）"
    case trackingDiagonalDown = "追尾ズレ：Wiener（右下・7 px）"
    case trackingDiagonalUp = "追尾ズレ：Wiener（右上・7 px）"
    case unsharp = "アンシャープマスク"
    case atrous = "À Trous Wavelets Transform"
    case multiscaleLinear = "Multiscale Linear Transform"
    case multiscaleMedian = "Multiscale Median Transform"
    case nonLocalMeans = "Non-local Means（輝度ノイズ除去）"
    case waveletDenoise = "Wavelet（輝度ノイズ除去）"
    case bm3d = "BM3D（輝度ノイズ除去）"
    case blurXTerminator = "BlurXTerminator"
    case cosmicClarity = "Cosmic Clarity Sharpen"

    var id: Self { self }

    var isExternal: Bool {
        self == .blurXTerminator || self == .cosmicClarity
    }

    var isDenoising: Bool {
        self == .nonLocalMeans || self == .waveletDenoise || self == .bm3d
    }

    var isSharpening: Bool {
        switch self {
        case .unsharp, .atrous, .multiscaleLinear, .multiscaleMedian, .blurXTerminator, .cosmicClarity:
            true
        default:
            false
        }
    }

    var isCorrection: Bool {
        !isDenoising && !isSharpening
    }

    var trackingDirection: (x: Float, y: Float)? {
        switch self {
        case .trackingHorizontal: (1, 0)
        case .trackingVertical: (0, 1)
        case .trackingDiagonalDown: (1, 1)
        case .trackingDiagonalUp: (1, -1)
        default: nil
        }
    }

    var astigmatismSigmas: (x: Float, y: Float)? {
        switch self {
        case .astigmatismHorizontal: (2, 1)
        case .astigmatismVertical: (1, 2)
        default: nil
        }
    }
}
