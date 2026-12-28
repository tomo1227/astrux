import Foundation

#if os(macOS)
import os

nonisolated enum MacStackMemorySettings {
    static let modeKey = "stackMemory.mode"
    static let percentKey = "stackMemory.percent"
    static let gigabytesKey = "stackMemory.gigabytes"
    static let defaultPercent = 50
    static let defaultGigabytes = 1.0
    static let reserveBytes: UInt64 = 1024 * 1024 * 1024

    enum Mode: String {
        case percent, fixed
    }

    struct Settings {
        let mode: Mode
        let percent: Int
        let gigabytes: Double
    }

    static func parseValue(_ text: String, mode: Mode) -> Double? {
        switch mode {
        case .percent:
            guard let value = Int(text), (1...100).contains(value) else { return nil }
            return Double(value)
        case .fixed:
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.isLenient = false
            guard let value = formatter.number(from: text)?.doubleValue,
                value.isFinite, (0.1...1024).contains(value)
            else { return nil }
            return value
        }
    }

    static func load(defaults: UserDefaults = .standard) -> Settings {
        let modeString = defaults.string(forKey: modeKey) ?? Mode.percent.rawValue
        let mode = Mode(rawValue: modeString)
        let percent = defaults.object(forKey: percentKey) == nil ? defaultPercent : defaults.integer(forKey: percentKey)
        let gigabytes =
            defaults.object(forKey: gigabytesKey) == nil ? defaultGigabytes : defaults.double(forKey: gigabytesKey)
        guard let mode, (1...100).contains(percent), gigabytes.isFinite, (0.1...1024).contains(gigabytes) else {
            Logger(subsystem: "Astrux", category: "StackMemory").error(
                "Invalid stack memory preferences; using the default settings.")
            return Settings(mode: .percent, percent: defaultPercent, gigabytes: defaultGigabytes)
        }
        return Settings(mode: mode, percent: percent, gigabytes: gigabytes)
    }

    static func budget(settings: Settings, availableBytes: UInt64) -> Int {
        let requested: UInt64 =
            settings.mode == .percent
            ? availableBytes / 100 * UInt64(settings.percent)
                + availableBytes % 100 * UInt64(settings.percent) / 100
            : UInt64(settings.gigabytes * 1_073_741_824)
        let reserve = max(reserveBytes, availableBytes / 10)
        let safeAvailable = availableBytes > reserve ? availableBytes - reserve : 0
        return Int(min(UInt64(Int.max), min(requested, safeAvailable)))
    }
}
#endif

