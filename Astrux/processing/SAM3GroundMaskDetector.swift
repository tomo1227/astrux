import CoreImage
import Foundation

#if canImport(CoreAI) && arch(arm64)
import CoreAI
#endif

nonisolated enum SAM3GroundMaskDetector {
    private static let padding: CGFloat = 0.1

    private struct Prompt: Decodable {
        let inputIDs: [Int32]
        let attentionMask: [Float]
    }

    static func makeInput(from image: CIImage, size: Int) throws -> [Float] {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { throw GroundMaskDetector.Failure.invalidImage }
        let source = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        var padded = source
        for dx in -1...1 {
            for dy in -1...1 where dx != 0 || dy != 0 {
                let transform = CGAffineTransform(
                    a: dx == 0 ? 1 : -1, b: 0, c: 0, d: dy == 0 ? 1 : -1,
                    tx: dx == 1 ? 2 * extent.width : 0, ty: dy == 1 ? 2 * extent.height : 0)
                padded = source.transformed(by: transform).composited(over: padded)
            }
        }
        let paddedExtent = source.extent.insetBy(dx: -extent.width * padding, dy: -extent.height * padding)
        return try GroundMaskDetector.makeInput(
            from: padded.cropped(to: paddedExtent), size: size,
            mean: [0.5, 0.5, 0.5], deviation: [0.5, 0.5, 0.5])
    }

    #if canImport(CoreAI) && arch(arm64)
    @available(iOS 27, macOS 27, *)
    static func detect(in image: CIImage, resolution: Int, inputSize: Int, bundle: URL) async throws -> [UInt8] {
        let prompt = try JSONDecoder().decode(Prompt.self, from: Data(contentsOf: bundle.appending(path: "sky.json")))
        guard prompt.inputIDs.count == 32, prompt.attentionMask.count == 32,
            prompt.attentionMask.allSatisfy({ $0 == 0 || $0 == 1 })
        else { throw GroundMaskDetector.Failure.invalidModelOutput }

        let model = try await AIModel(
            contentsOf: bundle.appending(path: "\(bundle.lastPathComponent).aimodel"),
            options: SpecializationOptions(preferredComputeUnitKind: .neuralEngine))
        try Task.checkCancellation()
        guard let imageEncoder = try model.loadFunction(named: "image_encode"),
            let textEncoder = try model.loadFunction(named: "text_encode"),
            let detector = try model.loadFunction(named: "detect"),
            case .ndArray(let imageDescriptor) = model.functionDescriptor(for: "image_encode")?
                .inputDescriptor(of: "pixel_values"),
            imageDescriptor.shape == [1, 3, inputSize, inputSize]
        else { throw GroundMaskDetector.Failure.invalidModelOutput }

        let input = try makeInput(from: image, size: inputSize)
        try Task.checkCancellation()
        let imageArray = try floatArray(input, descriptor: imageDescriptor)
        var imageOutputs = try await imageEncoder.run(inputs: ["pixel_values": imageArray])
        guard let backbone = imageOutputs.remove("backbone_features")?.ndArray else {
            throw GroundMaskDetector.Failure.invalidModelOutput
        }
        try Task.checkCancellation()

        var tokens = NDArray(shape: [1, 32], scalarType: .int32)
        do {
            var view = tokens.mutableView(as: Int32.self)
            view.copyElements(fromContentsOf: prompt.inputIDs)
        }
        var textOutputs = try await textEncoder.run(inputs: ["input_ids": tokens])
        guard let text = textOutputs.remove("text_features")?.ndArray,
            case .ndArray(let maskDescriptor) = model.functionDescriptor(for: "detect")?
                .inputDescriptor(of: "attention_mask"),
            maskDescriptor.shape == [1, 1, 1, 32]
        else { throw GroundMaskDetector.Failure.invalidModelOutput }
        let attentionMask = try floatArray(prompt.attentionMask, descriptor: maskDescriptor)
        try Task.checkCancellation()
        var outputs = try await detector.run(
            inputs: ["backbone_features": backbone, "text_features": text, "attention_mask": attentionMask])
        guard let logits = outputs.remove("semantic_seg")?.ndArray,
            logits.shape.count == 4, logits.shape[0] == 1, logits.shape[1] == 1
        else { throw GroundMaskDetector.Failure.invalidModelOutput }

        let width = logits.shape[3]
        let height = logits.shape[2]
        switch logits.scalarType {
        case .float16:
            let view = logits.view(as: Float16.self)
            return try groundMask(width: width, height: height, resolution: resolution, padding: Float(padding)) {
                x, y in
                Float(view[scalarAt: [0, 0, y, x]])
            }
        case .float32:
            let view = logits.view(as: Float.self)
            return try groundMask(width: width, height: height, resolution: resolution, padding: Float(padding)) {
                x, y in
                view[scalarAt: [0, 0, y, x]]
            }
        default:
            throw GroundMaskDetector.Failure.invalidModelOutput
        }
    }

    @available(iOS 27, macOS 27, *)
    private static func floatArray(_ values: [Float], descriptor: NDArrayDescriptor) throws -> NDArray {
        guard descriptor.shape.reduce(1, *) == values.count else {
            throw GroundMaskDetector.Failure.invalidModelOutput
        }
        var array = NDArray(descriptor: descriptor)
        switch descriptor.scalarType {
        case .float16:
            var view = array.mutableView(as: Float16.self)
            view.copyElements(fromContentsOf: values.map(Float16.init))
        case .float32:
            var view = array.mutableView(as: Float.self)
            view.copyElements(fromContentsOf: values)
        default:
            throw GroundMaskDetector.Failure.invalidModelOutput
        }
        return array
    }
    #endif

    static func groundMask(
        width: Int, height: Int, resolution: Int, padding: Float = 0, logit: (Int, Int) -> Float
    ) throws -> [UInt8] {
        guard width > 0, height > 0, resolution > 0, padding.isFinite, padding >= 0 else {
            throw GroundMaskDetector.Failure.invalidModelOutput
        }
        var probabilities = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let value = logit(x, y)
                guard value.isFinite else { throw GroundMaskDetector.Failure.invalidModelOutput }
                probabilities[y * width + x] = 1 / (1 + exp(value))
            }
        }

        // Crop the mirrored input padding and interpolate probabilities to retain soft boundaries.
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        for row in 0..<resolution {
            try Task.checkCancellation()
            let y = max(
                0,
                min(
                    Float(height - 1),
                    ((Float(row) + 0.5) / Float(resolution) + padding) / (1 + 2 * padding) * Float(height) - 0.5))
            let y0 = Int(y)
            let y1 = min(y0 + 1, height - 1)
            let fy = y - Float(y0)
            for column in 0..<resolution {
                let x = max(
                    0,
                    min(
                        Float(width - 1),
                        ((Float(column) + 0.5) / Float(resolution) + padding) / (1 + 2 * padding) * Float(width)
                            - 0.5))
                let x0 = Int(x)
                let x1 = min(x0 + 1, width - 1)
                let fx = x - Float(x0)
                let top = probabilities[y0 * width + x0] * (1 - fx) + probabilities[y0 * width + x1] * fx
                let bottom = probabilities[y1 * width + x0] * (1 - fx) + probabilities[y1 * width + x1] * fx
                let value = top * (1 - fy) + bottom * fy
                mask[row * resolution + column] = UInt8((min(max(value, 0), 1) * 255).rounded())
            }
        }
        return mask
    }
}
