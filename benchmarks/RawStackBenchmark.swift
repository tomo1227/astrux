import CoreImage
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum StackMode {
    case mean, median, max, percentile, sigmaClipMean, kappaSigmaClipping, weightedMean, drizzleIntegration
    case minHorizonNoise, maxHorizonAccuracy, sum, min, percentileClipMean, madClipMean, medianSigmaClipMean
    case winsorizedSigmaClipMean, linearFitClipMean, generalizedESDMean
}

@main
struct RawStackBenchmark {
    static func main() {
        do {
            try run()
        } catch {
            fputs("RawStackBenchmark: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        guard CommandLine.arguments.count == 6 else {
            throw BenchmarkError.usage
        }
        let algorithm = CommandLine.arguments[1]
        guard let mode = stackMode(named: algorithm) else {
            throw BenchmarkError.invalidAlgorithm(algorithm)
        }
        guard let frameCount = Int(CommandLine.arguments[2]), frameCount > 0 else {
            throw BenchmarkError.invalidFrameCount
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        guard let budgetMiB = Int(CommandLine.arguments[4]), budgetMiB >= 0,
            let workerLimit = Int(CommandLine.arguments[5]), workerLimit >= 0
        else {
            throw BenchmarkError.invalidOptions
        }

        let supportedExtensions: Set<String> = [
            "arw", "cr2", "cr3", "dng", "nef", "orf", "raf", "rw2", "heic", "jpg", "jpeg", "tif", "tiff",
        ]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )
        .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard files.count >= frameCount else {
            throw BenchmarkError.notEnoughImages(requested: frameCount, found: files.count)
        }

        let selectedFiles = Array(files.prefix(frameCount))
        let prepareStart = DispatchTime.now()
        let images = try selectedFiles.map(loadImage)
        let prepareSeconds = elapsedSeconds(since: prepareStart)
        guard let first = images.first else { throw BenchmarkError.noImages }
        let extent = first.extent.integral
        guard images.allSatisfy({ $0.extent.integral == extent }) else {
            throw BenchmarkError.mismatchedDimensions
        }

        let context = CIContext(options: [
            .cacheIntermediates: false,
            .workingFormat: CIFormat.RGBAf,
            .workingColorSpace: StackPixelCombiner.colorSpace as Any,
            .outputColorSpace: StackPixelCombiner.colorSpace as Any,
        ])
        let budget: Int?
        if budgetMiB == 0 {
            budget = nil
        } else {
            let (bytes, overflow) = budgetMiB.multipliedReportingOverflow(by: 1024 * 1024)
            guard !overflow else { throw BenchmarkError.invalidOptions }
            budget = bytes
        }

        for file in selectedFiles {
            print("INPUT,\(file.lastPathComponent)")
        }
        print(
            String(
                format: "PREPARE,algorithm=%@,frames=%d,size=%dx%d,seconds=%.6f",
                algorithm, frameCount, Int(extent.width), Int(extent.height), prepareSeconds
            )
        )

        var cpuStart = rusage()
        guard getrusage(RUSAGE_SELF, &cpuStart) == 0 else { throw BenchmarkError.cannotReadCPU }
        let stackStart = DispatchTime.now()
        let combined = StackPixelCombiner.combine(
            images, weights: Array(repeating: 1, count: images.count), mode: mode,
            percentile: 0.75, sigma: 2.5, extent: extent, context: context,
            fractionalCoverage: mode == .drizzleIntegration,
            memoryBudget: budget,
            workerLimit: workerLimit == 0 ? nil : workerLimit)
        guard let combined, context.createCGImage(combined, from: combined.extent) != nil else {
            throw BenchmarkError.stackFailed
        }
        let stackSeconds = elapsedSeconds(since: stackStart)
        var cpuEnd = rusage()
        guard getrusage(RUSAGE_SELF, &cpuEnd) == 0 else { throw BenchmarkError.cannotReadCPU }
        print(
            String(
                format: "RESULT,algorithm=%@,frames=%d,size=%dx%d,stack_seconds=%.6f,cpu_seconds=%.6f",
                algorithm, frameCount, Int(extent.width), Int(extent.height), stackSeconds,
                cpuSeconds(cpuEnd) - cpuSeconds(cpuStart)
            )
        )
    }

    private static func loadImage(from url: URL) throws -> CIImage {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let type = UTType(filenameExtension: url.pathExtension)
        let options: CFDictionary? =
            if let type, type.conforms(to: .rawImage) {
                [kCGImageSourceTypeIdentifierHint: type.identifier] as CFDictionary
            } else {
                nil
            }
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw BenchmarkError.cannotLoadImage(url.lastPathComponent)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let oriented = CIImage(cgImage: cgImage).oriented(forExifOrientation: Int32(orientation))
        let extent = oriented.extent
        return oriented.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
    }

    private static func stackMode(named name: String) -> StackMode? {
        switch name {
        case "mean": .mean
        case "median": .median
        case "max": .max
        case "percentile": .percentile
        case "sigma", "sigmaClipMean": .sigmaClipMean
        case "kappaSigmaClipping": .kappaSigmaClipping
        case "weightedMean": .weightedMean
        case "minHorizonNoise": .minHorizonNoise
        case "maxHorizonAccuracy": .maxHorizonAccuracy
        case "sum": .sum
        case "min": .min
        case "percentileClipMean": .percentileClipMean
        case "madClipMean": .madClipMean
        case "medianSigmaClipMean": .medianSigmaClipMean
        case "winsorizedSigmaClipMean": .winsorizedSigmaClipMean
        case "linearFitClipMean": .linearFitClipMean
        case "generalizedESDMean": .generalizedESDMean
        default: nil
        }
    }

    private static func elapsedSeconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
    }

    private static func cpuSeconds(_ usage: rusage) -> Double {
        Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }
}

private enum BenchmarkError: LocalizedError {
    case usage
    case invalidAlgorithm(String)
    case invalidFrameCount
    case invalidOptions
    case notEnoughImages(requested: Int, found: Int)
    case noImages
    case mismatchedDimensions
    case cannotLoadImage(String)
    case cannotReadCPU
    case stackFailed

    var errorDescription: String? {
        switch self {
        case .usage:
            "Usage: RawStackBenchmark <algorithm> <frame-count> <directory> <budget-MiB|0> <workers|0>"
        case .invalidAlgorithm(let name):
            "Unsupported algorithm '\(name)'. Run benchmark-raw-stack.sh --help for available algorithms."
        case .invalidFrameCount:
            "Frame count must be a positive integer."
        case .invalidOptions:
            "Memory budget and worker limit must be non-negative integers."
        case .notEnoughImages(let requested, let found):
            "Requested \(requested) images, but found only \(found) supported image files."
        case .noImages:
            "No input images were selected."
        case .mismatchedDimensions:
            "Selected images do not have matching dimensions after applying orientation."
        case .cannotLoadImage(let name):
            "Could not decode '\(name)'."
        case .cannotReadCPU:
            "Could not read process CPU time."
        case .stackFailed:
            "Stack combination or output rendering failed."
        }
    }
}
