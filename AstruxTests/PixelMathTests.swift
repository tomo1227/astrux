import CoreImage
import Foundation
import ImageIO
import Testing

@testable import Astrux

struct PixelMathTests {
    @Test func combinesImagesAndParametersPerChannelWithoutChangingInputs() async throws {
        let target = try image([0.2, 0.4, 0.6, 0.5, 0.8, 0.6, 0.4, 1])
        let other = try image([0.6, 0.4, 0.2, 1, 0.2, 0.4, 0.6, 0.2])
        let original = target.pixels
        let result = try await PixelMathProcessor.apply(
            "($T + Ha) * factor", to: target, images: ["Ha": other], parameters: ["factor": 0.5])
        let components = read(result)
        for (actual, expected) in zip(components, [0.4, 0.4, 0.4, 0.5, 0.5, 0.5, 0.5, 1.0]) {
            #expect(abs(actual - expected) < 0.001)
        }
        #expect(target.pixels == original)
        #expect(result.width == target.width)
        #expect(result.orientation == target.orientation)
    }

    @Test func expressionsHandlePrecedenceFunctionsAndLazyConditionals() async throws {
        let target = try image([0, 0.25, 1, 1])
        let result = try await PixelMathProcessor.apply(
            "iif($T == 0, 0, min(1, sqrt($T) + 2^3^2 / 1024))", to: target)
        let components = read(result)
        #expect(components[0] == 0)
        #expect(abs(components[1] - 1) < 0.001)
        #expect(components[2] == 1)

        let lazy = try await PixelMathProcessor.apply("iif($T == 0, 0, 0.25 / $T)", to: target)
        #expect(read(lazy)[0] == 0)
        let unary = try await PixelMathProcessor.apply("1 + -2^2 / 8", to: target)
        #expect(read(unary)[0] == 0.5)
        let logic = try await PixelMathProcessor.apply("($T != 0 && 1 / $T > 0) || $T == 0", to: target)
        #expect(Array(read(logic).prefix(3)) == [1, 1, 1])
        let mtf = try await PixelMathProcessor.apply("mtf(0.25, $T)", to: target)
        #expect(abs(read(mtf)[1] - 0.5) < 0.001)
        let inverse = try await PixelMathProcessor.apply("~$T", to: target)
        #expect(Array(read(inverse).prefix(3)) == [1, 0.75, 0])
    }

    @Test func truncatesOrRescalesOnlyAfterTheWholeExpression() async throws {
        let target = try image([0.25, 0.5, 0.75, 0.7])
        let truncated = try await PixelMathProcessor.apply("$T * 2 - 0.5", to: target)
        #expect(Array(read(truncated).prefix(3)) == [0, 0.5, 1])
        let rescaled = try await PixelMathProcessor.apply(
            "$T * 4 + 2", to: target, outputRange: .rescale)
        #expect(Array(read(rescaled).prefix(3)) == [0, 0.5, 1])
        #expect(abs(read(rescaled)[3] - 0.7) < 0.001)
        let constant = try await PixelMathProcessor.apply("2", to: target, outputRange: .rescale)
        #expect(Array(read(constant).prefix(3)) == [1, 1, 1])
        let extreme = try await PixelMathProcessor.apply(
            "($T - 0.5) * 1e308 * 4", to: target, outputRange: .rescale)
        #expect(Array(read(extreme).prefix(3)) == [0, 0.5, 1])
        let tiny = try await PixelMathProcessor.apply("$T * 1e-320", to: target, outputRange: .rescale)
        #expect(Array(read(tiny).prefix(3)) == [0, 0.5, 1])
    }

