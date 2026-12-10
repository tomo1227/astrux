import Accelerate

nonisolated final class SharpeningSpectrum {
    struct Coefficients {
        var real: [Float]
        var imaginary: [Float]
    }

    private let setup: FFTSetup
    private let logSide: vDSP_Length
    private let count: Int
    let psf: [Float]
    let laplacian: [Float]

    init?(side: Int, kernel: [Float], verticalKernel: [Float]? = nil) {
        let logSide = vDSP_Length(side.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(logSide, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        self.logSide = logSide
        count = side * side
        func response(_ kernel: [Float]) -> [Float] {
            let radius = kernel.count / 2
            return (0..<side).map { frequency in
                kernel.enumerated().reduce(Float(0)) { sum, pair in
                    sum + pair.element * cos(2 * .pi * Float(frequency * (pair.offset - radius)) / Float(side))
                }
            }
        }
        let horizontal = response(kernel)
        let vertical = response(verticalKernel ?? kernel)
        let derivatives = (0..<side).map { 2 - 2 * cos(2 * .pi * Float($0) / Float(side)) }
        psf = vertical.flatMap { row in horizontal.map { row * $0 } }
        laplacian = derivatives.flatMap { row in derivatives.map { row + $0 } }
    }

    init?(side: Int, trackingDirection: (x: Float, y: Float)) {
        guard side > 0, side.nonzeroBitCount == 1 else { return nil }
        let logSide = vDSP_Length(side.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(logSide, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        self.logSide = logSide
        count = side * side
        let dx = trackingDirection.x
        let dy = trackingDirection.y
        let diagonal = dx != 0 && dy != 0
        let offsets = (-3...3).flatMap { offset -> [(x: Int, y: Int, weight: Float)] in
            let distance = Float(offset) * (diagonal ? 1 / sqrt(2) : 1)
            let x = distance * dx
            let y = distance * dy
            let x0 = Int(floor(x))
            let y0 = Int(floor(y))
            let wx = x - Float(x0)
            let wy = y - Float(y0)
            return [
                (x0, y0, (1 - wx) * (1 - wy) / 7),
                (x0 + 1, y0, wx * (1 - wy) / 7),
                (x0, y0 + 1, (1 - wx) * wy / 7),
                (x0 + 1, y0 + 1, wx * wy / 7),
            ]
        }
        psf = (0..<count).map { i in
            let fx = i % side <= side / 2 ? i % side : i % side - side
            let fy = i / side <= side / 2 ? i / side : i / side - side
            return offsets.reduce(Float.zero) { total, offset in
                let phase =
                    2 * Float.pi * (Float(fx * offset.x) + Float(fy * offset.y)) / Float(side)
                return total + offset.weight * cos(phase)
            }
        }
        laplacian = []
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func forward(_ data: [Float]) -> Coefficients {
        var result = Coefficients(real: data, imaginary: Array(repeating: 0, count: count))
        transform(&result, direction: FFTDirection(FFT_FORWARD))
        return result
    }

    func inverse(_ data: inout Coefficients) -> [Float] {
        transform(&data, direction: FFTDirection(FFT_INVERSE))
        return vDSP.multiply(1 / Float(count), data.real)
    }

    private func transform(_ data: inout Coefficients, direction: FFTDirection) {
        data.real.withUnsafeMutableBufferPointer { real in
            data.imaginary.withUnsafeMutableBufferPointer { imaginary in
                guard let real = real.baseAddress, let imaginary = imaginary.baseAddress else { return }
                var split = DSPSplitComplex(realp: real, imagp: imaginary)
                vDSP_fft2d_zip(setup, &split, 1, 0, logSide, logSide, direction)
            }
        }
    }
}
