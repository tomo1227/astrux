import CoreImage
import Foundation
import ImageIO
import Testing

@testable import Astrux

#if !os(macOS)
import UIKit
#endif

@MainActor
struct SharpeningTests {
    @Test(arguments: [SharpeningMethod.wiener, .waveletDenoise, .unsharp])
    func cancellationAfterProcessingDiscardsTheResult(_ method: SharpeningMethod) async throws {
        let extent = CGRect(x: 0, y: 0, width: 16, height: 16)
        let image = try #require(
            CIContext().createCGImage(CIImage(color: .gray).cropped(to: extent), from: extent))
        let task = Task {
            try await SharpeningProcessor.apply([method], to: StackImage(cgImage: image)) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test func assignsEveryMethodToOneProcessingStage() {
        for method in SharpeningMethod.allCases {
            let stageCount = [method.isCorrection, method.isDenoising, method.isSharpening].filter { $0 }.count
            #expect(stageCount == 1)
        }
        #expect(SharpeningMethod.splitBregman.isCorrection)
        #expect(SharpeningMethod.bm3d.isDenoising)
        #expect(SharpeningMethod.unsharp.isSharpening)
    }

    @Test func correctionKeepsMemoryForItsOutputWhileProcessingTiles() {
        let bytes = 14_016 * 9_344 * 4
        let oneGiB: UInt64 = 1024 * 1024 * 1024
        #expect(
            !SharpeningProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: false, availableBytes: oneGiB))
        #expect(
            SharpeningProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: true, availableBytes: oneGiB))
        #expect(
            !SharpeningProcessor.hasMemoryForOutput(byteCount: bytes, outputAllocated: true, availableBytes: oneGiB / 2)
        )
    }

    @Test(arguments: SharpeningMethod.allCases.filter { $0.isSharpening && !$0.isExternal })
    func sharpensSyntheticStarWithoutChangingFlatBackground(_ method: SharpeningMethod) throws {
        let side = 64
        let center = side / 2 * side + side / 2
        let background: Float = 0.12
        let star = (0..<(side * side)).map { i in
            let x = Float(i % side - side / 2)
            let y = Float(i / side - side / 2)
            return background + 0.4 * exp(-(x * x + y * y) / 8)
        }
        let kernel: [Float] = [0.031, 0.120, 0.223, 0.252, 0.223, 0.120, 0.031]
        let spectrum = try #require(SharpeningSpectrum(side: side, kernel: kernel))
        let weights = method == .spatialPSF ? [Float](repeating: 0.5, count: star.count) : []
        let output = try SharpeningProcessor.filter(
            star, method: method, side: side, spectrum: spectrum, spatialWeights: weights)
        let isFinite = output.allSatisfy(\.isFinite)
        #expect(isFinite)
        #expect(output[center] > star[center] + 0.01)
        #expect(abs(output[0] - background) < 0.001)
        #expect(
            (output[center + 2] - background) / (output[center] - background)
                < (star[center + 2] - background) / (star[center] - background))
    }

    @Test(arguments: [
        SharpeningMethod.trackingHorizontal, .trackingVertical, .trackingDiagonalDown, .trackingDiagonalUp,
    ])
    func correctsSyntheticTrackingBlur(_ method: SharpeningMethod) throws {
        let side = 64
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side - 32)
            let y = Float(i / side - 32)
            return 0.1 + 0.5 * exp(-(x * x + y * y) / 2)
        }
        let direction = try #require(method.trackingDirection)
        let diagonal = direction.x != 0 && direction.y != 0
        let blurred = clean.indices.map { i in
            let x = Float(i % side)
            let y = Float(i / side)
            return (-3...3).reduce(Float.zero) { total, d in
                let distance = Float(d) * (diagonal ? 1 / sqrt(2) : 1)
                let sx = x + distance * direction.x
                let sy = y + distance * direction.y
                let x0 = Int(floor(sx))
                let y0 = Int(floor(sy))
                let wx = sx - Float(x0)
                let wy = sy - Float(y0)
                func sample(_ dx: Int, _ dy: Int) -> Float {
                    let px = min(max(x0 + dx, 0), side - 1)
                    let py = min(max(y0 + dy, 0), side - 1)
                    return clean[py * side + px]
                }
                let top = sample(0, 0) * (1 - wx) + sample(1, 0) * wx
                let bottom = sample(0, 1) * (1 - wx) + sample(1, 1) * wx
                return total + (top * (1 - wy) + bottom * wy) / 7
            }
        }
        let spectrum = try #require(SharpeningSpectrum(side: side, trackingDirection: direction))
        let restored = try SharpeningProcessor.filter(blurred, method: method, side: side, spectrum: spectrum)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(abs(restored[0] - 0.1) < 0.001)
    }

    @Test(arguments: [SharpeningMethod.astigmatismHorizontal, .astigmatismVertical])
    func correctsSyntheticAnisotropicBlur(_ method: SharpeningMethod) throws {
        let side = 64
        let sigmas = try #require(method.astigmatismSigmas)
        func kernel(_ sigma: Float) -> [Float] {
            let radius = Int(ceil(3 * sigma))
            let values = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
            let total = values.reduce(0, +)
            return values.map { $0 / total }
        }
        let horizontal = kernel(sigmas.x)
        let vertical = kernel(sigmas.y)
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side - 32)
            let y = Float(i / side - 32)
            return 0.1 + 0.5 * exp(-(x * x + y * y) / 2)
        }
        let blurred = clean.indices.map { i in
            let x = i % side
            let y = i / side
            var value: Float = 0
            for (ky, wy) in vertical.enumerated() {
                for (kx, wx) in horizontal.enumerated() {
                    let sx = min(max(x + kx - horizontal.count / 2, 0), side - 1)
                    let sy = min(max(y + ky - vertical.count / 2, 0), side - 1)
                    value += clean[sy * side + sx] * wx * wy
                }
            }
            return value
        }
        let spectrum = try #require(SharpeningSpectrum(side: side, kernel: horizontal, verticalKernel: vertical))
        let restored = try SharpeningProcessor.filter(blurred, method: method, side: side, spectrum: spectrum)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(abs(restored[0] - 0.1) < 0.001)
    }

    @Test func correctsSpatiallyVaryingAstigmatism() throws {
        let side = 64
        let weights = SharpeningProcessor.spatialAstigmatismWeights(
            originX: 0, originY: 0, width: side, height: side, side: side)
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side)
            let y = Float(i / side)
            let star = exp(-((x - 49) * (x - 49) + (y - 32) * (y - 32)) / 2)
            return 0.1 + 0.5 * star
        }
        let blurred = try SharpeningProcessor.spatialAstigmatismForward(
            clean, side: side, weights: weights, adjoint: false)
        let restored = try SharpeningProcessor.spatialAstigmatismDeconvolution(blurred, side: side, weights: weights)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(weights[1][32 * side + 49] > weights[2][32 * side + 49])
        #expect(weights[2][49 * side + 32] > weights[1][49 * side + 32])
        let x = clean.map { $0 - 0.1 }
        let y = x.indices.map { index -> Float in
            let col = index % side
            let row = index / side
            guard (16..<48).contains(col), (16..<48).contains(row) else { return 0 }
            return Float((index * 17) % 29) / 29
        }
        let forward = try SharpeningProcessor.spatialAstigmatismForward(x, side: side, weights: weights, adjoint: false)
        let adjoint = try SharpeningProcessor.spatialAstigmatismForward(y, side: side, weights: weights, adjoint: true)
        let left = zip(forward, y).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        let right = zip(x, adjoint).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        #expect(abs(left - right) < 0.001)
    }

    @Test func restoresMultipleNoisyFramesAndRespectsCoverage() throws {
        let side = 64
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side - 32)
            let y = Float(i / side - 32)
            return 0.1 + 0.5 * exp(-(x * x + y * y) / 2)
        }
        let gaussian = (-4...4).map { exp(-Float($0 * $0) / (2 * 1.1 * 1.1)) }
        let sum = gaussian.reduce(0, +)
        let kernel = gaussian.flatMap { y in gaussian.map { x in x * y / (sum * sum) } }
        let blurred = try SharpeningProcessor.kernelConvolution(clean, side: side, kernel: kernel, kernelSide: 9)
        let first = blurred.enumerated().map { max(0, $1 + deterministicNoise($0) * 0.01) }
        let second = blurred.enumerated().map { max(0, $1 + deterministicNoise($0 + 5000) * 0.01) }
        let mask = [Float](repeating: 1, count: clean.count)
        let initial = zip(first, second).map { ($0 + $1) / 2 }
        let restored = try SharpeningProcessor.multiFrameDeconvolution(
            initial, side: side, observations: [first, second], masks: [mask, mask])
        let before = zip(initial, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        let empty = [Float](repeating: 0, count: clean.count)
        let unchanged = try SharpeningProcessor.multiFrameDeconvolution(
            initial, side: side, observations: [first, second], masks: [empty, empty])
        #expect(unchanged == initial)
        #expect(throws: SharpeningProcessor.Failure.invalidRestorationFrames) {
            try SharpeningProcessor.multiFrameDeconvolution(
                initial, side: side, observations: [first], masks: [mask])
        }
    }

    @Test func alignsAndRestoresSourceFrames() async throws {
        let side = 128
        let stars = [(19, 29), (47, 44), (91, 38), (21, 85), (58, 70), (100, 99), (40, 112), (78, 93)]
        func frame(offsetX: Int) throws -> StackImage {
            let values: [Float] = (0..<(side * side)).flatMap { index in
                let x = Float(index % side - offsetX)
                let y = Float(index / side)
                let value = stars.reduce(Float(0.05)) { total, star in
                    let dx = x - Float(star.0)
                    let dy = y - Float(star.1)
                    return total + 0.8 * exp(-(dx * dx + dy * dy) / 5)
                }
                return [value, value, value, 1]
            }
            let extent = CGRect(x: 0, y: 0, width: side, height: side)
            let image = CIImage(
                bitmapData: values.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
                size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
            let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let cgImage = try #require(CIContext().createCGImage(image, from: extent, format: .RGBA8, colorSpace: srgb))
            return StackImage(cgImage: cgImage)
        }
        let first = try frame(offsetX: 0)
        let second = try frame(offsetX: 2)
        let input = SharpeningProcessor.RestorationInput(
            images: [first, second], groundBrushMask: [], brushMaskResolution: 2, options: StarProtection())
        let aligned = try #require(
            ImageStackProcessor.restorationFrames(
                from: input.images, groundBrushMask: [], brushMaskResolution: 2, options: input.options))
        #expect(aligned.count == 2)
        #expect(aligned[0].extent == CGRect(x: 0, y: 0, width: side, height: side))
        // The second photo moves two pixels left, so nothing covers the right edge.
        var edge = [Float](repeating: 0, count: 8)
        CIContext().render(
            aligned[1], toBitmap: &edge, rowBytes: 32, bounds: CGRect(x: side - 2, y: 64, width: 2, height: 1),
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        #expect(edge[7] == 0)
        await #expect(throws: SharpeningProcessor.Failure.invalidRestorationFrames) {
            try await SharpeningProcessor.apply([.multiFrameRestoration], to: first)
        }
        let restored = try await SharpeningProcessor.apply(
            [.multiFrameRestoration], to: first, restorationInput: input)
        let image = try #require(ImageStackProcessor.normalizedCIImage(from: restored))
        #expect(image.extent.size == CGSize(width: side, height: side))
    }

    @Test func correctsSpatiallyVaryingRadialComa() throws {
        let side = 64
        let weights = SharpeningProcessor.radialComaWeights(
            originX: 0, originY: 0, width: side, height: side, side: side)
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side)
            let y = Float(i / side)
            let center = exp(-((x - 32) * (x - 32) + (y - 32) * (y - 32)) / 2)
            let corner = exp(-((x - 49) * (x - 49) + (y - 47) * (y - 47)) / 2)
            return 0.1 + 0.4 * (center + corner)
        }
        let blurred = try SharpeningProcessor.radialComaForward(clean, side: side, weights: weights, adjoint: false)
        let restored = try SharpeningProcessor.filter(
            blurred, method: .radialComa, side: side, spectrum: nil, comaWeights: weights)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(restored.allSatisfy { $0.isFinite && $0 >= 0 })
        let corner = 47 * side + 49
        #expect(weights[1][corner] > 0 && weights[3][corner] > 0)
    }

    @Test func radialComaForwardAndAdjointAgreeAwayFromTileEdges() throws {
        let side = 64
        let weights = SharpeningProcessor.radialComaWeights(
            originX: 0, originY: 0, width: side, height: side, side: side)
        let x = (0..<(side * side)).map { i -> Float in
            let col = i % side
            let row = i / side
            guard (16..<48).contains(col), (16..<48).contains(row) else { return 0 }
            return Float((i * 13) % 31) / 31
        }
        let y = (0..<(side * side)).map { i -> Float in
            let col = i % side
            let row = i / side
            guard (16..<48).contains(col), (16..<48).contains(row) else { return 0 }
            return Float((i * 17) % 29) / 29
        }
        let forward = try SharpeningProcessor.radialComaForward(x, side: side, weights: weights, adjoint: false)
        let adjoint = try SharpeningProcessor.radialComaForward(y, side: side, weights: weights, adjoint: true)
        let left = zip(forward, y).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        let right = zip(x, adjoint).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        #expect(abs(left - right) < 0.001)
    }

    @Test func correctsSpatiallyVaryingSagittalFlare() throws {
        let side = 64
        let weights = SharpeningProcessor.sagittalFlareWeights(
            originX: 0, originY: 0, width: side, height: side, side: side)
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side)
            let y = Float(i / side)
            let corner = exp(-((x - 49) * (x - 49) + (y - 47) * (y - 47)) / 2)
            return 0.1 + 0.5 * corner
        }
        let blurred = try SharpeningProcessor.sagittalFlareForward(clean, side: side, weights: weights, adjoint: false)
        let restored = try SharpeningProcessor.filter(
            blurred, method: .sagittalFlare, side: side, spectrum: nil, comaWeights: weights)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(restored.allSatisfy { $0.isFinite && $0 >= 0 })

        let x = clean.map { $0 - 0.1 }
        let y = x.indices.map { index -> Float in
            let col = index % side
            let row = index / side
            guard (16..<48).contains(col), (16..<48).contains(row) else { return 0 }
            return Float((index * 17) % 29) / 29
        }
        let forward = try SharpeningProcessor.sagittalFlareForward(x, side: side, weights: weights, adjoint: false)
        let adjoint = try SharpeningProcessor.sagittalFlareForward(y, side: side, weights: weights, adjoint: true)
        let left = zip(forward, y).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        let right = zip(x, adjoint).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        #expect(abs(left - right) < 0.001)
    }

    @Test func radialComaDoesNotCreateATileSeam() async throws {
        let context = CIContext()
        let extent = CGRect(x: 0, y: 0, width: 321, height: 80)
        let input = CIImage(color: CIColor(red: 0.15, green: 0.15, blue: 0.15)).cropped(to: extent)
        let source = StackImage(cgImage: try #require(context.createCGImage(input, from: extent)))
        let (updates, continuation) = AsyncStream<Double>.makeStream()
        defer { continuation.finish() }
        let corrected = try await SharpeningProcessor.apply(
            [.radialComa], to: source, progress: { continuation.yield($0) })
        continuation.finish()
        var progress: [Double] = []
        for await fraction in updates { progress.append(fraction) }
        #expect(progress == [0.5, 1])
        let result = try #require(ImageStackProcessor.normalizedCIImage(from: corrected))
        #expect(result.extent == extent)
        let left = pixel(result, at: CGPoint(x: 319, y: 40), context: context)
        let right = pixel(result, at: CGPoint(x: 320, y: 40), context: context)
        #expect(abs(left - right) < 0.005)
    }

    @Test func appliesTrackingCorrectionAndGaussianWienerTogether() async throws {
        let context = CIContext()
        let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
        let background = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: extent)
        let streak = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4))
            .cropped(to: CGRect(x: 29, y: 32, width: 7, height: 1))
        let input = streak.composited(over: background)
        let source = StackImage(cgImage: try #require(context.createCGImage(input, from: extent)))
        let corrected = try await SharpeningProcessor.apply([.trackingHorizontal, .wiener], to: source)
        let result = try #require(ImageStackProcessor.normalizedCIImage(from: corrected))
        #expect(result.extent == extent)
        #expect(
            pixel(result, at: CGPoint(x: 32, y: 32), context: context)
                > pixel(input, at: CGPoint(x: 32, y: 32), context: context))
    }

    @Test(arguments: [
        (SIMD2<Float>(2, 1), SIMD2<Float>(-1, -2)), (SIMD2(0.3, -0.4), SIMD2(-0.5, 0.5)),
        (SIMD2(1.5, 0.7), SIMD2(-0.8, 1.3)),
    ])
    func registersColorChannelsUsingSelectedStars(red: SIMD2<Float>, blue: SIMD2<Float>) async throws {
        let side = 128
        let centers = [SIMD2(32, 32), SIMD2(96, 32), SIMD2(32, 96), SIMD2(96, 96)]
        let pixels: [Float] = (0..<(side * side)).flatMap { i in
            let x = Float(i % side)
            let y = Float(i / side)
            func value(_ dx: Float, _ dy: Float) -> Float {
                centers.reduce(Float(0.05)) { total, center in
                    let xx = x - Float(center.x) - dx
                    let yy = y - Float(center.y) - dy
                    return total + 0.5 * exp(-(xx * xx + yy * yy) / 5)
                }
            }
            return [value(red.x, red.y), value(0, 0), value(blue.x, blue.y), 1]
        }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        let stars = centers.map { CGPoint(x: Double($0.x) / Double(side), y: Double($0.y) / Double(side)) }
        let context = CIContext()
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let cgImage = try #require(context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: colorSpace))
        let original = StackImage(cgImage: cgImage)
        await #expect(throws: SharpeningProcessor.Failure.insufficientChromaticStars) {
            try await SharpeningProcessor.apply([.rgbRegistration], to: original, stars: Array(stars.prefix(2)))
        }
        let corrected = try await SharpeningProcessor.apply([.rgbRegistration], to: original, stars: stars)
        let output = try #require(ImageStackProcessor.normalizedCIImage(from: corrected))
        func mismatch(_ image: CIImage) -> Float {
            var rgba = [Float](repeating: 0, count: side * side * 4)
            context.render(
                image, toBitmap: &rgba, rowBytes: side * 16, bounds: extent,
                format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
            return stride(from: 0, to: rgba.count, by: 4).reduce(Float.zero) {
                $0 + abs(rgba[$1] - rgba[$1 + 1]) + abs(rgba[$1 + 2] - rgba[$1 + 1])
            }
        }
        #expect(mismatch(output) < mismatch(CIImage(cgImage: cgImage)) * 0.2)
        let linear = try #require(StackPixelCombiner.colorSpace)
        let remaining = try ChromaticRegistration.estimate(
            image: output, stars: stars, context: context, colorSpace: linear)
        for shift in [remaining.red, remaining.blue] {
            #expect(abs(shift.x) < 0.05 && abs(shift.y) < 0.05, "\(remaining)")
        }
    }

    @Test func colorRegistrationKeepsUnshiftedPixels() {
        let side = 8
        let original = (0..<(side * side * 4)).map { $0 % 4 == 3 ? 1 : Float($0 % 37) / 37 }
        var pixels = original
        ChromaticRegistration.apply(.init(red: .zero, blue: SIMD2(1, 0)), to: &pixels, side: side)
        for index in 0..<(side * side) {
            #expect(pixels[4 * index] == original[4 * index])
            let source = index % side == side - 1 ? index : index + 1
            #expect(abs(pixels[4 * index + 2] - original[4 * source + 2]) < 1e-6)
        }
    }

    @Test func deconvolvesEachColorUsingItsFittedPSF() async throws {
        let side = 128
        let centers = [SIMD2(32, 32), SIMD2(96, 32), SIMD2(32, 96), SIMD2(96, 96)]
        let sigmas: [Float] = [1.2, 1.8, 2.4]
        let pixels: [Float] = (0..<(side * side)).flatMap { i in
            let x = Float(i % side)
            let y = Float(i / side)
            return sigmas.map { sigma in
                centers.reduce(Float(0.03)) { total, center in
                    let dx = x - Float(center.x)
                    let dy = y - Float(center.y)
                    return total + 0.45 * exp(-(dx * dx + dy * dy) / (2 * sigma * sigma))
                }
            } + [1]
        }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let context = CIContext()
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let cgImage = try #require(context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: srgb))
        let source = StackImage(cgImage: cgImage)
        let positions = centers.map {
            CGPoint(x: Double($0.x) / Double(side), y: 1 - Double($0.y) / Double(side))
        }
        let scales = try StarPSF.channelGaussianScales(image: source, positions: positions)
        for (fitted, expected) in zip(scales, sigmas) {
            #expect(abs(fitted - expected) < 0.2)
        }
        await #expect(throws: SharpeningProcessor.Failure.insufficientChannelPSFStars) {
            try await SharpeningProcessor.apply([.channelPSF], to: source, stars: Array(positions.prefix(2)))
        }
        let restored = try await SharpeningProcessor.apply([.channelPSF], to: source, stars: positions)
        let output = try #require(ImageStackProcessor.normalizedCIImage(from: restored))
        var before = [Float](repeating: 0, count: 4)
        var after = before
        let pixelBounds = CGRect(x: 32, y: 32, width: 1, height: 1)
        context.render(
            CIImage(cgImage: cgImage), toBitmap: &before, rowBytes: 16, bounds: pixelBounds,
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        context.render(
            output, toBitmap: &after, rowBytes: 16, bounds: pixelBounds,
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        for channel in 0..<3 { #expect(after[channel] > before[channel] + 0.02) }
    }

    @Test func estimatesAndDeconvolvesAnAsymmetricStarKernel() async throws {
        let side = 128
        let centers = [SIMD2(32, 32), SIMD2(96, 32), SIMD2(32, 96), SIMD2(96, 96)]
        var clean = [Float](repeating: 0.02, count: side * side)
        for center in centers { clean[center.y * side + center.x] = 0.82 }
        var kernel = [Float](repeating: 0, count: 11 * 11)
        for (offset, weight) in [Float(0.4), 0.2, 0.1].enumerated() {
            kernel[5 * 11 + 5 + offset] = weight
        }
        kernel[6 * 11 + 5] = 0.2
        kernel[7 * 11 + 5] = 0.1
        let blurred = try SharpeningProcessor.kernelConvolution(clean, side: side, kernel: kernel, kernelSide: 11)
        let rgba: [Float] = blurred.flatMap { [$0, $0, $0, 1] }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let image = CIImage(
            bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let context = CIContext()
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let cgImage = try #require(context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: srgb))
        let source = StackImage(cgImage: cgImage)
        let positions = centers.map {
            CGPoint(x: Double($0.x) / Double(side), y: 1 - Double($0.y) / Double(side))
        }
        let estimated = try StarPSF.estimatedKernel(image: source, positions: positions)
        #expect(abs(estimated.reduce(0, +) - 1) < 0.0001)
        #expect(estimated[5 * 11 + 5] > 0.3)
        #expect(estimated[5 * 11 + 4] > estimated[5 * 11 + 6])
        #expect(estimated[4 * 11 + 5] > estimated[6 * 11 + 5])
        await #expect(throws: SharpeningProcessor.Failure.insufficientKernelStars) {
            try await SharpeningProcessor.apply([.estimatedBlur], to: source, stars: Array(positions.prefix(2)))
        }
        let restored = try SharpeningProcessor.estimatedKernelDeconvolution(blurred, side: side, kernel: estimated)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(restored, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        let output = try await SharpeningProcessor.apply([.estimatedBlur], to: source, stars: positions)
        let result = try #require(ImageStackProcessor.normalizedCIImage(from: output))
        let cleanRGBA: [Float] = clean.flatMap { [$0, $0, $0, 1] }
        let ideal = CIImage(
            bitmapData: cleanRGBA.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        func error(_ image: CIImage) -> Float {
            var actual = [Float](repeating: 0, count: side * side * 4)
            var reference = actual
            context.render(
                image, toBitmap: &actual, rowBytes: side * 16, bounds: extent,
                format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
            context.render(
                ideal, toBitmap: &reference, rowBytes: side * 16, bounds: extent,
                format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
            return stride(from: 0, to: actual.count, by: 4).reduce(Float.zero) {
                $0 + pow(actual[$1] - reference[$1], 2)
            }
        }
        #expect(error(result) < error(CIImage(cgImage: cgImage)))
        let blind = try await SharpeningProcessor.apply([.blindDeconvolution], to: source, stars: positions)
        let blindResult = try #require(ImageStackProcessor.normalizedCIImage(from: blind))
        #expect(error(blindResult) < error(CIImage(cgImage: cgImage)))
    }

    @Test func blindDeconvolutionUpdatesKernelAndRestoresImage() throws {
        let side = 64
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side - 32)
            let y = Float(i / side - 32)
            return 0.05 + 0.5 * exp(-(x * x + y * y) / 2)
        }
        func gaussianKernel(sigmaX: Float, sigmaY: Float) -> [Float] {
            var kernel = (0..<(11 * 11)).map { i -> Float in
                let x = Float(i % 11 - 5)
                let y = Float(i / 11 - 5)
                return exp(-x * x / (2 * sigmaX * sigmaX) - y * y / (2 * sigmaY * sigmaY))
            }
            let sum = kernel.reduce(0, +)
            for i in kernel.indices { kernel[i] /= sum }
            return kernel
        }
        let trueKernel = gaussianKernel(sigmaX: 2, sigmaY: 1)
        let initial = gaussianKernel(sigmaX: 1.4, sigmaY: 1.4)
        let blurred = try SharpeningProcessor.kernelConvolution(
            clean, side: side, kernel: Array(trueKernel.reversed()), kernelSide: 11)
        let result = try SharpeningProcessor.blindDeconvolution(blurred, side: side, initialKernel: initial)
        let before = zip(blurred, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let after = zip(result.image, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        #expect(after < before)
        #expect(abs(result.kernel.reduce(0, +) - 1) < 0.0001)
        #expect(zip(result.kernel, initial).reduce(Float.zero) { $0 + abs($1.0 - $1.1) } > 0.0001)
        #expect(result.kernel.allSatisfy { $0.isFinite && $0 >= 0 })
    }

    @Test(arguments: [SharpeningMethod.nonLocalMeans, .waveletDenoise, .bm3d])
    func denoisesLuminanceAndKeepsFlatAreas(_ method: SharpeningMethod) throws {
        let side = 64
        let clean = (0..<(side * side)).map { i -> Float in
            let x = Float(i % side - 32)
            let y = Float(i / side - 32)
            return 0.15 + 0.3 * exp(-(x * x + y * y) / 18)
        }
        let noisy = clean.enumerated().map { i, value in
            value + deterministicNoise(i) * 0.06
        }
        let filtered = try SharpeningProcessor.filter(noisy, method: method, side: side, spectrum: nil)
        let originalError = zip(noisy, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let filteredError = zip(filtered, clean).reduce(Float.zero) { $0 + pow($1.0 - $1.1, 2) }
        let isFinite = filtered.allSatisfy(\.isFinite)
        #expect(isFinite)
        #expect(filteredError < originalError * 0.8)
        #expect(filtered[32 * side + 32] > 0.35)
        let flat = [Float](repeating: 0.15, count: side * side)
        let flatResult = try SharpeningProcessor.filter(flat, method: method, side: side, spectrum: nil)
        #expect(flatResult.allSatisfy { abs($0 - 0.15) < 0.0001 })
    }

    @Test(arguments: [SharpeningMethod.nonLocalMeans, .waveletDenoise, .bm3d], [Float(0.0005), 0.005, 0.03])
    func denoisingAdaptsToTheNoiseAndKeepsFaintStars(_ method: SharpeningMethod, deviation: Float) throws {
        let side = 128
        let centers = stride(from: 20, to: 120, by: 24).flatMap { y in
            stride(from: 20, to: 120, by: 24).map { x in (x, y) }
        }
        var random = SeededNoise(seed: 12)
        var signal = [Float](repeating: 0.1, count: side * side)
        for (x, y) in centers {
            for dy in -6...6 {
                for dx in -6...6 {
                    signal[(y + dy) * side + x + dx] += 10 * deviation * exp(-Float(dx * dx + dy * dy) / 3.4)
                }
            }
        }
        let noisy = signal.map { $0 + deviation * Float(random.next()) }
        let filtered = try SharpeningProcessor.filter(noisy, method: method, side: side, spectrum: nil)
        let peaks = centers.map { x, y in (filtered[y * side + x] - 0.1) / (10 * deviation) }
        #expect(peaks.reduce(0, +) / Float(peaks.count) > 0.9)
        let background = signal.indices.filter { signal[$0] == 0.1 }
        let remaining = background.reduce(Float.zero) { $0 + pow(filtered[$1] - 0.1, 2) } / Float(background.count)
        #expect(remaining.squareRoot() < 0.45 * deviation)
    }

    @Test func laterDenoisingUsesTheNoiseLeftByEarlierDenoising() throws {
        let side = 256
        var random = SeededNoise(seed: 3)
        let pixels: [Float] = (0..<(side * side)).flatMap { index -> [Float] in
            // The left half is a rough landscape, which must not raise the estimate.
            let deviation: Float = index % side < side / 2 ? 0.05 : 0.004
            let value = 0.2 + deviation * Float(random.next())
            return [value, value, value, 1]
        }
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
        let noise = try ImageNoise.beforeEach([.nonLocalMeans, .unsharp, .bm3d], in: image, context: CIContext())
        #expect(noise.count == 2)
        let first = try #require(noise[.nonLocalMeans])
        let second = try #require(noise[.bm3d])
        #expect(abs(first.pixel / 0.004 - 1) < 0.1, "\(first.pixel)")
        #expect(second.pixel < 0.5 * first.pixel)
    }

    @Test(arguments: [SharpeningMethod.nonLocalMeans, .waveletDenoise, .bm3d])
    func appliesDenoisingToFullResolutionImage(_ method: SharpeningMethod) async throws {
        let side = 64
        let pixels: [Float] = (0..<(side * side)).flatMap { i in
            let noise = deterministicNoise(i) * 0.06
            let value: Float = 0.15 + noise
            return [value, value, value, 1]
        }
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let image = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: extent.size, format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        let context = CIContext()
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let original = try #require(context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: colorSpace))
        let result = try await SharpeningProcessor.apply([method], to: StackImage(cgImage: original))
        let output = try #require(ImageStackProcessor.normalizedCIImage(from: result))
        #expect(output.extent == extent)
        func error(_ source: CIImage) -> Float {
            var rgba = [Float](repeating: 0, count: side * side * 4)
            context.render(
                source, toBitmap: &rgba, rowBytes: side * 16, bounds: extent,
                format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace)
            return stride(from: 0, to: rgba.count, by: 4).reduce(Float.zero) {
                $0 + pow(rgba[$1] - 0.15, 2)
            }
        }
        #expect(error(output) < error(CIImage(cgImage: original)) * 0.85)
    }

    @Test func appliesMethodsInOrderAtFullResolution() async throws {
        let context = CIContext()
        let extent = CGRect(x: 0, y: 0, width: 393, height: 401)
        let background = CIImage(color: CIColor(red: 0.15, green: 0.15, blue: 0.15)).cropped(to: extent)
        let star = CIImage(color: CIColor(red: 0.55, green: 0.55, blue: 0.55))
            .cropped(to: CGRect(x: 382, y: 391, width: 3, height: 3))
        let image = star.composited(over: background)
        let source = StackImage(cgImage: try #require(context.createCGImage(image, from: extent)))
        let first = try await SharpeningProcessor.apply([.richardsonLucy, .multiscaleMedian], to: source)
        let second = try await SharpeningProcessor.apply([.multiscaleMedian, .richardsonLucy], to: source)
        let firstImage = try #require(ImageStackProcessor.normalizedCIImage(from: first))
        let secondImage = try #require(ImageStackProcessor.normalizedCIImage(from: second))
        #expect(firstImage.extent == extent)
        let point = CGPoint(x: 383, y: 392)
        #expect(pixel(firstImage, at: point, context: context) > pixel(image, at: point, context: context))
        #expect(
            abs(pixel(firstImage, at: point, context: context) - pixel(secondImage, at: point, context: context))
                > 0.002)
        #expect(
            abs(
                pixel(firstImage, at: CGPoint(x: 383, y: 8), context: context)
                    - pixel(image, at: CGPoint(x: 383, y: 8), context: context)) < 0.01)
    }

    @Test func spatialPSFUsesDifferentBlurModelsAcrossTheImage() throws {
        let side = 48
        let star = (0..<(side * side)).map { i in
            let x = Float(i % side - side / 2)
            let y = Float(i / side - side / 2)
            return 0.12 + 0.4 * exp(-(x * x + y * y) / 8)
        }
        let nearCenter = try SharpeningProcessor.filter(
            star, method: .spatialPSF, side: side, spectrum: nil,
            spatialWeights: [Float](repeating: 0, count: star.count))
        let nearEdge = try SharpeningProcessor.filter(
            star, method: .spatialPSF, side: side, spectrum: nil,
            spatialWeights: [Float](repeating: 1, count: star.count))
        let peak = side / 2 * side + side / 2
        #expect(nearEdge[peak] > nearCenter[peak] + 0.02)
    }

    @Test func externalTIFFRoundTripRejectsMismatchedDimensions() async throws {
        let context = CIContext()
        func image(width: Int) throws -> StackImage {
            let extent = CGRect(x: 0, y: 0, width: width, height: 13)
            let input = CIImage(color: .gray).cropped(to: extent)
            return StackImage(cgImage: try #require(context.createCGImage(input, from: extent)))
        }
        let original = try image(width: 11)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("tiff")
        let data = try await SharpeningProcessor.externalInput(original)
        let tiff = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let rendered = try #require(CGImageSourceCreateImageAtIndex(tiff, 0, nil))
        #expect(rendered.bitsPerComponent == 16)
        try data.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let output = try await SharpeningProcessor.readExternalOutput(path, matching: original)
        #expect(output.size == original.size)
        let different = try image(width: 12)
        await #expect(throws: SharpeningProcessor.Failure.invalidExternalImage) {
            try await SharpeningProcessor.readExternalOutput(path, matching: different)
        }
    }

    private func pixel(_ image: CIImage, at point: CGPoint, context: CIContext) -> Float {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
            format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        )
        return pixel[0]
    }

    private func deterministicNoise(_ index: Int) -> Float {
        var value = UInt32(truncatingIfNeeded: index) &+ 0x9e37_79b9
        value = (value ^ (value >> 16)) &* 0x85eb_ca6b
        value = (value ^ (value >> 13)) &* 0xc2b2_ae35
        value ^= value >> 16
        return Float(value & 0xffff) / 65535 - 0.5
    }
}