nonisolated enum StackMemoryPlanner {
    struct Plan: Sendable {
        let tileHeight: Int
        let tileCount: Int
        let workerCount: Int
        let bytesPerRowPerWorker: Int
    }

    static func usesStreaming(_ mode: StackMode) -> Bool {
        switch mode {
        case .mean, .weightedMean, .drizzleIntegration, .sum, .min, .max: true
        default: false
        }
    }

    static func plan(
        width: Int,
        height: Int,
        frameCount: Int,
        mode: StackMode,
        preserveCoverage: Bool = false,
        budget requestedBudget: Int? = nil,
        workerLimit: Int? = nil
    ) -> Plan? {
        guard width > 0, height > 0, frameCount > 0,
            workerLimit.map({ $0 > 0 }) ?? true
        else { return nil }
        let budget = requestedBudget ?? defaultBudget(for: mode, frameCount: frameCount)
        guard budget > 0 else { return nil }

        let bytesPerPixel: Int
        let scratchBytes: Int
        if usesStreaming(mode) {
            bytesPerPixel = (2 * 4 + (preserveCoverage ? 1 : 0)) * MemoryLayout<Float>.stride
            scratchBytes = 0
        } else {
            let bytesPerFrame = 4 * MemoryLayout<Float>.stride
            let (sampleBytes, sampleOverflow) = frameCount.multipliedReportingOverflow(
                by: bytesPerFrame)
            let (totalBytes, totalOverflow) = sampleBytes.addingReportingOverflow(
                4 * MemoryLayout<Float>.stride)
            let (scratch, scratchOverflow) = frameCount.multipliedReportingOverflow(
                by: MemoryLayout<SIMD3<Float>>.stride + 2 * MemoryLayout<Float>.stride)
            guard !sampleOverflow, !totalOverflow, !scratchOverflow else { return nil }
            bytesPerPixel = totalBytes
            scratchBytes = scratch
        }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
        let (bytesPerRow, scratchOverflow) = rowBytes.addingReportingOverflow(scratchBytes)
        guard !rowOverflow, !scratchOverflow, bytesPerRow > 0, budget >= bytesPerRow else { return nil }
        let availableBudget: Int
        if let available = ImageProcessingMemory.availableBytes {
            let (outputPixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
            let (outputBytes, outputOverflow) = outputPixels.multipliedReportingOverflow(
                by: MemoryLayout<UInt16>.stride * 4)
            guard !pixelOverflow, !outputOverflow, UInt64(outputBytes) < available else { return nil }
            let remainingBudget = Int(min(UInt64(Int.max), (available - UInt64(outputBytes)) / 8))
            availableBudget = min(budget, remainingBudget)
        } else {
            availableBudget = budget
        }
        guard availableBudget >= bytesPerRow else { return nil }

        let defaultWorkerLimit =
            usesStreaming(mode) ? 1 : sampleWorkerLimit(rows: min(height, availableBudget / bytesPerRow))
        let processorLimit = max(1, workerLimit ?? defaultWorkerLimit)
        var workerCount = min(height, min(processorLimit, availableBudget / bytesPerRow))
        while true {
            #if os(macOS)
            let rowsPerWorker = (height - 1) / workerCount + 1
            #else
            let rowsPerWorker = height
            #endif
            let tileHeight = min(rowsPerWorker, availableBudget / workerCount / bytesPerRow)
            guard tileHeight > 0 else { return nil }
            let tileCount = (height - 1) / tileHeight + 1
            let adjustedWorkerCount = min(workerCount, tileCount)
            if adjustedWorkerCount == workerCount {
                return Plan(
                    tileHeight: tileHeight,
                    tileCount: tileCount,
                    workerCount: workerCount,
                    bytesPerRowPerWorker: bytesPerRow
                )
            }
            workerCount = adjustedWorkerCount
        }
    }

    /// How many workers to use for methods that hold the samples of every photo.
    static func sampleWorkerLimit(rows: Int, performanceCores: Int = performanceCoreCount) -> Int {
        let minimum = min(2, performanceCores)
        #if os(macOS)
        // Every tile renders every photo, so splitting the budget into thin tiles costs more than the cores gain.
        return max(minimum, min(performanceCores, rows / 64))
        #else
        return minimum
        #endif
    }

    static let performanceCoreCount: Int = {
        let active = ProcessInfo.processInfo.activeProcessorCount
        #if os(macOS)
        // Macs without separate performance cores report only the total.
        for name in ["hw.perflevel0.physicalcpu", "hw.physicalcpu"] {
            var count: Int32 = 0
            var size = MemoryLayout<Int32>.size
            if sysctlbyname(name, &count, &size, nil, 0) == 0, count > 0 { return min(Int(count), active) }
        }
        #endif
        return active
    }()

    #if os(macOS)
    static func macBudget(
        for mode: StackMode, frameCount: Int, settings: MacStackMemorySettings.Settings, availableBytes: UInt64
    ) -> Int {
        let budget = MacStackMemorySettings.budget(settings: settings, availableBytes: availableBytes)
        switch mode {
        case .mean where frameCount < 30, .weightedMean, .sum, .min, .max:
            return min(budget, 128 * 1024 * 1024)
        default:
            return budget
        }
    }

    static func workingStripHeight(
        width: Int, height: Int, frameCount: Int, mode: StackMode, preserveCoverage: Bool = false,
        budget requestedBudget: Int? = nil
    ) -> Int? {
        let budget = requestedBudget ?? defaultBudget(for: mode, frameCount: frameCount)
        guard
            let plan = plan(
                width: width, height: height, frameCount: frameCount, mode: mode,
                preserveCoverage: preserveCoverage, budget: budget)
        else { return nil }
        return min(height, budget / plan.bytesPerRowPerWorker)
    }
    #endif

    static func outputStripHeight(width: Int, height: Int, budget: Int = defaultBudget) -> Int? {
        guard width > 0, height > 0, budget > 0 else { return nil }
        let (bytesPerRow, overflow) = width.multipliedReportingOverflow(by: 4)
        guard !overflow, bytesPerRow > 0, budget >= bytesPerRow else { return nil }
        return min(height, budget / bytesPerRow)
    }

    static var defaultBudget: Int {
        let limit = 32 * 1024 * 1024
        guard let available = ImageProcessingMemory.availableBytes else { return limit }
        return Int(min(UInt64(limit), available / 8))
    }

    static func defaultBudget(for mode: StackMode, frameCount: Int) -> Int {
        #if os(macOS)
        guard let available = ImageProcessingMemory.macAvailableBytes else {
            Logger(subsystem: "Astrux", category: "StackMemory").error(
                "Could not read available memory; using the conservative stack budget.")
            return usesStreaming(mode) ? 32 * 1024 * 1024 : 64 * 1024 * 1024
        }
        return macBudget(
            for: mode, frameCount: frameCount, settings: MacStackMemorySettings.load(), availableBytes: available)
        #else
        let limit = usesStreaming(mode) ? defaultBudget : 64 * 1024 * 1024
        guard let available = ImageProcessingMemory.availableBytes else { return limit }
        return Int(min(UInt64(limit), available / 8))
        #endif
    }
}
