import Foundation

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
        budget requestedBudget: Int? = nil,
        workerLimit: Int? = nil
    ) -> Plan? {
        guard width > 0, height > 0, frameCount > 0,
            workerLimit.map({ $0 > 0 }) ?? true
        else { return nil }
        let budget = requestedBudget ?? defaultBudget(for: mode)
        guard budget > 0 else { return nil }

        let bytesPerPixel: Int
        if usesStreaming(mode) {
            bytesPerPixel = 2 * 4 * MemoryLayout<Float>.stride
        } else {
            let bytesPerFrame =
                4 * MemoryLayout<Float>.stride + MemoryLayout<SIMD3<Float>>.stride
                + 2 * MemoryLayout<Float>.stride
            let (sampleBytes, sampleOverflow) = frameCount.multipliedReportingOverflow(
                by: bytesPerFrame)
            let (totalBytes, totalOverflow) = sampleBytes.addingReportingOverflow(
                4 * MemoryLayout<Float>.stride)
            guard !sampleOverflow, !totalOverflow else { return nil }
            bytesPerPixel = totalBytes
        }
        let (bytesPerRow, overflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
        guard !overflow, bytesPerRow > 0, budget >= bytesPerRow else { return nil }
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
            usesStreaming(mode) ? 1 : min(2, ProcessInfo.processInfo.activeProcessorCount)
        let processorLimit = max(1, workerLimit ?? defaultWorkerLimit)
        var workerCount = min(height, min(processorLimit, availableBudget / bytesPerRow))
        while true {
            let tileHeight = min(height, availableBudget / workerCount / bytesPerRow)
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

    static func defaultBudget(for mode: StackMode) -> Int {
        let limit = usesStreaming(mode) ? defaultBudget : 64 * 1024 * 1024
        guard let available = ImageProcessingMemory.availableBytes else { return limit }
        return Int(min(UInt64(limit), available / 8))
    }
}
