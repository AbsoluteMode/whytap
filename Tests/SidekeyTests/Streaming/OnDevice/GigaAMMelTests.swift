import CoreML
import XCTest
@testable import Sidekey

final class GigaAMMelTests: XCTestCase {
    func test_nonzero_slice_matches_reference_power_spectrogram() throws {
        let mel = try GigaAMMel()
        let features = try MLMultiArray(shape: [1, 64, 2999], dataType: .float32)
        let signal = (0..<840).map { index -> Float in
            let value = (index * 163 + index * index * 43) % 1021
            return Float(value - 510) / 1024
        }
        let frames = try mel.extract(signal[27...], into: features)
        XCTAssertEqual(frames, 4)

        // Independent NumPy float64 reference on this slice: 320-point
        // np.hanning(321)[:-1], stride 160, abs(rfft)**2, 64 unnormalized
        // HTK triangles and natural log. Includes the lowest and highest bins.
        let reference: [(Int, [Float])] = [
            (0, [0.51984428, 1.95748908, 1.92105675, 0.56869814]),
            (5, [-2.94629191, 2.58397882, 2.55506571, -2.51084975]),
            (22, [1.91478401, 1.03174899, 1.05726059, 1.89729929]),
            (47, [4.08193070, 3.54180253, 3.54051545, 4.06052983]),
            (63, [4.04557647, 4.21301545, 4.21705387, 4.03719350])
        ]
        for (band, row) in reference {
            for (frame, value) in row.enumerated() {
                XCTAssertEqual(features[band * 2999 + frame].floatValue, value, accuracy: 0.0001)
            }
        }
    }

    func test_silence_keeps_log_floor_and_reuse_clears_only_padding() throws {
        let mel = try GigaAMMel()
        let features = try MLMultiArray(shape: [1, 64, 2999], dataType: .float32)
        let silence = [Float](repeating: 0, count: 480_000)
        for (count, expected) in [(480_000, 2999), (480, 2), (479, 1), (320, 1), (319, 0), (0, 0)] {
            XCTAssertEqual(try mel.extract(silence.prefix(count), into: features), expected)
            features.withUnsafeBufferPointer(ofType: Float.self) { values in
                for band in 0..<64 {
                    let start = band * 2999
                    if expected > 0 {
                        XCTAssertEqual(values[start + expected - 1], logf(1e-9), accuracy: 1e-5)
                    }
                    XCTAssertTrue(values[(start + expected)..<(start + 2999)].allSatisfy { $0 == 0 })
                }
            }
        }
    }

    func test_refuses_oversized_window_and_incompatible_storage() throws {
        let mel = try GigaAMMel()
        let samples = [Float](repeating: 0, count: 480_001)
        let features = try MLMultiArray(shape: [1, 64, 2999], dataType: .float32)
        XCTAssertThrowsError(try mel.extract(samples[...], into: features))
        let transposed = try MLMultiArray(shape: [1, 2999, 64], dataType: .float32)
        XCTAssertThrowsError(try mel.extract(samples.prefix(320), into: transposed))
        let wrongType = try MLMultiArray(shape: [1, 64, 2999], dataType: .float16)
        XCTAssertThrowsError(try mel.extract(samples.prefix(320), into: wrongType))
    }
}
