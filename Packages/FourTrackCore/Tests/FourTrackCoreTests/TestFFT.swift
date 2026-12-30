import CPlayback
@testable import FourTrackCore

/// The app's Fourier transform, for tests that need one.
final class TestFFT {
    private let n: Int
    private let pointer: OpaquePointer

    init(_ n: Int) {
        self.n = n
        pointer = pb_fft_create(Int32(n))
    }

    deinit { pb_fft_destroy(pointer) }

    func forward(_ x: [Float]) -> (re: [Float], im: [Float]) {
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re
        var scratch = [Float](repeating: 0, count: 2 * n)
        pb_fft_forward(pointer, x, &re, &im, &scratch)
        return (re, im)
    }

    func inverse(_ re: [Float], _ im: [Float]) -> [Float] {
        var x = [Float](repeating: 0, count: n), scratch = [Float](repeating: 0, count: 2 * n)
        pb_fft_inverse(pointer, re, im, &x, &scratch)
        return x
    }
}
