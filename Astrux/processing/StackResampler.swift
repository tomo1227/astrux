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
        // Budget for the smallest (8-bit) result, an output-sized copy during display/save, and working buffers.
        let requiredBytes = Double(pixelCount) * 8 + 256 * 1024 * 1024
        if let availableMemory, Double(availableMemory) < requiredBytes {
            throw DrizzleFailure.insufficientMemory
        }
    }

    static func warp(
        _ image: CIImage, alignment: StarAlignment?, extent: CGRect,
        sampling: StarProtection.Sampling
    ) -> CIImage? {
        let distortion = alignment?.distortion
        if distortion == nil {
            // The base photo is not moved, so there is nothing to interpolate.
            guard let alignment else {
                return sampling.scale == 1 ? image : resample(image, alignment: nil, extent: extent, sampling: sampling)
            }
            if sampling == .bilinear { return alignment.warp(image, to: extent) }
        }
        return resample(image, alignment: alignment, extent: extent, sampling: sampling)
    }

    private static func resample(
        _ image: CIImage, alignment: StarAlignment?, extent: CGRect, sampling: StarProtection.Sampling
    ) -> CIImage? {
        guard let kernel else { return nil }
        let distortion = alignment?.distortion
        let forward = alignment?.homography ?? matrix_identity_double3x3
        let inverse = forward.inverse
        let mode: Int
        switch sampling {
        case .bilinear: mode = 1
        case .bicubic: mode = 2
        case .lanczos3: mode = 3
        case .lanczos4: mode = 4
        case .drizzle2, .drizzle3: mode = 0
        }
        let lens = distortion ?? LensDistortion(coefficient: 0, extent: extent)
        let scale = sampling.scale
        let output = extent.applying(CGAffineTransform(scaleX: scale, y: scale))
        let geometry = CIVector(x: lens.center.x, y: lens.center.y, z: lens.radius, w: lens.coefficient)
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
                        lens.distort(
                            project(lens.undistort(CGPoint(x: x / scale, y: y / scale)), using: inverse))
                    }
                }
                let box = corners.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                // Straight rectangle edges become curves between the mapped corners.
                let pad = 6 + 3 * abs(lens.coefficient) * lens.radius
                return box.insetBy(dx: -pad, dy: -pad).integral
            }, arguments: args)
    }

    private static func project(_ point: CGPoint, using matrix: simd_double3x3) -> CGPoint {
        let q = matrix * SIMD3(Double(point.x), Double(point.y), 1)
        return CGPoint(x: q.x / q.z, y: q.y / q.z)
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
