import CoreImage
import Foundation

nonisolated struct PixelMathSettings: Codable, Equatable, Sendable {
    static let defaultParameters = "factor=1, offset=0, weight=0.5, midtones=0.25"

    var expression = "$T"
    var parameters = defaultParameters
    var rescale = false
    var imageIndices: [Int?] = []

    func parsedParameters() throws -> [String: Double] {
        var result: [String: Double] = [:]
        guard !parameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return result }
        for assignment in parameters.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = assignment.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw PixelMathProcessor.Failure.invalidParameter(String(assignment)) }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let text = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Double(text), value.isFinite, result[name] == nil else {
                throw PixelMathProcessor.Failure.invalidParameter(name)
            }
            result[name] = value
        }
        return result
    }
}

nonisolated struct AppliedPixelMath: Codable, Equatable, Sendable {
    let settings: PixelMathSettings
    let sourceNames: [String]
}

nonisolated enum PixelMathProcessor {
    enum Failure: LocalizedError, Equatable {
        case invalidExpression(String)
        case unknownSymbol(String)
        case incompatibleImage(String)
        case invalidParameter(String)
        case nonFiniteResult
        case insufficientMemory
        case invalidSource(String)
        case changedSources
        case render

        var errorDescription: String? {
            switch self {
            case .invalidExpression(let detail): "Pixel Mathの式が正しくありません: \(detail)"
            case .unknownSymbol(let name): "Pixel Mathの変数または関数がありません: \(name)"
            case .incompatibleImage(let name): "画像 \(name) のサイズまたは向きが一致しません。"
            case .invalidParameter(let name): "Pixel Mathのパラメータが正しくありません: \(name)"
            case .nonFiniteResult: "Pixel Mathの計算結果が有限値ではありません。式と入力画像を確認してください。"
            case .insufficientMemory: "Pixel Mathに必要なメモリが不足しています。"
            case .invalidSource(let name): "画像変数 \(name) の写真が選択されていないか、サイズが一致しません。"
            case .changedSources: "Pixel Mathに使用した元写真を復元できません。写真を確認して再適用してください。"
            case .render: "Pixel Mathの画像を生成できません。"
            }
        }
    }

    enum OutputRange: Sendable {
        case truncate
        case rescale
    }

    @concurrent static func applyForDisplay(
        _ settings: PixelMathSettings, target: LinearStackImage, sources: [StackImage]
    ) async throws -> StackImage {
        let parameters = try settings.parsedParameters()
        try Task.checkCancellation()
        let context = CIContext(options: [.cacheIntermediates: false])
        let targetImage = settings.imageIndices.isEmpty ? target : try renderLinear(target.ciImage, context: context)
        var inputs: [String: LinearStackImage] = [:]
        for (offset, selected) in settings.imageIndices.enumerated() {
            try Task.checkCancellation()
            let name = "I\(offset + 1)"
            guard let selected, sources.indices.contains(selected),
                let source = ImageStackProcessor.normalizedCIImage(from: sources[selected]),
                source.extent.integral.width == CGFloat(targetImage.width),
                source.extent.integral.height == CGFloat(targetImage.height)
            else { throw Failure.invalidSource(name) }
            inputs[name] = try renderLinear(source, context: context)
        }
        let result = try await apply(
            settings.expression, to: targetImage, images: inputs, parameters: parameters,
            outputRange: settings.rescale ? .rescale : .truncate)
        try Task.checkCancellation()
        return try ImageStretchProcessor.makeDisplayImage(result.ciImage, extent: result.ciImage.extent.integral)
    }

    private static func renderLinear(_ image: CIImage, context: CIContext) throws -> LinearStackImage {
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite, extent.width < CGFloat(Int.max),
            extent.height < CGFloat(Int.max), let colorSpace = StackPixelCombiner.colorSpace
        else { throw Failure.render }
        let width = Int(extent.width)
        let height = Int(extent.height)
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        let (byteCount, byteOverflow) = count.multipliedReportingOverflow(by: 8)
        guard !overflow, !byteOverflow else { throw Failure.render }
        let (required, reserveOverflow) = UInt64(byteCount).addingReportingOverflow(128 * 1024 * 1024)
        guard !reserveOverflow else { throw Failure.insufficientMemory }
        if let available = ImageProcessingMemory.availableBytes, available < required {
            throw Failure.insufficientMemory
        }
        var data = Data(count: byteCount)
        try data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { throw Failure.render }
            context.render(
                image, toBitmap: base, rowBytes: width * 8, bounds: extent, format: .RGBAh, colorSpace: colorSpace)
        }
        guard let result = LinearStackImage(width: width, height: height, pixels: data) else { throw Failure.render }
        return result
    }

    @concurrent static func apply(
        _ expression: String, to target: LinearStackImage,
        images: [String: LinearStackImage] = [:], parameters: [String: Double] = [:],
        outputRange: OutputRange = .truncate
    ) async throws -> LinearStackImage {
        try Task.checkCancellation()
        var inputs = images
        guard inputs["$T"] == nil else { throw Failure.invalidParameter("$T") }
        inputs["$T"] = target
        for (name, value) in parameters {
            guard isIdentifier(name), inputs[name] == nil, name != "pi", name != "e", value.isFinite else {
                throw Failure.invalidParameter(name)
            }
        }
        for name in images.keys {
            guard isIdentifier(name), name != "pi", name != "e" else { throw Failure.invalidParameter(name) }
        }
        var parser = try Parser(expression, images: Set(inputs.keys), parameters: parameters)
        let formula = try parser.parse()
        for name in parser.referencedImages {
            guard let image = inputs[name], image.width == target.width, image.height == target.height,
                image.orientation == target.orientation
            else { throw Failure.incompatibleImage(name) }
        }
        let pixelCount = target.width * target.height
        let (requiredBytes, overflow) = pixelCount.multipliedReportingOverflow(by: 32)
        guard !overflow else { throw Failure.insufficientMemory }
        let (required, reserveOverflow) = UInt64(requiredBytes).addingReportingOverflow(128 * 1024 * 1024)
        guard !reserveOverflow else { throw Failure.insufficientMemory }
        if let available = ImageProcessingMemory.availableBytes, available < required {
            throw Failure.insufficientMemory
        }

        var values = [Double](repeating: 0, count: pixelCount * 3)
        var minimum = Double.infinity
        var maximum = -Double.infinity
        for pixel in 0..<pixelCount {
            if pixel % 4096 == 0 { try Task.checkCancellation() }
            for channel in 0..<3 {
                let value = try formula.evaluate(inputs: inputs, component: pixel * 4 + channel)
                guard value.isFinite else { throw Failure.nonFiniteResult }
                values[pixel * 3 + channel] = value
                minimum = min(minimum, value)
                maximum = max(maximum, value)
            }
        }
        var output = target.pixels
        try output.withUnsafeMutableBytes { bytes in
            for pixel in 0..<pixelCount {
                if pixel % 4096 == 0 { try Task.checkCancellation() }
                for channel in 0..<3 {
                    var value = values[pixel * 3 + channel]
                    if case .rescale = outputRange, minimum < maximum {
                        let range = maximum - minimum
                        if range.isFinite {
                            value = (value - minimum) / range
                        } else {
                            let scale = max(abs(minimum), abs(maximum))
                            value = (value / scale - minimum / scale) / (maximum / scale - minimum / scale)
                        }
                    }
                    let result = Float16(min(max(value, 0), 1))
                    bytes.storeBytes(of: result.bitPattern, toByteOffset: (pixel * 4 + channel) * 2, as: UInt16.self)
                }
            }
        }
        guard
            let result = LinearStackImage(
                width: target.width, height: target.height, pixels: output, orientation: target.orientation
            )
        else { throw Failure.incompatibleImage("$T") }
        return result
    }

    private static func isIdentifier(_ name: String) -> Bool {
        let chars = Array(name.utf8)
        guard let first = chars.first, isLetter(first) || first == 95 else { return false }
        return chars.dropFirst().allSatisfy { isLetter($0) || isDigit($0) || $0 == 95 }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private indirect enum Expression {
        case constant(Double)
        case image(String)
        case unary(String, Expression)
        case binary(String, Expression, Expression)
        case function(String, [Expression])

        func evaluate(inputs: [String: LinearStackImage], component: Int) throws -> Double {
            let value = try evaluateUnchecked(inputs: inputs, component: component)
            guard value.isFinite else { throw Failure.nonFiniteResult }
            return value
        }

        private func evaluateUnchecked(inputs: [String: LinearStackImage], component: Int) throws -> Double {
            switch self {
            case .constant(let value): return value
            case .image(let name):
                guard let image = inputs[name] else { throw Failure.unknownSymbol(name) }
                return image.pixels.withUnsafeBytes { bytes in
                    Double(Float16(bitPattern: bytes.loadUnaligned(fromByteOffset: component * 2, as: UInt16.self)))
                }
            case .unary(let op, let expression):
                let x = try expression.evaluate(inputs: inputs, component: component)
                return Self.unary(op, x)
            case .binary(let op, let left, let right):
                let x = try left.evaluate(inputs: inputs, component: component)
                if op == "&&", x == 0 { return 0 }
                if op == "||", x != 0 { return 1 }
                let y = try right.evaluate(inputs: inputs, component: component)
                return Self.binary(op, x, y)
            case .function(let name, let arguments):
                let x = try arguments[0].evaluate(inputs: inputs, component: component)
                if name == "iif" {
                    return try arguments[x != 0 ? 1 : 2].evaluate(inputs: inputs, component: component)
                }
                if arguments.count == 2 {
                    return Self.function(name, x, try arguments[1].evaluate(inputs: inputs, component: component))
                }
                return Self.function(name, x)
            }
        }

        private static func unary(_ op: String, _ x: Double) -> Double {
            switch op {
            case "+": return x
            case "-": return -x
            case "~": return 1 - x
            case "!": return x == 0 ? 1 : 0
            default: preconditionFailure("Invalid unary operator")
            }
        }

        private static func binary(_ op: String, _ x: Double, _ y: Double) -> Double {
            switch op {
            case "+": return x + y
            case "-": return x - y
            case "*": return x * y
            case "/": return x / y
            case "%": return x.truncatingRemainder(dividingBy: y)
            case "^": return pow(x, y)
            case "<": return x < y ? 1 : 0
            case "<=": return x <= y ? 1 : 0
            case ">": return x > y ? 1 : 0
            case ">=": return x >= y ? 1 : 0
            case "==": return x == y ? 1 : 0
            case "!=": return x != y ? 1 : 0
            case "&&", "||": return y != 0 ? 1 : 0
            default: preconditionFailure("Invalid binary operator")
            }
        }

        private static func function(_ name: String, _ x: Double, _ y: Double) -> Double {
            switch name {
            case "min": return min(x, y)
            case "max": return max(x, y)
            case "pow": return pow(x, y)
            case "atan2": return atan2(x, y)
            case "mtf":
                if y == 0 { return 0 }
                if y == 1 { return 1 }
                return ((x - 1) * y) / ((2 * x - 1) * y - x)
            default: preconditionFailure("Invalid binary function")
            }
        }

        private static func function(_ name: String, _ x: Double) -> Double {
            switch name {
            case "abs": return abs(x)
            case "ceil": return ceil(x)
            case "exp": return exp(x)
            case "floor": return floor(x)
            case "ln": return log(x)
            case "log", "log10": return log10(x)
            case "log2": return log2(x)
            case "sign": return x > 0 ? 1 : (x < 0 ? -1 : 0)
            case "sqrt": return sqrt(x)
            case "trunc": return trunc(x)
            default: return trigonometricFunction(name, x)
            }
        }

        private static func trigonometricFunction(_ name: String, _ x: Double) -> Double {
            switch name {
            case "acos": return acos(x)
            case "acosh": return acosh(x)
            case "asin": return asin(x)
            case "asinh": return asinh(x)
            case "atan": return atan(x)
            case "atanh": return atanh(x)
            case "cos": return cos(x)
            case "cosh": return cosh(x)
            case "sin": return sin(x)
            case "sinh": return sinh(x)
            case "tan": return tan(x)
            case "tanh": return tanh(x)
            default: preconditionFailure("Invalid unary function")
            }
        }
    }

    private struct Parser {
        private let bytes: [UInt8]
        private let images: Set<String>
        private let parameters: [String: Double]
        private var position = 0
        private var depth = 0
        private var operations = 0
        private(set) var referencedImages = Set<String>()

        init(_ text: String, images: Set<String>, parameters: [String: Double]) throws {
            guard text.utf8.count <= 4096 else { throw Failure.invalidExpression("式が長すぎます") }
            bytes = Array(text.utf8)
            self.images = images
            self.parameters = parameters
        }

        mutating func parse() throws -> Expression {
            let expression = try binary(minimumPrecedence: 1)
            skipWhitespace()
            guard position == bytes.count else { throw Failure.invalidExpression("予期しない文字") }
            return expression
        }

        private mutating func binary(minimumPrecedence: Int) throws -> Expression {
            depth += 1
            guard depth <= 128 else { throw Failure.invalidExpression("式のネストが深すぎます") }
            defer { depth -= 1 }
            var left = try unary()
            while let op = peekOperator(), let precedence = Self.precedence[op], precedence >= minimumPrecedence {
                try countOperation()
                position += op.utf8.count
                let right = try binary(minimumPrecedence: precedence + (op == "^" ? 0 : 1))
                left = .binary(op, left, right)
            }
            return left
        }

        private mutating func unary() throws -> Expression {
            skipWhitespace()
            if position < bytes.count, [UInt8(43), 45, 33, 126].contains(bytes[position]) {
                try countOperation()
                let op = String(UnicodeScalar(bytes[position]))
                position += 1
                depth += 1
                guard depth <= 128 else { throw Failure.invalidExpression("式のネストが深すぎます") }
                defer { depth -= 1 }
                return .unary(op, try binary(minimumPrecedence: 7))
            }
            return try primary()
        }

        private mutating func primary() throws -> Expression {
            skipWhitespace()
            guard position < bytes.count else { throw Failure.invalidExpression("式が途中で終わっています") }
            if consume("(") {
                let value = try binary(minimumPrecedence: 1)
                guard consume(")") else { throw Failure.invalidExpression("閉じ括弧がありません") }
                return value
            }
            if PixelMathProcessor.isDigit(bytes[position]) || bytes[position] == 46 {
                return try number()
            }
            let start = position
            if bytes[position] == 36 {
                position += 1
                guard position < bytes.count, bytes[position] == 84 else { throw Failure.invalidExpression("$") }
                position += 1
            } else {
                guard PixelMathProcessor.isLetter(bytes[position]) || bytes[position] == 95 else {
                    throw Failure.invalidExpression("予期しない文字")
                }
                position += 1
                while position < bytes.count,
                    PixelMathProcessor.isLetter(bytes[position]) || PixelMathProcessor.isDigit(bytes[position])
                        || bytes[position] == 95
                { position += 1 }
            }
            let name = String(decoding: bytes[start..<position], as: UTF8.self)
            if consume("(") {
                try countOperation()
                var args: [Expression] = []
                if !consume(")") {
                    repeat { args.append(try binary(minimumPrecedence: 1)) } while consume(",")
                    guard consume(")") else { throw Failure.invalidExpression("閉じ括弧がありません") }
                }
                guard let arity = Self.functions[name] else { throw Failure.unknownSymbol(name) }
                guard args.count == arity else { throw Failure.invalidExpression("\(name) の引数の数") }
                return .function(name, args)
            }
            if images.contains(name) {
                referencedImages.insert(name)
                return .image(name)
            }
            if let value = parameters[name] { return .constant(value) }
            if name == "pi" { return .constant(.pi) }
            if name == "e" { return .constant(M_E) }
            throw Failure.unknownSymbol(name)
        }

        private mutating func number() throws -> Expression {
            let start = position
            while position < bytes.count, PixelMathProcessor.isDigit(bytes[position]) || bytes[position] == 46 {
                position += 1
            }
            if position < bytes.count, bytes[position] == 69 || bytes[position] == 101 {
                position += 1
                if position < bytes.count, bytes[position] == 43 || bytes[position] == 45 { position += 1 }
                while position < bytes.count, PixelMathProcessor.isDigit(bytes[position]) { position += 1 }
            }
            let text = String(decoding: bytes[start..<position], as: UTF8.self)
            guard let value = Double(text), value.isFinite else { throw Failure.invalidExpression(text) }
            return .constant(value)
        }

        private mutating func skipWhitespace() {
            while position < bytes.count, [UInt8(32), 9, 10, 13].contains(bytes[position]) { position += 1 }
        }

        private mutating func countOperation() throws {
            operations += 1
            guard operations <= 256 else { throw Failure.invalidExpression("演算が多すぎます") }
        }

        private mutating func consume(_ text: String) -> Bool {
            skipWhitespace()
            let token = Array(text.utf8)
            guard bytes[position...].starts(with: token) else { return false }
            position += token.count
            return true
        }

        private mutating func peekOperator() -> String? {
            skipWhitespace()
            return Self.operators.first { bytes[position...].starts(with: $0.utf8) }
        }

        private static let operators = ["<=", ">=", "==", "!=", "&&", "||", "+", "-", "*", "/", "%", "^", "<", ">"]
        private static let precedence = [
            "||": 1, "&&": 2, "==": 3, "!=": 3, "<": 4, "<=": 4, ">": 4, ">=": 4,
            "+": 5, "-": 5, "*": 6, "/": 6, "%": 6, "^": 7,
        ]
        private static let functions: [String: Int] = [
            "abs": 1, "acos": 1, "acosh": 1, "asin": 1, "asinh": 1, "atan": 1, "atanh": 1,
            "ceil": 1, "cos": 1, "cosh": 1, "exp": 1, "floor": 1, "ln": 1, "log": 1,
            "log10": 1, "log2": 1, "sign": 1, "sin": 1, "sinh": 1, "sqrt": 1, "tan": 1,
            "tanh": 1, "trunc": 1, "atan2": 2, "max": 2, "min": 2, "mtf": 2, "pow": 2, "iif": 3,
        ]
    }
}
