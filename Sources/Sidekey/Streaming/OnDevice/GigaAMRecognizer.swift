import Accelerate
import CoreML
import Foundation

/// Only the encoder needs the Neural Engine. Keep the small sequential RNN-T
/// steps in FP32 on CPU and reuse the predictor across blank frames.
/// WHY: .project-docs/decisions/2026-12-28-gigaam-local-speech.md
@available(macOS 15, *)
actor GigaAMRecognizer {
    private enum Failure: Error { case invalidNetwork }
    private static let blank = 1024
    private static let window = 480_000
    private let tokens: [String]
    private let encoder, decoder, joint: MLModel
    private let mel: GigaAMMel
    private let features, length, frame, token, zero: MLMultiArray
    private let encoderInput: MLDictionaryFeatureProvider

    init(directory: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("tokens.json"))
        let pieces = try JSONDecoder().decode([String].self, from: data)
        guard pieces.count == Self.blank else { throw Failure.invalidNetwork }
        tokens = pieces.map { $0.replacingOccurrences(of: "▁", with: " ") }
        mel = try GigaAMMel()
        features = try MLMultiArray(shape: [1, 64, 2999], dataType: .float32)
        length = try MLMultiArray(shape: [1], dataType: .int32)
        encoderInput = try MLDictionaryFeatureProvider(dictionary: ["features": features, "length": length])
        frame = try MLMultiArray(shape: [1, 768], dataType: .float32)
        token = try MLMultiArray(shape: [1, 1], dataType: .int32)
        zero = try MLMultiArray(shape: [1, 1, 320], dataType: .float32)
        zero.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            buffer.initialize(repeating: 0)
        }
        decoder = try Self.load("DecoderStep", from: directory, units: .cpuOnly)
        joint = try Self.load("JointStep", from: directory, units: .cpuOnly)
        encoder = try Self.load("Encoder", from: directory, units: computeUnits)
    }

    private static func load(_ part: String, from root: URL, units: MLComputeUnits) throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = units
        let cache = root.appendingPathComponent("\(part)-\(GigaAMPackage.revision).mlmodelc")
        let fm = FileManager.default
        if fm.fileExists(atPath: cache.path) {
            if let model = try? MLModel(contentsOf: cache, configuration: config) { return model }
            // Core ML can invalidate a compiled model after a system update.
            try fm.removeItem(at: cache)
        }
        let package = root.appendingPathComponent("GigaAMv4\(part).mlpackage")
        let compiled = try MLModel.compileModel(at: package)
        defer { try? fm.removeItem(at: compiled) }
        try fm.moveItem(at: compiled, to: cache)
        return try MLModel(contentsOf: cache, configuration: config)
    }

    func recognize(_ samples: [Float], language: String?) throws -> String {
        var result = [String]()
        var start = 0
        while start < samples.count {
            try Task.checkCancellation()
            let end = Self.endOfWindow(in: samples, startingAt: start)
            let text = try autoreleasepool { try decode(samples[start..<end]) }
            if !text.isEmpty { result.append(text) }
            start = end
        }
        return result.joined(separator: " ")
    }

    /// Prefer a pause near the end of a long window and leave at least
    /// one second for the next pass. Every sample belongs to one window.
    nonisolated static func endOfWindow(in samples: [Float], startingAt start: Int) -> Int {
        let limit = start + window
        guard limit < samples.count else { return samples.count }
        let last = min(samples.count - 16_000, limit) / 320 * 320
        var best = last
        var minimum = Float.infinity
        for end in stride(from: last, through: limit - 64_000, by: -320) {
            let power = vDSP.meanSquare(samples[(end - 320)..<end])
            if power < minimum {
                minimum = power
                best = end
                if power == 0 { break }
            }
        }
        return best
    }

    private func decode(_ samples: ArraySlice<Float>) throws -> String {
        let valid = try mel.extract(samples, into: features)
        guard valid > 0 else { return "" }
        length[0] = NSNumber(value: valid)
        let output = try encoder.prediction(from: encoderInput)
        guard let encoded = output.featureValue(for: "encoded")?.multiArrayValue,
              let count = output.featureValue(for: "encoded_len")?.multiArrayValue?[0].intValue,
              count == (valid + 3) / 4, encoded.shape == [1, 768, 750], encoded.dataType == .float16
        else { throw Failure.invalidNetwork }
        let channelStride = encoded.strides[1].intValue
        let stepStride = encoded.strides[2].intValue
        var prediction = try predict(Self.blank, h: zero, c: zero)
        var text = ""
        #if arch(arm64)
        try encoded.withUnsafeBufferPointer(ofType: Float16.self) { values in
            guard channelStride > 0, stepStride > 0,
                  767 * channelStride + (count - 1) * stepStride < values.count
            else { throw Failure.invalidNetwork }
            for time in 0..<count {
                try Task.checkCancellation()
                frame.withUnsafeMutableBufferPointer(ofType: Float.self) { dest, _ in
                    for i in 0..<768 { dest[i] = Float(values[time * stepStride + i * channelStride]) }
                }
                // A blank advances time without updating the predictor.
                try autoreleasepool {
                    for _ in 0..<10 {
                        let index = try decision(prediction.vector)
                        if index == Self.blank { break }
                        if index != 0 { text += tokens[index] }
                        prediction = try predict(index, h: prediction.h, c: prediction.c)
                    }
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw Failure.invalidNetwork
        #endif
    }

    private typealias Prediction = (vector: MLMultiArray, h: MLMultiArray, c: MLMultiArray)

    private func predict(_ id: Int, h: MLMultiArray, c: MLMultiArray) throws -> Prediction {
        token[0] = NSNumber(value: id)
        let input = try MLDictionaryFeatureProvider(dictionary: ["token": token, "h_in": h, "c_in": c])
        let result = try decoder.prediction(from: input)
        guard let vector = result.featureValue(for: "dec_out")?.multiArrayValue,
              let hidden = result.featureValue(for: "h_out")?.multiArrayValue,
              let cell = result.featureValue(for: "c_out")?.multiArrayValue
        else { throw Failure.invalidNetwork }
        return (vector, hidden, cell)
    }

    private func decision(_ vector: MLMultiArray) throws -> Int {
        let input = try MLDictionaryFeatureProvider(dictionary: ["enc_t": frame, "dec_t": vector])
        let result = try joint.prediction(from: input)
        guard let logits = result.featureValue(for: "logits")?.multiArrayValue,
              logits.dataType == .float32, logits.count == Self.blank + 1, logits.strides.last == 1
        else { throw Failure.invalidNetwork }
        return logits.withUnsafeBufferPointer(ofType: Float.self) { values in
            Int(vDSP.indexOfMaximum(values.prefix(Self.blank + 1)).0)
        }
    }
}
