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
    private var preRoll = Data()
    private var floor: Double = 0.0016
    private var above = 0
    private var silent = 0
    private(set) var inSpeech = false
    private(set) var level: Double = 0

    mutating func accept(_ chunk: Data, playing: Bool) -> [Event] {
        buffer.append(chunk)
        var events: [Event] = []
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
            level = min(1, energy * 16)
            if !inSpeech {
                preRoll.append(frame)
                if preRoll.count > Self.bytesPerFrame * 14 { preRoll.removeFirst(Self.bytesPerFrame) }
                let threshold = max(playing ? 0.014 : 0.007, min(0.06, floor * (playing ? 4.5 : 3.0)))
                if energy >= threshold {
                    above += 1
                } else {
                    floor = floor * 0.96 + min(energy, 0.025) * 0.04
                    above = max(0, above - 2)
                }
                guard above >= (playing ? 5 : 3) else { continue }
                inSpeech = true
                events.append(.began)
                events.append(.audio(preRoll))
                preRoll.removeAll(keepingCapacity: true)
                above = 0
                silent = 0
            } else {
                events.append(.audio(frame))
                silent = energy < max(0.004, floor * 1.8) ? silent + 1 : 0
                if silent >= 36 {
                    events.append(.end)
                    inSpeech = false
                    silent = 0
                }
            }
        }
        return events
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

    init() {
        (chunks, output) = AsyncStream.makeStream()
        (failures, failure) = AsyncStream.makeStream()
    }

    func start() throws { try Task.checkCancellation() }

    @MainActor func push(_ frame: Data) {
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
