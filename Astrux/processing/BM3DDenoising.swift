import Foundation

nonisolated enum BM3DDenoising {
    private static let block = 8
    private static let invSqrt2: Float = 0.7071067811865476

    static func apply(_ input: [Float], side: Int, sigma: Float) throws -> [Float] {
        guard side >= block, input.count == side * side else { throw SharpeningProcessor.Failure.invalidImage }
        let basic = try stage(input, guide: input, side: side, sigma: sigma, wiener: false)
        return try stage(input, guide: basic, side: side, sigma: sigma, wiener: true)
    }

    private static func stage(_ input: [Float], guide: [Float], side: Int, sigma: Float, wiener: Bool) throws -> [Float]
    {
        let last = side - block
        var positions = Array(stride(from: 0, through: last, by: 4))
        if positions.last != last { positions.append(last) }
        var sum = [Float](repeating: 0, count: input.count)
        var total = [Float](repeating: 0, count: input.count)
        for y in positions {
            try Task.checkCancellation()
            for x in positions {
                let blocks = matches(guide, side: side, sigma: sigma, x: x, y: y)
                var observed = blocks.flatMap { patch(input, side: side, x: $0.0, y: $0.1) }
                for index in blocks.indices { transform2D(&observed, offset: index * 64, inverse: false) }
                transformGroup(&observed, count: blocks.count, inverse: false)

                var energy: Float = 0
                if wiener {
                    var reference = blocks.flatMap { patch(guide, side: side, x: $0.0, y: $0.1) }
                    for index in blocks.indices { transform2D(&reference, offset: index * 64, inverse: false) }
                    transformGroup(&reference, count: blocks.count, inverse: false)
                    for i in observed.indices {
                        let power = reference[i] * reference[i]
                        let gain = power / (power + sigma * sigma)
                        observed[i] *= gain
                        energy += gain * gain
                    }
                } else {
                    for i in observed.indices {
                        if abs(observed[i]) < 2.7 * sigma {
                            observed[i] = 0
                        } else {
                            energy += 1
                        }
                    }
                }
                transformGroup(&observed, count: blocks.count, inverse: true)
                for index in blocks.indices { transform2D(&observed, offset: index * 64, inverse: true) }
                let weight = 1 / max(1, energy)
                for (index, point) in blocks.enumerated() {
                    for dy in 0..<block {
                        for dx in 0..<block {
                            let destination = (point.1 + dy) * side + point.0 + dx
                            sum[destination] += weight * observed[index * 64 + dy * block + dx]
                            total[destination] += weight
                        }
                    }
                }
            }
        }
        guard total.allSatisfy({ $0 > 0 }) else { throw SharpeningProcessor.Failure.render }
        return sum.indices.map { sum[$0] / total[$0] }
    }

    private static func matches(_ guide: [Float], side: Int, sigma: Float, x: Int, y: Int) -> [(Int, Int)] {
        var candidates: [(distance: Float, x: Int, y: Int)] = []
        for dy in stride(from: -8, through: 8, by: 4) {
            for dx in stride(from: -8, through: 8, by: 4) {
                let px = x + dx
                let py = y + dy
                guard px >= 0, py >= 0, px + block <= side, py + block <= side else { continue }
                if dx == 0 && dy == 0 { continue }
                var distance: Float = 0
                for row in 0..<block {
                    for col in 0..<block {
                        let a = guide[(y + row) * side + x + col]
                        let b = guide[(py + row) * side + px + col]
                        let difference = a - b
                        distance += difference * difference
                    }
                }
                distance /= 64
                if distance <= 4 * sigma * sigma { candidates.append((distance, px, py)) }
            }
        }
        candidates.sort {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.y != $1.y { return $0.y < $1.y }
            return $0.x < $1.x
        }
        let count = candidates.count >= 7 ? 8 : candidates.count >= 3 ? 4 : candidates.count >= 1 ? 2 : 1
        return [(x, y)] + candidates.prefix(count - 1).map { ($0.x, $0.y) }
    }

    private static func patch(_ input: [Float], side: Int, x: Int, y: Int) -> [Float] {
        var values = [Float](repeating: 0, count: 64)
        for row in 0..<block {
            for col in 0..<block { values[row * block + col] = input[(y + row) * side + x + col] }
        }
        return values
    }

    private static func transform2D(_ values: inout [Float], offset: Int, inverse: Bool) {
        var line = [Float](repeating: 0, count: block)
        for row in 0..<block {
            for col in 0..<block { line[col] = values[offset + row * block + col] }
            haar(&line, inverse: inverse)
            for col in 0..<block { values[offset + row * block + col] = line[col] }
        }
        for col in 0..<block {
            for row in 0..<block { line[row] = values[offset + row * block + col] }
            haar(&line, inverse: inverse)
            for row in 0..<block { values[offset + row * block + col] = line[row] }
        }
    }

    private static func transformGroup(_ values: inout [Float], count: Int, inverse: Bool) {
        var line = [Float](repeating: 0, count: count)
        for coefficient in 0..<64 {
            for index in 0..<count { line[index] = values[index * 64 + coefficient] }
            haar(&line, inverse: inverse)
            for index in 0..<count { values[index * 64 + coefficient] = line[index] }
        }
    }

    private static func haar(_ values: inout [Float], inverse: Bool) {
        guard values.count > 1 else { return }
        var scratch = [Float](repeating: 0, count: values.count)
        if inverse {
            var length = 2
            while length <= values.count {
                for i in 0..<(length / 2) {
                    scratch[2 * i] = (values[i] + values[i + length / 2]) * invSqrt2
                    scratch[2 * i + 1] = (values[i] - values[i + length / 2]) * invSqrt2
                }
                for i in 0..<length { values[i] = scratch[i] }
                length *= 2
            }
        } else {
            var length = values.count
            while length > 1 {
                for i in 0..<(length / 2) {
                    scratch[i] = (values[2 * i] + values[2 * i + 1]) * invSqrt2
                    scratch[i + length / 2] = (values[2 * i] - values[2 * i + 1]) * invSqrt2
                }
                for i in 0..<length { values[i] = scratch[i] }
                length /= 2
            }
        }
    }
}
