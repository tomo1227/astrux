import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

nonisolated enum StackPixelCombiner {
    static let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    /// The default working format is half float. On iOS it truncates partial renders, and averaging frames
    /// cannot remove that bias, so anything that combines or measures pixels needs full float.
    static func makeContext() -> CIContext {
        CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])
    }

    static func maskExtrema(_ mask: CIImage, bounds: CGRect, context: CIContext) -> (min: Float, max: Float)? {
        let filter = CIFilter.areaMinMaxRed()
        filter.inputImage = mask
        filter.extent = bounds
        guard let extrema = filter.outputImage else { return nil }
        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            extrema, toBitmap: &pixel, rowBytes: 16, bounds: extrema.extent,
            format: .RGBAf, colorSpace: colorSpace
        )
        return (pixel[0], pixel[1])
    }

    static func renderImage(
        extent: CGRect, context: CIContext, memoryBudget: Int = StackMemoryPlanner.defaultBudget,
        stripHeightLimit: Int? = nil,
        progress: (Double) -> Void,
        stripImage: (CGRect) -> CIImage?
    ) -> (image: CGImage, linearPixels: Data)? {
        guard let outputSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = Int(extent.width)
        let height = Int(extent.height)
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (linearByteCount, linearOverflow) = pixelCount.multipliedReportingOverflow(by: 8)
        guard width > 0, height > 0, !pixelOverflow, !linearOverflow else { return nil }
        let (displayByteCount, displayOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        let (requiredBytes, requiredOverflow) = linearByteCount.addingReportingOverflow(displayByteCount)
        let (requiredWithReserve, reserveOverflow) = UInt64(requiredBytes)
            .addingReportingOverflow(256 * 1024 * 1024)
        let (_, linearRowOverflow) = width.multipliedReportingOverflow(
            by: LinearStackImage.Precision.full.bytesPerPixel)
        guard !displayOverflow, !requiredOverflow, !reserveOverflow, !linearRowOverflow else {
            return nil
        }
        if let available = ImageProcessingMemory.availableBytes,
            available < requiredWithReserve
        {
            return nil
        }
        guard
            let memoryLimitedStripRows = StackMemoryPlanner.outputStripHeight(
                width: width, height: height, budget: memoryBudget)
        else { return nil }
        #if os(macOS)
        guard stripHeightLimit.map({ $0 > 0 }) ?? true else { return nil }
        let stripRows = min(memoryLimitedStripRows, stripHeightLimit ?? height)
        #else
        let stripRows = min(memoryLimitedStripRows, max(1, height / 100))
        #endif
        let depth = OutputDepth.best(pixelCount: pixelCount, otherBytes: UInt64(linearByteCount))
        // Never larger than a row of the linear buffer, which was checked for overflow above.
        let rowBytes = width * depth.bytesPerPixel
        // The finished image and its display or save copy come first; extra linear precision uses what is left.
        let precision = LinearStackImage.Precision.best(
            pixelCount: pixelCount, otherBytes: UInt64(2 * height * rowBytes))
        let linearRowBytes = width * precision.bytesPerPixel
        guard let output = calloc(height, rowBytes) else { return nil }
        var ownsOutput = true
        defer { if ownsOutput { free(output) } }
        var linearOutput = Data(count: linearRowBytes * height)
        let renderedLinear = linearOutput.withUnsafeMutableBytes { linearBytes -> Bool in
            guard let linearBase = linearBytes.baseAddress else { return false }
            for top in Swift.stride(from: 0, to: height, by: stripRows) {
                guard !Task.isCancelled else { return false }
                let rows = min(stripRows, height - top)
                let bounds = CGRect(
                    x: extent.minX, y: extent.maxY - CGFloat(top + rows),
                    width: CGFloat(width), height: CGFloat(rows))
                let rendered = autoreleasepool {
                    guard let image = stripImage(bounds) else { return false }
                    context.render(
                        image, toBitmap: output + top * rowBytes, rowBytes: rowBytes, bounds: bounds,
                        format: depth.format, colorSpace: outputSpace
                    )
                    context.render(
                        image, toBitmap: linearBase.advanced(by: top * linearRowBytes),
                        rowBytes: linearRowBytes, bounds: bounds, format: precision.format,
                        colorSpace: colorSpace
                    )
                    return true
                }
                guard rendered else { return false }
                progress(Double(top + rows) / Double(height))
            }
            return true
        }
        guard renderedLinear else { return nil }
        guard
            let provider = CGDataProvider(
                dataInfo: nil, data: output, size: height * rowBytes,
                releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
            )
        else { return nil }
        ownsOutput = false
        guard
            let image = depth.image(width: width, height: height, provider: provider, colorSpace: outputSpace)
        else { return nil }
        return (image, linearOutput)
    }

    static func combine(
        _ images: [CIImage], weights: [Float], mode: StackMode, percentile: Double, sigma: Double,
        rejection: StackRejectionParameters = StackRejectionParameters(), encodedStep: Double = 0,
        extent: CGRect, context: CIContext, fractionalCoverage: Bool = false, preserveCoverage: Bool = false,
        memoryBudget: Int? = nil, workerLimit: Int? = nil
    ) -> CIImage? {
        let usesFrameWeights = mode == .weightedMean || mode == .drizzleIntegration
        guard !Task.isCancelled, !images.isEmpty, images.count == weights.count,
            !extent.isEmpty, !extent.isInfinite, extent == extent.integral,
            percentile.isFinite, sigma.isFinite, rejection.isFinite,
            !usesFrameWeights || weights.allSatisfy({ $0.isFinite && $0 > 0 }),
            mode != .drizzleIntegration || fractionalCoverage,
            !preserveCoverage || fractionalCoverage
        else { return nil }

        let width = Int(extent.width)
        let height = Int(extent.height)
        let (stride, strideOverflow) = width.multipliedReportingOverflow(by: 4)
        let (outputRowBytes, rowOverflow) = stride.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        let (outputByteCount, outputOverflow) = outputRowBytes.multipliedReportingOverflow(by: height)
        guard !strideOverflow, !rowOverflow, !outputOverflow else { return nil }
        let budget = memoryBudget ?? StackMemoryPlanner.defaultBudget(for: mode, frameCount: images.count)
        let streaming = StackMemoryPlanner.usesStreaming(mode)
        guard
            let plan = StackMemoryPlanner.plan(
                width: width, height: height, frameCount: images.count, mode: mode,
                preserveCoverage: preserveCoverage, budget: budget, workerLimit: workerLimit)
        else { return nil }
        let stripSize = plan.tileHeight * stride
        let inputCount = streaming ? stripSize : stripSize * images.count
        var output = Data(count: outputByteCount)
        let critical = mode == .generalizedESDMean ? StackRejection.esdCriticalValues(upTo: images.count) : []
        let p = Float(min(max(percentile, 0), 1))
        let k = Float(min(max(sigma, 0.1), 100))
        let minimumAlpha: Float = fractionalCoverage ? 0.0001 : 0.999
        let cancellation = withUnsafeCurrentTask { StackProcessingScheduler.CancellationState(task: $0) }
        let succeeded = output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let baseAddress = bytes.baseAddress else { return false }
            let writer = ConcurrentOutputWriter(baseAddress: baseAddress)
            return StackProcessingScheduler.run(
                plan: plan, cancellation: cancellation
            ) { worker, workerCount in
                var inputs = [Float](repeating: 0, count: inputCount)
                var tileOutput = [Float](repeating: 0, count: stripSize)
                var coverage = [Float](repeating: 0, count: streaming && preserveCoverage ? stripSize / 4 : 0)
                var samples = [SIMD3<Float>](repeating: .zero, count: streaming ? 0 : images.count)
                var channel = [Float](repeating: 0, count: streaming ? 0 : images.count)
                var scratch = [Float](repeating: 0, count: streaming ? 0 : images.count)

                for tileIndex in Swift.stride(from: worker, to: plan.tileCount, by: workerCount) {
                    guard !cancellation.isCancelled else { return false }
                    let top = tileIndex * plan.tileHeight
                    let rows = min(plan.tileHeight, height - top)
                    let bounds = CGRect(
                        x: extent.minX, y: extent.maxY - CGFloat(top + rows),
                        width: CGFloat(width), height: CGFloat(rows))
                    if streaming {
                        guard
                            combineStreamingStrip(
                                images, weights: weights, mode: mode, bounds: bounds, context: context,
                                stride: stride, componentCount: rows * stride, minimumAlpha: minimumAlpha,
                                fractionalCoverage: fractionalCoverage, preserveCoverage: preserveCoverage,
                                cancellation: cancellation, input: &inputs, output: &tileOutput, coverage: &coverage
                            )
                        else { return false }
                    } else {
                        inputs.withUnsafeMutableBufferPointer { buffer in
                            guard let start = buffer.baseAddress else { return }
                            for index in images.indices {
                                guard !cancellation.isCancelled else { return }
                                autoreleasepool {
                                    context.render(
                                        images[index], toBitmap: start + index * stripSize,
                                        rowBytes: stride * MemoryLayout<Float>.stride, bounds: bounds,
                                        format: .RGBAf, colorSpace: colorSpace
                                    )
                                }
                            }
                        }
                        guard !cancellation.isCancelled else { return false }
                        for row in 0..<rows {
                            if row.isMultiple(of: 16), cancellation.isCancelled { return false }
                            for column in Swift.stride(from: 0, to: stride, by: 4) {
                                let offset = row * stride + column
                                var count = 0
                                var maximumCoverage: Float = 0
                                for index in images.indices {
                                    let i = index * stripSize + offset
                                    let alpha = inputs[i + 3]
                                    guard alpha >= minimumAlpha, let rgb = sampleRGB(inputs, at: i, alpha: alpha)
                                    else { continue }
                                    samples[count] = rgb
                                    maximumCoverage = max(maximumCoverage, min(alpha, 1))
                                    count += 1
                                }
                                let rgb = combineSamples(
                                    samples, count: count, channel: &channel, scratch: &scratch,
                                    mode: mode, percentile: p, sigma: k, rejection: rejection,
                                    encodedStep: encodedStep, esdCritical: critical)
                                let alpha = preserveCoverage ? maximumCoverage : (count > 0 ? 1 : 0)
                                tileOutput[offset] = rgb.x * alpha
                                tileOutput[offset + 1] = rgb.y * alpha
                                tileOutput[offset + 2] = rgb.z * alpha
                                tileOutput[offset + 3] = alpha
                            }
                        }
                    }
                    guard !cancellation.isCancelled else { return false }
                    tileOutput.withUnsafeBytes { tile in
                        guard let source = tile.baseAddress else { return }
                        writer.baseAddress.advanced(by: top * outputRowBytes)
                            .copyMemory(from: source, byteCount: rows * outputRowBytes)
                    }
                }
                return true
            }
        }
        guard succeeded else { return nil }

        return CIImage(
            bitmapData: output, bytesPerRow: outputRowBytes,
            size: extent.size, format: .RGBAf, colorSpace: colorSpace
        ).transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    private static func combineStreamingStrip(
        _ images: [CIImage], weights: [Float], mode: StackMode, bounds: CGRect, context: CIContext,
        stride: Int, componentCount: Int, minimumAlpha: Float, fractionalCoverage: Bool, preserveCoverage: Bool,
        cancellation: StackProcessingScheduler.CancellationState,
        input: inout [Float], output: inout [Float], coverage: inout [Float]
    ) -> Bool {
        for offset in 0..<componentCount { output[offset] = 0 }
        for index in coverage.indices { coverage[index] = 0 }
        let isMean = mode == .mean || mode == .weightedMean || mode == .drizzleIntegration
        for index in images.indices {
            guard !cancellation.isCancelled else { return false }
            autoreleasepool {
                context.render(
                    images[index], toBitmap: &input, rowBytes: stride * MemoryLayout<Float>.stride,
                    bounds: bounds, format: .RGBAf, colorSpace: colorSpace)
            }
            for row in 0..<(componentCount / stride) {
                if row.isMultiple(of: 16), cancellation.isCancelled { return false }
                for column in Swift.stride(from: 0, to: stride, by: 4) {
                    let offset = row * stride + column
                    let alpha = input[offset + 3]
                    guard alpha >= minimumAlpha, let rgb = sampleRGB(input, at: offset, alpha: alpha) else {
                        continue
                    }
                    if preserveCoverage { coverage[offset / 4] = max(coverage[offset / 4], min(alpha, 1)) }
                    if isMean {
                        let frameWeight =
                            mode == .weightedMean || mode == .drizzleIntegration ? weights[index] : 1
                        let weight = frameWeight * (fractionalCoverage ? alpha : 1)
                        output[offset] += rgb.x * weight
                        output[offset + 1] += rgb.y * weight
                        output[offset + 2] += rgb.z * weight
                        output[offset + 3] += weight
                    } else if mode == .sum {
                        output[offset] += rgb.x
                        output[offset + 1] += rgb.y
                        output[offset + 2] += rgb.z
                        output[offset + 3] = 1
                    } else {
                        for component in 0..<3 {
                            output[offset + component] =
                                output[offset + 3] == 0
                                ? rgb[component]
                                : mode == .min
                                    ? min(output[offset + component], rgb[component])
                                    : max(output[offset + component], rgb[component])
                        }
                        output[offset + 3] = 1
                    }
                }
            }
        }
        if isMean || preserveCoverage {
            for offset in Swift.stride(from: 0, to: componentCount, by: 4) {
                let totalWeight = output[offset + 3]
                if totalWeight > 0 {
                    let alpha = preserveCoverage ? coverage[offset / 4] : 1
                    let factor = isMean ? alpha / totalWeight : alpha
                    output[offset] *= factor
                    output[offset + 1] *= factor
                    output[offset + 2] *= factor
                    output[offset + 3] = alpha
                }
            }
        }
        return true
    }

    private final class ConcurrentOutputWriter: @unchecked Sendable {
        // The scheduler assigns non-overlapping rows to workers and waits before the Data buffer is released.
        let baseAddress: UnsafeMutableRawPointer

        init(baseAddress: UnsafeMutableRawPointer) {
            self.baseAddress = baseAddress
        }
    }

    private static func sampleRGB(_ inputs: [Float], at index: Int, alpha: Float) -> SIMD3<Float>? {
        let premultiplied = SIMD3(inputs[index], inputs[index + 1], inputs[index + 2])
        let rgb = alpha == 1 ? premultiplied : premultiplied / alpha
        return rgb.x.isFinite && rgb.y.isFinite && rgb.z.isFinite ? rgb : nil
    }

    static func combineSamples(
        _ samples: [SIMD3<Float>], count: Int, channel: inout [Float], scratch: inout [Float],
        mode: StackMode, percentile: Float, sigma: Float,
        rejection: StackRejectionParameters, encodedStep: Double = 0, esdCritical: [Double]
    ) -> SIMD3<Float> {
        guard count > 0 else { return .zero }
        var combined = SIMD3<Float>.zero
        for component in 0..<3 {
            if count <= 16 {
                channel.withUnsafeMutableBufferPointer { buffer in
                    for index in 0..<count {
                        let value = samples[index][component]
                        var position = index
                        while position > 0, buffer[position - 1] > value {
                            buffer[position] = buffer[position - 1]
                            position -= 1
                        }
                        buffer[position] = value
                    }
                }
            } else {
                for index in 0..<count {
                    channel[index] = samples[index][component]
                }
                if mode == .percentileClipMean {
                    combined[component] = percentileClipMeanBySelection(
                        &channel, count: count, width: rejection.percentileClipWidth)
                    continue
                }
                if mode == .median || mode == .percentile {
                    combined[component] = quantileBySelection(
                        &channel, count: count, percentile: mode == .median ? 0.5 : percentile)
                    continue
                }
                channel.withUnsafeMutableBufferPointer { $0[..<count].sort() }
            }
            let sorted = channel.prefix(count)
            switch mode {
            case .sigmaClipMean, .kappaSigmaClipping:
                let values = sigmaClipped(sorted, sigma: sigma, centerOnMean: mode == .kappaSigmaClipping)
                combined[component] = values.reduce(0, +) / Float(values.count)
            case .minHorizonNoise, .maxHorizonAccuracy:
                combined[component] = horizonTrimmedMean(sigmaClipped(sorted, sigma: sigma, centerOnMean: false))
            case .percentileClipMean:
                combined[component] = StackRejection.percentileMean(
                    sorted, width: rejection.percentileClipWidth)
            case .madClipMean:
                combined[component] = StackRejection.madMean(
                    sorted, k: Double(sigma), encodedStep: encodedStep, scratch: &scratch)
            case .medianSigmaClipMean:
                combined[component] = StackRejection.medianSigmaMean(sorted, k: Double(sigma), scratch: &scratch)
            case .winsorizedSigmaClipMean:
                combined[component] = StackRejection.winsorizedMean(
                    sorted, k: Double(sigma), encodedStep: encodedStep)
            case .linearFitClipMean:
                combined[component] = StackRejection.linearFitMean(
                    sorted, k: rejection.linearFitFactor, scratch: &scratch)
            case .generalizedESDMean:
                combined[component] = StackRejection.esdMean(sorted, critical: esdCritical)
            default:
                combined[component] = quantile(sorted, percentile: mode == .median ? 0.5 : percentile)
            }
        }
        return combined
    }

    private static func percentileClipMeanBySelection(
        _ values: inout [Float], count: Int, width: Double
    ) -> Float {
        let middle = count / 2
        let upper = Double(select(&values, count: count, target: middle))
        let center: Double
        if count.isMultiple(of: 2) {
            var lower = Double(values[0])
            for index in 1..<middle {
                lower = max(lower, Double(values[index]))
            }
            center = (lower + upper) / 2
        } else {
            center = upper
        }

        let radius = width * abs(center)
        let low = center - radius
        let high = center + radius
        var sum = 0.0
        var keptCount = 0
        for value in values[..<count] {
            let sample = Double(value)
            if sample >= low && sample <= high {
                sum += sample
                keptCount += 1
            }
        }
        return keptCount == 0 ? Float(center) : Float(sum / Double(keptCount))
    }

    private static func quantileBySelection(
        _ values: inout [Float], count: Int, percentile: Float
    ) -> Float {
        let position = Float(count - 1) * percentile
        let low = Int(position)
        let high = min(low + 1, count - 1)
        let upper = select(&values, count: count, target: high)
        let lower: Float
        if low == high {
            lower = upper
        } else {
            var maximum = values[0]
            for index in 1..<high {
                maximum = max(maximum, values[index])
            }
            lower = maximum
        }
        return lower + (upper - lower) * (position - Float(low))
    }

    private static func select(_ values: inout [Float], count: Int, target: Int) -> Float {
        var lowerBound = 0
        var upperBound = count
        var remainingPartitions = 2 * (Int.bitWidth - count.leadingZeroBitCount)

        while upperBound - lowerBound > 1 {
            guard remainingPartitions > 0 else {
                values.withUnsafeMutableBufferPointer { buffer in
                    buffer[lowerBound..<upperBound].sort()
                }
                return values[target]
            }
            remainingPartitions -= 1

            let middle = lowerBound + (upperBound - lowerBound) / 2
            let pivot = medianOfThree(values[lowerBound], values[middle], values[upperBound - 1])
            var lessThan = lowerBound
            var current = lowerBound
            var greaterThan = upperBound
            while current < greaterThan {
                if values[current] < pivot {
                    values.swapAt(lessThan, current)
                    lessThan += 1
                    current += 1
                } else if values[current] > pivot {
                    greaterThan -= 1
                    values.swapAt(current, greaterThan)
                } else {
                    current += 1
                }
            }

            if target < lessThan {
                upperBound = lessThan
            } else if target >= greaterThan {
                lowerBound = greaterThan
            } else {
                return values[target]
            }
        }
        return values[target]
    }

    private static func medianOfThree(_ first: Float, _ second: Float, _ third: Float) -> Float {
        if first < second {
            if second < third { return second }
            return first < third ? third : first
        }
        if first < third { return first }
        return second < third ? third : second
    }

    static func quantile(_ sorted: [Float], percentile: Float) -> Float {
        quantile(sorted[...], percentile: percentile)
    }

    private static func quantile(_ sorted: ArraySlice<Float>, percentile: Float) -> Float {
        let index = Float(sorted.count - 1) * percentile
        let low = Int(index)
        let high = min(low + 1, sorted.count - 1)
        return sorted[low] + (sorted[high] - sorted[low]) * (index - Float(low))
    }

    private static func sigmaClipped(_ sorted: ArraySlice<Float>, sigma: Float, centerOnMean: Bool) -> ArraySlice<Float>
    {
        var values = sorted
        for _ in 0..<5 where values.count >= 3 {
            let mid = values.startIndex + values.count / 2
            let median = values.count.isMultiple(of: 2) ? (values[mid - 1] + values[mid]) * 0.5 : values[mid]
            let average = values.reduce(0, +) / Float(values.count)
            let variance = values.reduce(Float.zero) { $0 + ($1 - average) * ($1 - average) } / Float(values.count - 1)
            let radius = sigma * sqrt(variance)
            let center = centerOnMean ? average : median
            var next = values
            while let first = next.first, first < center - radius { next = next.dropFirst() }
            while let last = next.last, last > center + radius { next = next.dropLast() }
            guard !next.isEmpty, next.count < values.count else { break }
            values = next
        }
        return values
    }

    private static func horizonTrimmedMean(_ sorted: ArraySlice<Float>) -> Float {
        // Trimming both ends equally keeps the result centered on the noise.
        let lower = 0.25 * Float(sorted.count)
        let upper = 0.75 * Float(sorted.count)
        var sum: Float = 0
        // Each sample occupies one rank interval; include partial intervals at the trim boundaries.
        for rank in Int(lower)..<Int(upper.rounded(.up)) {
            let weight = min(upper, Float(rank + 1)) - max(lower, Float(rank))
            sum += sorted[sorted.startIndex + rank] * weight
        }
        return sum / (upper - lower)
    }
}
