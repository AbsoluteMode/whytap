import Foundation
import os

/// What the call hears, mixed sample by sample: the user's own voice, kept
/// live and quiet, plus the translated speech in the order it arrived. The
/// output device's render callback pulls from it; capture and the provider
/// push into it from other threads. No audio device here, so it is testable.
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
final class VoiceMixCore: @unchecked Sendable {
    /// The original may lag the microphone by at most this much; older
    /// samples are dropped. Two device clocks drift, and a growing backlog
    /// would put the user's voice behind their lips on video.
    static let originalLimitSeconds = 0.15
    /// Translated speech waiting to play; beyond this the oldest is dropped
    /// (a minute behind is no longer a conversation).
    static let translationLimitSeconds = 60.0

    let sampleRate: Double
    private let lock = OSAllocatedUnfairLock()
    private var original: SampleRing
    private var translation: SampleRing
    private var originalGain: Float = VoiceMixCore.gain(decibels: -24)
    private var droppedOriginal = 0
    private var droppedTranslation = 0

    /// `translationSeconds` 0 is the relay's mix: the user's voice only.
    init(sampleRate: Double, translationSeconds: Double = translationLimitSeconds) {
        self.sampleRate = sampleRate
        original = SampleRing(capacity: max(1, Int(sampleRate * Self.originalLimitSeconds)))
        translation = SampleRing(capacity: max(1, Int(sampleRate * translationSeconds)))
    }

    /// Linear gain for a level in dB; `nil` (Off) is silence.
    static func gain(decibels: Double?) -> Float {
        guard let decibels else { return 0 }
        return Float(pow(10, decibels / 20))
    }

    func setOriginalLevel(decibels: Double?) {
        let gain = Self.gain(decibels: decibels)
        lock.withLockUnchecked { originalGain = gain }
    }

    /// Microphone samples at `sampleRate`, mono.
    func pushOriginal(_ samples: UnsafeBufferPointer<Float>) {
        lock.withLockUnchecked { droppedOriginal += original.write(samples) }
    }

    /// Translated speech at `sampleRate`, mono.
    func pushTranslation(_ samples: UnsafeBufferPointer<Float>) {
        lock.withLockUnchecked { droppedTranslation += translation.write(samples) }
    }

    func clearTranslation() {
        lock.withLockUnchecked { translation.removeAll() }
    }

    var pendingTranslationSeconds: Double {
        lock.withLockUnchecked { Double(translation.count) / sampleRate }
    }

    var droppedSeconds: (original: Double, translation: Double) {
        lock.withLockUnchecked { (Double(droppedOriginal) / sampleRate, Double(droppedTranslation) / sampleRate) }
    }

    /// Fills `frames` mono samples. Called on the real-time audio thread:
    /// no allocation, one short lock.
    func render(into output: UnsafeMutablePointer<Float>, frames: Int) {
        lock.withLockUnchecked {
            let originalGain = self.originalGain
            for index in 0..<frames { output[index] = 0 }
            original.read(into: output, frames: frames, gain: originalGain)
            // Translated speech always plays at full level (0 dB).
            translation.read(into: output, frames: frames, gain: 1)
            for index in 0..<frames { output[index] = min(1, max(-1, output[index])) }
        }
    }
}

/// Fixed-capacity FIFO of samples. Writing past capacity drops the oldest.
struct SampleRing {
    private var storage: [Float]
    private var head = 0 // next read
    private(set) var count = 0

    init(capacity: Int) {
        storage = [Float](repeating: 0, count: capacity)
    }

    var capacity: Int { storage.count }

    /// Returns how many old samples were dropped to make room.
    @discardableResult
    mutating func write(_ samples: UnsafeBufferPointer<Float>) -> Int {
        var dropped = 0
        var source = samples[...]
        if source.count > capacity {
            dropped += source.count - capacity
            source = source.suffix(capacity)
        }
        let overflow = count + source.count - capacity
        if overflow > 0 {
            head = (head + overflow) % capacity
            count -= overflow
            dropped += overflow
        }
        var tail = (head + count) % capacity
        for sample in source {
            storage[tail] = sample
            tail += 1
            if tail == capacity { tail = 0 }
        }
        count += source.count
        return dropped
    }

    /// Adds up to `frames` samples times `gain` into `output`; a short
    /// ring leaves the rest as it was.
    mutating func read(into output: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        let take = min(frames, count)
        for index in 0..<take {
            output[index] += storage[head] * gain
            head += 1
            if head == capacity { head = 0 }
        }
        count -= take
    }

    mutating func removeAll() {
        head = 0
        count = 0
    }
}
