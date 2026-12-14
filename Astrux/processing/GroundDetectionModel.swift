import Foundation

nonisolated enum GroundDetectionModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case skyWater = "SkyWater-Seg"
    case sam3 = "SAM 3"

    var id: Self { self }

    static let defaultModel: Self = .skyWater

    var unavailabilityReason: String? {
        switch self {
        case .skyWater:
            if Bundle.main.url(forResource: "SkyWaterSeg", withExtension: "mlmodelc") != nil {
                return nil
            }
            #if canImport(CoreAI)
            if #available(iOS 27, macOS 27, *),
                Bundle.main.url(
                    forResource: "SkyWaterSeg", withExtension: "aimodel", subdirectory: "SkyWaterModels.bundle") != nil
            {
                return nil
            }
            #endif
            return String(localized: "SkyWater-Segのモデルがアプリに含まれていません。")
        case .sam3:
            #if canImport(CoreAI) && arch(arm64)
            if #available(iOS 27, macOS 27, *) {
                return Bundle.main.url(forResource: "SAM3GroundModels", withExtension: "bundle") != nil
                    ? nil : String(localized: "SAM 3のモデルがアプリに含まれていません。")
            }
            #endif
            return String(localized: "SAM 3はApple SiliconのmacOS 27以降、またはiOS・iPadOS 27以降で利用できます。")
        }
    }
}