    @Test func rejectsInvalidFormulasInputsAndNonFiniteResults() async throws {
        let target = try image([0, 0.5, 1, 1])
        await #expect(throws: PixelMathProcessor.Failure.unknownSymbol("missing")) {
            try await PixelMathProcessor.apply("missing", to: target)
        }
    }

    @Test func parsesNamedParametersAndRejectsInvalidAssignments() throws {
        var settings = PixelMathSettings()
        settings.parameters = "factor = 0.8, offset = -1e-2"
        #expect(try settings.parsedParameters() == ["factor": 0.8, "offset": -0.01])
        for invalid in ["factor", "factor=1,", "factor=nan", "factor=1,factor=2"] {
            settings.parameters = invalid
            #expect(throws: PixelMathProcessor.Failure.self) { try settings.parsedParameters() }
        }
    }

    @Test func defaultParametersCanBeUsedAndDoNotChangeAnUnrelatedFormula() async throws {
        let target = try image([0.25, 0.5, 0.75, 1])
        let settings = PixelMathSettings()
        let parameters = try settings.parsedParameters()
        let unchanged = try await PixelMathProcessor.apply("$T", to: target, parameters: parameters)
        #expect(read(unchanged) == read(target))
        let adjusted = try await PixelMathProcessor.apply(
            "mtf(midtones, $T * factor + offset)", to: target, parameters: parameters)
        #expect(abs(read(adjusted)[0] - 0.5) < 0.001)
        let source = try image([0.75, 0.25, 0.25, 1])
        let blended = try await PixelMathProcessor.apply(
            "$T * (1 - weight) + I1 * weight", to: target, images: ["I1": source], parameters: parameters)
        #expect(read(blended)[0] == 0.5)
        var empty = settings
        empty.parameters = ""
        #expect(try empty.parsedParameters().isEmpty)
        let restored = try JSONDecoder().decode(PixelMathSettings.self, from: JSONEncoder().encode(empty))
        #expect(restored.parameters.isEmpty)
    }

    @Test func appliesUISettingsToTargetAndSelectedSource() async throws {
        let target = try image([0.25, 0.5, 0.75, 1, 0.75, 0.5, 0.25, 1])
        let operand = try image([0.75, 0.25, 0.125, 1, 0.125, 0.75, 0.5, 1])
        let source = try ImageStretchProcessor.makeDisplayImage(operand.ciImage, extent: operand.ciImage.extent)
        var settings = PixelMathSettings()
        settings.expression = "($T + I1) * factor"
        settings.parameters = "factor=0.5"
        settings.imageIndices = [0]
        let result = try await PixelMathProcessor.applyForDisplay(settings, target: target, sources: [source])
        let output = try displayPixels(result)
        let expectedLinear = try await PixelMathProcessor.apply("($T + I1) * 0.5", to: target, images: ["I1": operand])
        let expected = try displayPixels(
            ImageStretchProcessor.makeDisplayImage(expectedLinear.ciImage, extent: expectedLinear.ciImage.extent))
        #expect(output.count == expected.count)
        #expect(zip(output, expected).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        let rotated = target.rotated(clockwise: true)
        let rotatedOperand = operand.rotated(clockwise: true)
        let rotatedSource = try ImageStretchProcessor.makeDisplayImage(
            rotatedOperand.ciImage, extent: rotatedOperand.ciImage.extent)
        let rotatedResult = try await PixelMathProcessor.applyForDisplay(
            settings, target: rotated, sources: [rotatedSource])
        let rotatedExpected = try ImageStretchProcessor.makeDisplayImage(
            expectedLinear.rotated(clockwise: true).ciImage,
            extent: expectedLinear.rotated(clockwise: true).ciImage.extent)
        #expect(
            zip(try displayPixels(rotatedResult), try displayPixels(rotatedExpected))
                .allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        settings.imageIndices = [nil]
        await #expect(throws: PixelMathProcessor.Failure.invalidSource("I1")) {
            try await PixelMathProcessor.applyForDisplay(settings, target: target, sources: [source])
        }
        let differentSize = try image([0, 0, 0, 1])
        let smallSource = try ImageStretchProcessor.makeDisplayImage(
            differentSize.ciImage, extent: differentSize.ciImage.extent)
        settings.imageIndices = [0]
        await #expect(throws: PixelMathProcessor.Failure.invalidSource("I1")) {
            try await PixelMathProcessor.applyForDisplay(settings, target: target, sources: [smallSource])
        }
    }

    private func displayPixels(_ image: StackImage) throws -> [UInt8] {
        let source = try #require(ImageStackProcessor.normalizedCIImage(from: image))
        let extent = source.extent.integral
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)
        CIContext().render(
            source, toBitmap: &pixels, rowBytes: Int(extent.width) * 4, bounds: extent,
            format: .RGBA8, colorSpace: colorSpace)
        return pixels
    }
    @Test func rejectsInvalidInputsAndNonFiniteResults() async throws {
        let target = try image([0, 0.5, 1, 1])
        let differentSize = try image([0, 0, 0, 1, 0, 0, 0, 1])
        let differentOrientation = try image([0, 0, 0, 1], orientation: .right)
        await #expect(throws: PixelMathProcessor.Failure.self) {
            try await PixelMathProcessor.apply("min($T)", to: target)
        }
        await #expect(throws: PixelMathProcessor.Failure.self) {
            try await PixelMathProcessor.apply("1 +", to: target)
        }
        await #expect(throws: PixelMathProcessor.Failure.incompatibleImage("other")) {
            try await PixelMathProcessor.apply("other", to: target, images: ["other": differentSize])
        }
        await #expect(throws: PixelMathProcessor.Failure.incompatibleImage("other")) {
            try await PixelMathProcessor.apply("other", to: target, images: ["other": differentOrientation])
        }
        await #expect(throws: PixelMathProcessor.Failure.nonFiniteResult) {
            try await PixelMathProcessor.apply("1 / $T", to: target)
        }
        await #expect(throws: PixelMathProcessor.Failure.nonFiniteResult) {
            try await PixelMathProcessor.apply("1 / $T > 0", to: target)
        }
        await #expect(throws: PixelMathProcessor.Failure.invalidParameter("factor")) {
            try await PixelMathProcessor.apply("$T", to: target, parameters: ["factor": .nan])
        }
        await #expect(throws: PixelMathProcessor.Failure.self) {
            try await PixelMathProcessor.apply(Array(repeating: "1", count: 300).joined(separator: "+"), to: target)
        }
    }

    private func image(
        _ values: [Float], orientation: CGImagePropertyOrientation = .up
    ) throws -> LinearStackImage {
        let components = values.map { Float16($0).bitPattern }
        let pixels = components.withUnsafeBytes { Data($0) }
        return try #require(
            LinearStackImage(width: values.count / 4, height: 1, pixels: pixels, orientation: orientation))
    }

    private func read(_ image: LinearStackImage) -> [Double] {
        image.pixels.withUnsafeBytes { bytes in
            (0..<(bytes.count / 2)).map {
                Double(Float16(bitPattern: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)))
            }
        }
    }
}
