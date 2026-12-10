import CoreImage
import os
import simd

nonisolated enum StackResampler {
    static let maximumDrizzlePixelCount: CGFloat = 160_000_000

    enum DrizzleFailure: LocalizedError, Equatable {
        case outputTooLarge
        case insufficientMemory

        var errorDescription: String? {
            switch self {
            case .outputTooLarge:
                String(localized: "Drizzle出力が1億6000万画素を超えます。倍率を下げるか、入力画像を小さくしてください。")
            case .insufficientMemory:
                String(localized: "Drizzle出力に必要なメモリが不足しています。倍率を下げるか、入力画像を小さくするか、Drizzleを解除してください。")
            }
        }
    }

    static func validateDrizzleOutput(
        _ extent: CGRect, availableMemory: UInt64? = ImageProcessingMemory.availableBytes
    ) throws {
        let pixelCount = extent.width * extent.height
        guard pixelCount.isFinite, pixelCount <= maximumDrizzlePixelCount else {
            throw DrizzleFailure.outputTooLarge
        }
        // Budget for the RGBA8 result, an output-sized copy during display/save, and working buffers.
        let requiredBytes = Double(pixelCount) * 8 + 256 * 1024 * 1024
        if let availableMemory, Double(availableMemory) < requiredBytes {
            throw DrizzleFailure.insufficientMemory
        }
    }

    static func warp(
        _ image: CIImage, alignment: StarAlignment?, extent: CGRect,
        sampling: StarProtection.Sampling, reduceDistortion: Bool
    ) -> CIImage? {
        if sampling == .automatic && !reduceDistortion {
            guard let alignment else { return image }
            return alignment.warp(image, to: extent)
        }
        guard let kernel else { return nil }
        let forward = alignment?.homography ?? matrix_identity_double3x3
        let inverse = forward.inverse
        let mode: Int
        switch sampling {
        case .automatic, .bicubic: mode = 2
        case .lanczos3: mode = 3
        case .lanczos4: mode = 4
        case .drizzle2, .drizzle3: mode = 0
        }
        let radial =
            reduceDistortion
            ? alignment.map { radialCoefficient(for: $0, inverse: inverse, extent: extent) } ?? 0 : 0
        let scale = sampling.scale
        let output = extent.applying(CGAffineTransform(scaleX: scale, y: scale))
        let radius = max(extent.width, extent.height) / 2
        let geometry = CIVector(x: extent.midX, y: extent.midY, z: radius, w: radial)
        func rows(_ transform: simd_double3x3) -> [CIVector] {
            let t = transform.transpose
            return (0..<3).map { i in CIVector(x: t[i].x, y: t[i].y, z: t[i].z) }
        }
        var args: [Any] = [image]
        args.append(contentsOf: rows(inverse))
        args.append(contentsOf: rows(forward))
        args.append(contentsOf: [geometry, scale, mode])
        return kernel.apply(
            extent: output,
            roiCallback: { _, rect in
                let corners = [rect.minX, rect.maxX].flatMap { x in
                    [rect.minY, rect.maxY].map { y in
                        project(CGPoint(x: x / scale, y: y / scale), using: inverse)
                    }
                }
                let box = corners.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                let pad = 6 + 3 * abs(radial) * radius
                return box.insetBy(dx: -pad, dy: -pad).integral
            }, arguments: args)
    }

    private static func project(_ point: CGPoint, using matrix: simd_double3x3) -> CGPoint {
        let q = matrix * SIMD3(Double(point.x), Double(point.y), 1)
        return CGPoint(x: q.x / q.z, y: q.y / q.z)
    }

    private static func radialCoefficient(
        for alignment: StarAlignment, inverse: simd_double3x3, extent: CGRect
    ) -> CGFloat {
        guard alignment.matches.count >= 16 else { return 0 }
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let radius = max(extent.width, extent.height) / 2
        let observations = alignment.matches.map { match in
            let estimate = project(match.reference, using: inverse)
            let dx = estimate.x - center.x
            let dy = estimate.y - center.y
            let r2 = (dx * dx + dy * dy) / (radius * radius)
            return (
                basis: SIMD2(Double(dx * r2), Double(dy * r2)),
                residual: SIMD2(Double(match.moving.x - estimate.x), Double(match.moving.y - estimate.y))
            )
        }
        let training = observations.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
        let validation = observations.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element)
        let energy = training.reduce(Double.zero) { $0 + simd_dot($1.basis, $1.basis) }
        guard energy > 1 else { return 0 }
        let coefficient = training.reduce(Double.zero) { $0 + simd_dot($1.basis, $1.residual) } / energy
        guard coefficient.isFinite, abs(coefficient) < 0.005 else { return 0 }
        let before = validation.reduce(Double.zero) { $0 + simd_dot($1.residual, $1.residual) }
        let after = validation.reduce(Double.zero) {
            let error = $1.residual - coefficient * $1.basis
            return $0 + simd_dot(error, error)
        }
        return after < 0.9 * before ? CGFloat(coefficient) : 0
    }

    private static let kernel: CIKernel? = {
        let logger = Logger(subsystem: "Astrux", category: "StackResampler")
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib") else {
            logger.error("The bundled Metal library is missing.")
            return nil
        }
        do {
            return try CIKernel(functionName: "sampleStack", fromMetalLibraryData: Data(contentsOf: url))
        } catch {
            logger.error("Could not load the Metal resampling kernel: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }()
}
