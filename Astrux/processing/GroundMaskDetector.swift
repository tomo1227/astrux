import CoreImage
import CoreML
import Foundation
import os

#if canImport(CoreAI)
import CoreAI
#endif

nonisolated enum GroundMaskDetector {
    enum Failure: LocalizedError {
        case missingModel
        case unavailableModel(String)
        case invalidImage
        case invalidModelOutput
        case invalidStarPosition

        var errorDescription: String? {
            switch self {
            case .missingModel: String(localized: "地上検出モデルがアプリに含まれていません。")
            case .unavailableModel(let reason): reason
            case .invalidImage: String(localized: "地上検出用の画像を読み込めませんでした。")
            case .invalidModelOutput: String(localized: "地上検出モデルの出力が正しくありません。")
            case .invalidStarPosition: String(localized: "検出した星の位置が正しくありません。")
            }
        }
    }

    enum Engine: String {
        case sam3 = "SAM 3 (Core AI)"
        case coreAI = "Core AI"
        case coreML = "Core ML"
    }

    private static let name = "SkyWaterSeg"
    private static let size = 384
    private static let inputShape = [1, 3, size, size]
    private static let outputShape = [1, 4, size, size]
    private static let logger = Logger(subsystem: "Astrux", category: "GroundMaskDetector")

    static func excludingStars(
        from mask: [UInt8], resolution: Int, stars: [DetectedStarState]
    ) throws -> [UInt8] {
        precondition(resolution > 0 && mask.count == resolution * resolution)
        var result = mask
        for star in stars where star.isSelected {
            try Task.checkCancellation()
            guard star.x.isFinite, star.y.isFinite, (0...1).contains(star.x), (0...1).contains(star.y) else {
                throw Failure.invalidStarPosition
            }
            // Clear the samples on both sides so interpolation also leaves the star position clear.
            let x = Int(floor(star.x * Double(resolution) - 0.5))
            let y = Int(floor(star.y * Double(resolution) - 0.5))
            for row in max(0, y)...min(resolution - 1, y + 1) {
                for column in max(0, x)...min(resolution - 1, x + 1) {
                    result[row * resolution + column] = 0
                }
            }
        }
        return result
    }

    @concurrent
    static func detect(
        in image: CIImage, resolution: Int, model: GroundDetectionModel,
        sam3InputResolution: SAM3InputResolution = .defaultResolution
    ) async throws -> (mask: [UInt8], engine: Engine) {
        try Task.checkCancellation()
        if let reason = model.unavailabilityReason {
            throw Failure.unavailableModel(reason)
        }
        if model == .sam3 {
            if let reason = sam3InputResolution.unavailabilityReason {
                throw Failure.unavailableModel(reason)
            }
            #if canImport(CoreAI) && arch(arm64)
            if #available(iOS 27, macOS 27, *),
                let bundle = sam3InputResolution.bundleURL
            {
                let mask = try await SAM3GroundMaskDetector.detect(
                    in: image, resolution: resolution, inputSize: sam3InputResolution.rawValue, bundle: bundle)
                return (try GroundBrushMask.protectDetectedGround(mask, resolution: resolution), .sam3)
            }
            #endif
            throw Failure.missingModel
        }
        let input = try makeInput(from: image)

        #if canImport(CoreAI)
        if #available(iOS 27, macOS 27, *),
            let url = Bundle.main.url(
                forResource: name, withExtension: "aimodel", subdirectory: "SkyWaterModels.bundle")
        {
            do {
                let mask = try await predictCoreAI(input, url: url, resolution: resolution)
                return (try GroundBrushMask.protectDetectedGround(mask, resolution: resolution), .coreAI)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                logger.error(
                    "Core AI inference failed; trying Core ML: \(error.localizedDescription, privacy: .public)")
            }
        }
        #endif

        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
            throw Failure.missingModel
        }
        let model = try await MLModel.load(contentsOf: url, configuration: MLModelConfiguration())
        try Task.checkCancellation()
        let array = try MLMultiArray(shape: inputShape.map { NSNumber(value: $0) }, dataType: .float32)
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            _ = buffer.update(from: input)
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: array)])
        let prediction = try await model.prediction(from: features)
        guard let logits = prediction.featureValue(for: "logits")?.multiArrayValue,
            logits.shape.map(\.intValue) == outputShape, logits.dataType == .float32
        else { throw Failure.invalidModelOutput }
        let mask = try logits.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            let strides = logits.strides.map(\.intValue)
            return try groundMask(width: size, height: size, resolution: resolution) { c, x, y in
                buffer[c * strides[1] + y * strides[2] + x * strides[3]]
            }
        }
        return (try GroundBrushMask.protectDetectedGround(mask, resolution: resolution), .coreML)
    }

    #if canImport(CoreAI)
    @available(iOS 27, macOS 27, *)
    private static func predictCoreAI(_ input: [Float], url: URL, resolution: Int) async throws -> [UInt8] {
        let model = try await AIModel(contentsOf: url)
        try Task.checkCancellation()
        guard let function = try model.loadFunction(named: "main") else { throw Failure.invalidModelOutput }
        var array = NDArray(shape: inputShape, scalarType: .float32)
        do {
            let view = array.mutableView(as: Float.self)
            guard var elements = view.contiguousElements else { throw Failure.invalidModelOutput }
            for index in input.indices {
                elements[index] = input[index]
            }
        }
        var outputs = try await function.run(inputs: ["image": array])
        guard let logits = outputs.remove("logits")?.ndArray,
            logits.shape == outputShape, logits.scalarType == .float32
        else { throw Failure.invalidModelOutput }
        let view = logits.view(as: Float.self)
        return try groundMask(width: size, height: size, resolution: resolution) { c, x, y in
            view[scalarAt: [0, c, y, x]]
        }
    }
    #endif

    static func makeInput(
        from image: CIImage, size: Int = 384,
        mean: [Float] = [0.485, 0.456, 0.406], deviation: [Float] = [0.229, 0.224, 0.225]
    ) throws -> [Float] {
        precondition(size > 0 && mean.count == 3 && deviation.count == 3 && deviation.allSatisfy { $0 > 0 })
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { throw Failure.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let scaled = image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: bounds.width / extent.width, y: bounds.height / extent.height))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let rgb = CIContext().createCGImage(scaled, from: bounds, format: .RGBA8, colorSpace: space) else {
            throw Failure.invalidImage
        }
        let pixelCount = size * size
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                )
            else { return false }
            context.draw(rgb, in: bounds)
            return true
        }
        guard rendered else { throw Failure.invalidImage }

        var input = [Float](repeating: 0, count: pixelCount * 3)
        for channel in 0..<3 {
            for pixel in 0..<pixelCount {
                input[channel * pixelCount + pixel] =
                    (Float(rgba[pixel * 4 + channel]) / 255 - mean[channel])
                    / deviation[channel]
            }
        }
        return input
    }

    static func groundMask(width: Int, height: Int, resolution: Int, logit: (Int, Int, Int) -> Float) throws -> [UInt8]
    {
        precondition(resolution > 0 && width >= resolution && height >= resolution)
        var mask = [UInt8](repeating: 0, count: resolution * resolution)
        for row in 0..<resolution {
            try Task.checkCancellation()
            let ys = (row * height / resolution)..<((row + 1) * height / resolution)
            for column in 0..<resolution {
                let xs = (column * width / resolution)..<((column + 1) * width / resolution)
                var groundCount = 0
                for y in ys {
                    for x in xs {
                        let background = logit(0, x, y)
                        let sky = logit(1, x, y)
                        let water = logit(2, x, y)
                        let person = logit(3, x, y)
                        guard background.isFinite, sky.isFinite, water.isFinite, person.isFinite else {
                            throw Failure.invalidModelOutput
                        }
                        if max(background, water, person) >= sky { groundCount += 1 }
                    }
                }
                mask[row * resolution + column] = UInt8(
                    (Double(groundCount * 255) / Double(ys.count * xs.count)).rounded())
            }
        }
        return mask
    }
}
