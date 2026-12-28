import Accelerate
import CoreML

/// The GigaAM v4 RNN-T frontend, for one serial decoder. Reuse the DFT
/// plan and scratch space across previews. Only transform complete frames.
final class GigaAMMel {
    private enum Failure: Error { case unavailableDFT, invalidInput }
    private let dft: vDSP_DFT_Setup
    private let window: [Float]
    private static let filters = makeFilters()
    private var power = [Float](repeating: 0, count: 2999 * 160)
    private var mel = [Float](repeating: 0, count: 2999 * 64)

    init() throws {
        guard let dft = vDSP_DFT_zrop_CreateSetup(nil, 320, .FORWARD) else {
            throw Failure.unavailableDFT
        }
        self.dft = dft
        // Periodic Hann. The real vDSP forward DFT doubles the amplitude,
        // so absorb the inverse scale in the window once, before squaring.
        var hann = [Float](repeating: 0, count: 320)
        vDSP_hann_window(&hann, 320, Int32(vDSP_HANN_DENORM))
        window = hann.map { $0 * 0.5 }
    }

    deinit { vDSP_DFT_DestroySetup(dft) }

    /// 16 kHz mono PCM, no centering. Returns the unpadded length to mask
    /// the encoder input. Clear the tail even if the last take was longer.
    func extract(_ samples: ArraySlice<Float>, into features: MLMultiArray) throws -> Int {
        guard samples.count <= 480_000, features.dataType == .float32,
              features.shape == [1, 64, 2999] else { throw Failure.invalidInput }
        let frames = max(0, samples.count / 160 - 1)
        let count = frames * 64
        try features.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
            guard strides[1] == 2999, strides[2] == 1,
                  let output = buffer.baseAddress, buffer.count >= 2999 * 64 else {
                throw Failure.invalidInput
            }
            guard frames > 0 else {
                vDSP_vclr(output, 1, 2999 * 64)
                return
            }
            samples.withUnsafeBufferPointer { pcm in
                spectra(pcm.baseAddress!, frames: frames)
            }
            vDSP_mmul(power, 1, Self.filters, 1, &mel, 1, vDSP_Length(frames), 64, 160)
            mel.withUnsafeMutableBufferPointer { values in
                let x = values.baseAddress!
                var low: Float = 1e-9, high: Float = 1e9
                var n = Int32(count)
                vDSP_vclip(x, 1, &low, &high, x, 1, vDSP_Length(count))
                vvlogf(x, x, &n)
                vDSP_vclr(x + count, 1, vDSP_Length(values.count - count))
                vDSP_mtrans(x, 1, output, 1, 64, 2999)
            }
        }
        return frames
    }

    private func spectra(_ pcm: UnsafePointer<Float>, frames: Int) {
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 640) { workspace in
            let even = workspace.baseAddress!
            let odd = even + 160
            var spectrum = DSPSplitComplex(realp: even + 320, imagp: even + 480)
            window.withUnsafeBufferPointer { hann in
                power.withUnsafeMutableBufferPointer { values in
                    for frame in 0..<frames {
                        let x = pcm + frame * 160
                        vDSP_vmul(x, 2, hann.baseAddress!, 2, even, 1, 160)
                        vDSP_vmul(x + 1, 2, hann.baseAddress! + 1, 2, odd, 1, 160)
                        vDSP_DFT_Execute(dft, even, odd, spectrum.realp, spectrum.imagp)
                        // Slot zero packs DC and Nyquist. Both endpoints
                        // have zero weight in every triangular filter.
                        vDSP_zvmags(&spectrum, 1, values.baseAddress! + frame * 160, 1, 160)
                    }
                }
            }
        }
    }

    /// Unnormalized HTK mel triangles from 0 to 8 kHz at 50 Hz per bin.
    private static func makeFilters() -> [Float] {
        let edges = (0...65).map { 700 * (pow(1 + 8000.0 / 700, Double($0) / 65) - 1) }
        var weights = [Float](repeating: 0, count: 160 * 64)
        for bin in 1..<160 {
            let hz = Double(bin * 50)
            for band in 0..<64 {
                let rising = (hz - edges[band]) / (edges[band + 1] - edges[band])
                let falling = (edges[band + 2] - hz) / (edges[band + 2] - edges[band + 1])
                weights[bin * 64 + band] = Float(max(0, min(rising, falling)))
            }
        }
        return weights
    }
}
