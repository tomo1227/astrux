import CoreImage
import Foundation
import Testing
import simd

@testable import Astrux

struct LensDistortionTests {
    private let extent = CGRect(x: 0, y: 0, width: 1200, height: 800)

    @Test(arguments: [-0.08, -0.03, 0.02, 0.08])
    func undistortInvertsDistort(_ coefficient: Double) {
        let lens = LensDistortion(coefficient: coefficient, extent: extent)
        for point in [CGPoint(x: 600, y: 400), CGPoint(x: 5, y: 3), CGPoint(x: 1190, y: 420)] {
            let restored = lens.distort(lens.undistort(point))
            #expect(hypot(restored.x - point.x, restored.y - point.y) < 0.005)
        }
    }

    @Test(arguments: [-0.03, 0.02])
    func estimatesTheCoefficientSharedByBothPhotos(_ coefficient: Double) throws {
        let lens = LensDistortion(coefficient: coefficient, extent: extent)
        let alignments = try [2.0, 5, 8].map { try alignment(degrees: $0, lens: lens) }
        let estimated = try #require(StarAlignment.estimateDistortion(alignments, extent: extent))
        #expect(abs(estimated.coefficient - coefficient) < 0.001)

        let last = try #require(alignments.last)
        let corrected = last.corrected(for: estimated, extent: extent, solver: .qr)
        #expect(corrected.rmsError < 0.1 * last.rmsError)
        for corner in [CGPoint(x: 90, y: 90), CGPoint(x: 1110, y: 710)] {
            let expected = reference(for: corner, degrees: 8, lens: lens)
            let projected = corrected.project(corner)
            #expect(hypot(projected.x - expected.x, projected.y - expected.y) < 0.1)
        }
    }

    @Test func leavesAnUndistortedSequenceUnchanged() throws {
        let lens = LensDistortion(coefficient: 0, extent: extent)
        let alignments = try [2.0, 8].map { try alignment(degrees: $0, lens: lens, noise: 0.05) }
        #expect(StarAlignment.estimateDistortion(alignments, extent: extent) == nil)
    }

    @Test(arguments: [StarProtection.Sampling.automatic, .bicubic, .lanczos3, .drizzle2])
    func warpPlacesCornerStarsOnTheBasePhoto(_ sampling: StarProtection.Sampling) throws {
        let lens = LensDistortion(coefficient: -0.03, extent: extent)
        let initial = try alignment(degrees: 6, lens: lens)
        let estimated = try #require(StarAlignment.estimateDistortion([initial], extent: extent))
        let corrected = initial.corrected(for: estimated, extent: extent, solver: .qr)
        let context = CIContext(options: [.cacheIntermediates: false])
        for star in [CGPoint(x: 120, y: 110), CGPoint(x: 1080, y: 690), CGPoint(x: 610, y: 400)] {
            let warped = try #require(
                StackResampler.warp(
                    starField(star), alignment: corrected, extent: extent, sampling: sampling,
                    reduceDistortion: true))
            let expected = reference(for: star, degrees: 6, lens: lens)
            let center = fluxCentroid(
                in: warped,
                bounds: CGRect(
                    x: floor(expected.x) - 15, y: floor(expected.y) - 15, width: 31, height: 31
                ).applying(CGAffineTransform(scaleX: sampling.scale, y: sampling.scale)), context: context)
            let measured = CGPoint(x: center.x / sampling.scale, y: center.y / sampling.scale)
            #expect(
                hypot(measured.x - expected.x, measured.y - expected.y) < 0.1,
                "\(expected) → \(measured)")
        }
    }

    // Drizzle spreads each pixel's light by overlap, so summed light locates a star even with gaps in one photo.
    private func fluxCentroid(in image: CIImage, bounds: CGRect, context: CIContext) -> CGPoint {
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            image, toBitmap: &pixels, rowBytes: width * 16, bounds: bounds, format: .RGBAf,
            colorSpace: StackPixelCombiner.colorSpace)
        var sum = 0.0
        var x = 0.0
        var y = 0.0
        for index in 0..<(width * height) {
            let light = Double(pixels[index * 4 + 1])
            sum += light
            x += light * (bounds.minX + Double(index % width) + 0.5)
            y += light * (bounds.maxY - Double(index / width) - 0.5)
        }
        return CGPoint(x: x / sum, y: y / sum)
    }

    /// A tripod-mounted camera only rotates, so both photos are the same scene seen through one lens.
    private func reference(for moving: CGPoint, degrees: Double, lens: LensDistortion) -> CGPoint {
        let focal = 1000.0
        let angle = degrees * .pi / 180
        let axis = simd_normalize(SIMD3(0.1, 0.8, 0.55))
        let point = lens.undistort(moving)
        let ray = SIMD3(point.x - extent.midX, point.y - extent.midY, focal)
        let rotated = simd_quatd(angle: angle, axis: axis).act(ray)
        return lens.distort(
            CGPoint(
                x: extent.midX + focal * rotated.x / rotated.z, y: extent.midY + focal * rotated.y / rotated.z))
    }

    private func alignment(degrees: Double, lens: LensDistortion, noise: Double = 0) throws -> StarAlignment {
        var state: UInt64 = 42
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Double(state >> 40) / Double(1 << 24) - 0.5
        }
        let matches = (0..<150).compactMap { index -> StarAlignment.Match? in
            let moving = CGPoint(
                x: 30 + Double(index % 15) * 81 + 20 * random(), y: 30 + Double(index / 15) * 81 + 20 * random())
            let target = reference(for: moving, degrees: degrees, lens: lens)
            guard extent.contains(target) else { return nil }
            return .init(
                reference: CGPoint(x: target.x + noise * random(), y: target.y + noise * random()), moving: moving)
        }
        return try #require(StarAlignment.refineGlobally(matches, coarse: .identity, extent: extent))
    }

    private func starField(_ star: CGPoint) -> CIImage {
        let side = 31
        let origin = CGPoint(x: floor(star.x) - 15, y: floor(star.y) - 15)
        let pixels = (0..<(side * side)).flatMap { index -> [Float] in
            let x = Double(index % side) + 0.5 + origin.x - star.x
            let y = Double(side - 1 - index / side) + 0.5 + origin.y - star.y
            let value = Float(0.5 * exp(-(x * x + y * y) / 6))
            return [value, value, value, 1]
        }
        return CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: StackPixelCombiner.colorSpace
        ).transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
            .composited(over: CIImage(color: .black).cropped(to: extent))
    }
}
