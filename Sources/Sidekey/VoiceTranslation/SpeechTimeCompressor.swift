import Foundation

/// Shortens speech without changing its pitch (WSOLA): short frames of the
/// input, each shifted a few milliseconds to line up with the previous one,
/// overlap-added with a Hann window. The output starts with the input's
/// first samples and ends with its last ones, so chunks compressed one at a
/// time still join without a click.
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
enum SpeechTimeCompressor {
    /// `rate` above 1 shortens (1.15: 15% faster). Chunks shorter than four
    /// frames (80 ms) come back unchanged.
    static func compress(_ input: [Float], rate: Double, sampleRate: Double) -> [Float] {
        let hop = max(16, Int(sampleRate * 0.010))
        let window = 2 * hop
        let tolerance = max(4, Int(sampleRate * 0.004))
        let count = input.count
        guard rate > 1.001, count >= 4 * window else { return input }
        let frames = max(1, Int((Double(count) / rate - Double(window)) / Double(hop)))
        let last = count - window
        var output = [Float](repeating: 0, count: frames * hop + window)
        // Periodic Hann: two halves overlapped at `hop` sum to one.
        let weights = (0..<window).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(window))) }
        var previous = 0
        input.withUnsafeBufferPointer { x in
            for frame in 0...frames {
                let start: Int
                if frame == 0 {
                    start = 0
                } else if frame == frames {
                    start = last
                } else {
                    // Where this frame would sit at an even pace, moved to
                    // the offset that best continues the previous frame.
                    let nominal = Int((Double(frame) * Double(last) / Double(frames)).rounded())
                    let natural = previous + hop
                    var best = -Float.greatestFiniteMagnitude
                    var chosen = nominal
                    for candidate in max(0, nominal - tolerance)...min(last, nominal + tolerance) {
                        var dot: Float = 0
                        var index = 0
                        while index < hop {
                            dot += x[candidate + index] * x[natural + index]
                            index += 2
                        }
                        if dot > best {
                            best = dot
                            chosen = candidate
                        }
                    }
                    start = chosen
                }
                let offset = frame * hop
                for index in 0..<window {
                    // The first frame keeps its opening and the last its ending
                    // unweighted: they join the neighbouring chunks.
                    let flat = (frame == 0 && index < hop) || (frame == frames && index >= hop)
                    output[offset + index] += x[start + index] * (flat ? 1 : weights[index])
                }
                previous = start
            }
        }
        return output
    }
}
