import Accelerate
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

nonisolated enum StackPixelCombiner {
    static let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    static func stripHeight(width: Int, frameCount: Int) -> Int {
        max(1, (16 * 1024 * 1024) / (width * 4 * MemoryLayout<Float>.stride * frameCount))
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
        extent: CGRect, frameCount: Int, context: CIContext, progress: (Double) -> Void,
        stripImage: (CGRect) -> CIImage?
    ) -> CGImage? {
        guard let outputSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = Int(extent.width)
        let height = Int(extent.height)
        let rowBytes = width * 4
        let stripRows = stripHeight(width: width, frameCount: frameCount)
        var output = Data(count: height * rowBytes)
        let succeeded = output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { return false }
            var lastProgress = -1
            for top in Swift.stride(from: 0, to: height, by: stripRows) {
                guard !Task.isCancelled else { return false }
                let rows = min(stripRows, height - top)
                let bounds = CGRect(
                    x: extent.minX, y: extent.maxY - CGFloat(top + rows), width: CGFloat(width), height: CGFloat(rows))
                let rendered = autoreleasepool {
                    guard let image = stripImage(bounds) else { return false }
                    context.render(
                        image, toBitmap: base + top * rowBytes, rowBytes: rowBytes, bounds: bounds,
                        format: .RGBA8, colorSpace: outputSpace
                    )
                    return true
                }
                guard rendered else { return false }
                let percent = (top + rows) * 100 / height
                if percent / 5 != lastProgress {
                    lastProgress = percent / 5
                    progress(Double(percent) / 100)
                }
            }
            return true
        }
        guard succeeded, let provider = CGDataProvider(data: output as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: outputSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    static func combine(
        _ images: [CIImage], weights: [Float], mode: StackMode, percentile: Double, sigma: Double,
        extent: CGRect, context: CIContext
    ) -> CIImage? {
        guard !images.isEmpty, images.count == weights.count,
            !extent.isEmpty, !extent.isInfinite, extent == extent.integral,
            percentile.isFinite, sigma.isFinite,
            mode != .weightedMean || weights.allSatisfy({ $0.isFinite && $0 > 0 })
        else { return nil }

        let width = Int(extent.width)
        let height = Int(extent.height)
        let stride = width * 4
        // Keep only a strip of each input in float32; the full output uses float16.
        let rowsPerStrip = min(height, stripHeight(width: width, frameCount: images.count))
        let stripSize = rowsPerStrip * stride
        var inputs = [Float](repeating: 0, count: stripSize * images.count)
        var stripOutput = [Float](repeating: 0, count: stripSize)
        var output = Data(count: height * stride * MemoryLayout<UInt16>.stride)
        var samples = [SIMD3<Float>](repeating: .zero, count: images.count)
        var channel = [Float](repeating: 0, count: images.count)
        let p = Float(min(max(percentile, 0), 1))
        let k = Float(min(max(sigma, 0.1), 100))
        let isMean = mode == .mean || mode == .weightedMean
        let isMax = mode == .max
        let effectiveWeights = mode == .weightedMean ? weights : Array(repeating: 1, count: images.count)

        let succeeded = output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let result = bytes.baseAddress else { return false }
            for top in Swift.stride(from: 0, to: height, by: rowsPerStrip) {
                let rows = min(rowsPerStrip, height - top)
                let bounds = CGRect(
                    x: extent.minX, y: extent.maxY - CGFloat(top + rows), width: CGFloat(width), height: CGFloat(rows))
                inputs.withUnsafeMutableBufferPointer { buffer in
                    guard let start = buffer.baseAddress else { return }
                    for index in images.indices {
                        autoreleasepool {
                            context.render(
                                images[index], toBitmap: start + index * stripSize,
                                rowBytes: stride * MemoryLayout<Float>.stride, bounds: bounds,
                                format: .RGBAf, colorSpace: colorSpace
                            )
                        }
                    }
                }

                for offset in Swift.stride(from: 0, to: rows * stride, by: 4) {
                    var totalWeight: Float = 0
                    var sum = SIMD3<Float>.zero
                    var maximum = SIMD3<Float>(repeating: -.infinity)
                    var count = 0
                    for index in images.indices {
                        let i = index * stripSize + offset
                        let alpha = inputs[i + 3]
                        guard alpha >= 0.999 else { continue }
                        let premultiplied = SIMD3(inputs[i], inputs[i + 1], inputs[i + 2])
                        let rgb = alpha == 1 ? premultiplied : premultiplied / alpha
                        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { continue }

                        if isMean {
                            let weight = effectiveWeights[index]
                            sum += rgb * weight
                            totalWeight += weight
                        } else if isMax {
                            maximum = SIMD3(max(maximum.x, rgb.x), max(maximum.y, rgb.y), max(maximum.z, rgb.z))
                        } else {
                            samples[count] = rgb
                            count += 1
                        }
                    }

                    let rgb: SIMD3<Float>
                    switch mode {
                    case .mean, .weightedMean:
                        rgb = totalWeight > 0 ? sum / totalWeight : .zero
                    case .max:
                        rgb = maximum.x.isFinite ? maximum : .zero
                    case .median, .percentile, .sigmaClipMean:
                        var combined = SIMD3<Float>.zero
                        if count > 0 {
                            for component in 0..<3 {
                                if count <= 16 {
                                    for index in 0..<count {
                                        let value = samples[index][component]
                                        var position = index
                                        while position > 0, channel[position - 1] > value {
                                            channel[position] = channel[position - 1]
                                            position -= 1
                                        }
                                        channel[position] = value
                                    }
                                } else {
                                    for index in 0..<count {
                                        channel[index] = samples[index][component]
                                    }
                                    channel.withUnsafeMutableBufferPointer { $0[..<count].sort() }
                                }
                                let sorted = channel.prefix(count)
                                combined[component] =
                                    mode == .sigmaClipMean
                                    ? clippedMean(sorted, sigma: k)
                                    : quantile(sorted, percentile: mode == .median ? 0.5 : p)
                            }
                        }
                        rgb = combined
                    }
                    stripOutput[offset] = rgb.x
                    stripOutput[offset + 1] = rgb.y
                    stripOutput[offset + 2] = rgb.z
                    stripOutput[offset + 3] = totalWeight > 0 || maximum.x.isFinite || count > 0 ? 1 : 0
                }
                let status = stripOutput.withUnsafeMutableBytes { strip in
                    var source = vImage_Buffer(
                        data: strip.baseAddress, height: vImagePixelCount(rows), width: vImagePixelCount(stride),
                        rowBytes: stride * MemoryLayout<Float>.stride)
                    var destination = vImage_Buffer(
                        data: result + top * stride * MemoryLayout<UInt16>.stride,
                        height: vImagePixelCount(rows), width: vImagePixelCount(stride),
                        rowBytes: stride * MemoryLayout<UInt16>.stride)
                    return vImageConvert_PlanarFtoPlanar16F(&source, &destination, vImage_Flags(kvImageDoNotTile))
                }
                guard status == kvImageNoError else { return false }
            }
            return true
        }
        guard succeeded else { return nil }

        return CIImage(
            bitmapData: output, bytesPerRow: stride * MemoryLayout<UInt16>.stride,
            size: extent.size, format: .RGBAh, colorSpace: colorSpace
        ).transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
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

    private static func clippedMean(_ sorted: ArraySlice<Float>, sigma: Float) -> Float {
        var values = sorted
        for _ in 0..<5 where values.count >= 3 {
            let mid = values.startIndex + values.count / 2
            let median = values.count.isMultiple(of: 2) ? (values[mid - 1] + values[mid]) * 0.5 : values[mid]
            let average = values.reduce(0, +) / Float(values.count)
            let variance = values.reduce(Float.zero) { $0 + ($1 - average) * ($1 - average) } / Float(values.count)
            let radius = sigma * sqrt(variance)
            var next = values
            while let first = next.first, first < median - radius { next = next.dropFirst() }
            while let last = next.last, last > median + radius { next = next.dropLast() }
            guard !next.isEmpty, next.count < values.count else { break }
            values = next
        }
        return values.reduce(0, +) / Float(values.count)
    }
}
