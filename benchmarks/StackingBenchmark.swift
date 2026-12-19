import CoreImage
import Darwin
import Foundation

// Standalone definitions matching the app's combiner dependencies.
nonisolated enum StackMode {
    case mean, median, max, percentile, sigmaClipMean, kappaSigmaClipping, weightedMean, drizzleIntegration
    case minHorizonNoise, maxHorizonAccuracy, sum, min, percentileClipMean, madClipMean, medianSigmaClipMean
    case winsorizedSigmaClipMean, linearFitClipMean, generalizedESDMean
}

@main
struct StackingBenchmark {
    static func main() {
        guard (2...4).contains(CommandLine.arguments.count) else {
            fatalError("Usage: StackingBenchmark mean|median|sigma [budgetBytes [workerLimit]]")
        }
        let mode: StackMode
        switch CommandLine.arguments[1] {
        case "mean": mode = .mean
        case "median": mode = .median
        case "sigma": mode = .sigmaClipMean
        default: fatalError("Unknown algorithm")
        }
        let width = 512
        let height = 257
        let count = 24
        let images = (0..<count).map { frame in
            let pixels = (0..<(width * height)).flatMap { pixel -> [Float] in
                let value = Float((frame * 13 + pixel * 7) % 97) / 100
                return [value, value, value, 1]
            }
            return CIImage(
                bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                size: CGSize(width: width, height: height), format: .RGBAf,
                colorSpace: StackPixelCombiner.colorSpace)
        }
        let context = CIContext(options: [.cacheIntermediates: false])
        var cpuStart = rusage()
        guard getrusage(RUSAGE_SELF, &cpuStart) == 0 else { fatalError("Could not read CPU usage") }
        let start = DispatchTime.now()
        #if STACK_BUDGET
        let budget =
            CommandLine.arguments.count >= 3
            ? Int(CommandLine.arguments[2]) : StackMemoryPlanner.defaultBudget(for: mode, frameCount: count)
        guard let budget, budget > 0 else { fatalError("Invalid budget") }
        let workerLimit = CommandLine.arguments.count == 4 ? Int(CommandLine.arguments[3]) : nil
        let combined = StackPixelCombiner.combine(
            images, weights: Array(repeating: 1, count: count), mode: mode,
            percentile: 0.75, sigma: 2.5,
            extent: CGRect(x: 0, y: 0, width: width, height: height), context: context,
            memoryBudget: budget, workerLimit: workerLimit)
        #else
        guard CommandLine.arguments.count == 2 else { fatalError("This version does not support a budget") }
        let combined = StackPixelCombiner.combine(
            images, weights: Array(repeating: 1, count: count), mode: mode,
            percentile: 0.75, sigma: 2.5,
            extent: CGRect(x: 0, y: 0, width: width, height: height), context: context)
        #endif
        guard let result = combined,
            context.createCGImage(result, from: result.extent) != nil
        else { fatalError("Stack failed") }
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        var cpuEnd = rusage()
        guard getrusage(RUSAGE_SELF, &cpuEnd) == 0 else { fatalError("Could not read CPU usage") }
        let cpuSeconds = Self.cpuSeconds(cpuEnd) - Self.cpuSeconds(cpuStart)
        print("\(CommandLine.arguments[1]) \(seconds) cpu \(cpuSeconds)")
    }

    private static func cpuSeconds(_ usage: rusage) -> Double {
        Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }
}
