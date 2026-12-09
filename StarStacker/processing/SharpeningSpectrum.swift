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

    init?(side: Int, kernel: [Float]) {
        let logSide = vDSP_Length(side.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(logSide, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        self.logSide = logSide
        count = side * side
        let radius = kernel.count / 2
        let line = (0..<side).map { frequency in
            kernel.enumerated().reduce(Float(0)) { sum, pair in
                sum + pair.element * cos(2 * .pi * Float(frequency * (pair.offset - radius)) / Float(side))
            }
        }
        let derivatives = (0..<side).map { 2 - 2 * cos(2 * .pi * Float($0) / Float(side)) }
        psf = line.flatMap { row in line.map { row * $0 } }
        laplacian = derivatives.flatMap { row in derivatives.map { row + $0 } }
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
