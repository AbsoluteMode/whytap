import Foundation

/// Sample clock, not wall time. Input is mono PCM16 at 16 kHz. The small
/// pre-roll never leaves this Mac unless it is part of a detected utterance.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
struct LiveSpeechGate {
    enum Event: Equatable {
        case began, audio(Data), end
    }

    private static let bytesPerFrame = 640 // 20 ms
    private var buffer = Data()
    // A soft first syllable can be separated from the next one by a
    // short gap. Keep a little extra lead only if it contains signal.
    private var preRoll: [(frame: Data, signal: Bool)] = []
    private var floor: Double = 0.0016
    private var above = 0
    private var silent = 0
    private(set) var inSpeech = false
    private(set) var level: Double = 0

    /// Use shorter natural pauses for held speech and Mac work. The provider
    /// must still acknowledge each segment before it can request an action.
    mutating func accept(_ chunk: Data, conversational: Bool = false, endBudget: Int = .max) -> [Event] {
        var allowedEnds = endBudget
        buffer.append(chunk)
        var events: [Event] = []
        // A capture packet can contain a whole syllable followed by silence.
        // Meter its strongest complete frame, independently of segmentation.
        var peak: Double = 0
        let hasFrame = buffer.count >= Self.bytesPerFrame
        while buffer.count >= Self.bytesPerFrame {
            let frame = Data(buffer.prefix(Self.bytesPerFrame))
            buffer.removeFirst(Self.bytesPerFrame)
            let energy = frame.withUnsafeBytes { bytes -> Double in
                var square = 0.0
                for i in stride(from: 0, to: bytes.count, by: 2) {
                    let v = Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: Int16.self))) / 32768.0
                    square += v * v
                }
                return sqrt(square / Double(bytes.count / 2))
            }
            peak = max(peak, energy)
            if !inSpeech {
                preRoll.append((frame, energy >= max(0.003, floor * 1.5)))
                let capacity = 32
                if preRoll.count > capacity { preRoll.removeFirst(preRoll.count - capacity) }
                let threshold = max(0.007, min(0.06, floor * 3.0))
                if energy >= threshold {
                    above += 1
                } else {
                    floor = floor * 0.96 + min(energy, 0.025) * 0.04
                    above = max(0, above - 2)
                }
                guard above >= 3 else { continue }
                inSpeech = true
                events.append(.began)
                var start = max(0, preRoll.count - 14)
                if let first = preRoll.prefix(start).firstIndex(where: { $0.signal }) {
                    start = max(0, first - 2)
                }
                var lead = Data(capacity: (preRoll.count - start) * Self.bytesPerFrame)
                for sample in preRoll[start...] { lead.append(sample.frame) }
                events.append(.audio(lead))
                preRoll.removeAll(keepingCapacity: true)
                above = 0
                silent = 0
            } else {
                events.append(.audio(frame))
                silent = energy < max(0.004, floor * 1.8) ? silent + 1 : 0
                if allowedEnds > 0, silent >= (conversational ? 21 : 36) {
                    allowedEnds -= 1
                    events.append(.end)
                    inSpeech = false
                    silent = 0
                }
            }
        }
        if hasFrame {
            level = peak > 0 ? Double(AudioMeter.normalize(dB: 20 * log10(Float(peak)))) : 0
        }
        return events
    }

    /// Releasing a held key ends the utterance immediately. Include the
    /// last incomplete 20 ms packet, without adding synthetic silence.
    mutating func finishHeld() -> Data {
        defer { reset() }
        return inSpeech ? Data(buffer.prefix(buffer.count - buffer.count % 2)) : Data()
    }

    mutating func reset() { self = LiveSpeechGate() }
}

/// One turn, using the existing Agent Voice model. No independent microphone,
/// global Drop meter, history file, or recording of the whole conversation.
final class LiveUtterance: StreamingAudioSourcing, @unchecked Sendable {
    let chunks: AsyncStream<Data>
    let failures: AsyncStream<StreamingAudioEngineError>
    private let output: AsyncStream<Data>.Continuation
    private let failure: AsyncStream<StreamingAudioEngineError>.Continuation
    private var buffer = Data()
    // Only this utterance. Released with the take unless recognition failed.
    @MainActor private(set) var recording = Data()

    init() {
        (chunks, output) = AsyncStream.makeStream()
        (failures, failure) = AsyncStream.makeStream()
    }

    func start() throws { try Task.checkCancellation() }

    @MainActor func push(_ frame: Data) {
        recording.append(frame)
        buffer.append(frame)
        if buffer.count >= 3200 { drain() }
    }

    @MainActor func finish() { drain(); stop() }
    @MainActor func stop() {
        buffer.removeAll()
        output.finish()
        failure.finish()
    }

    @MainActor private func drain() {
        if !buffer.isEmpty { output.yield(buffer); buffer = Data() }
    }
}
