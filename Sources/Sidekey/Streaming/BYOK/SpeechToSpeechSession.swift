import Foundation

/// What a speech-to-speech session reports: the original as the provider
/// heard it, the translation as text, the translated speech itself, and how
/// the connection is doing. Texts are append-only deltas.
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
enum SpeechToSpeechEvent: Equatable {
    case heard(String)
    case translated(String)
    /// Translated speech, mono PCM16 little-endian at `sampleRate`. Chunks of
    /// pure digital silence are never sent: providers stream them faster than
    /// real time, and a player that queued them would only fall behind.
    case audio(Data, sampleRate: Int)
    /// The provider asked to move to a new connection (or the old one
    /// dropped); audio is held until `.reconnected`.
    case reconnecting
    case reconnected
    /// The user has been quiet a while, so the provider connection was let
    /// go: nothing is sent or billed until they speak again.
    case released
    /// Speech after a release: a new connection is opening. The audio is
    /// held and goes out first once it is open.
    case resuming
    /// The new connection is open.
    case resumed
    /// The provider played out the last translation and the session ended.
    case closed
    case failed(SpeechTranslationFailure)
}

/// One live session: microphone audio in, translated speech out
/// (Gemini Live Translate). Unlike `SpeechTranslationSession` (Subtitles,
/// text out), the result is meant to be played to someone.
protocol SpeechToSpeechSession: AnyObject, Sendable {
    var events: AsyncStream<SpeechToSpeechEvent> { get }
    /// Mono PCM16 sample rate `sendAudio` takes.
    var inputSampleRate: Int { get }
    func sendAudio(_ pcm: Data) async
    /// Sends what is buffered and asks the provider to finish; `.closed`
    /// follows once the translation has played out.
    func endInput() async
    func close() async
}

enum PCM16 {
    /// Samples as Float in -1...1.
    static func floats(_ data: Data) -> [Float] {
        data.withUnsafeBytes { raw -> [Float] in
            (0..<raw.count / 2).map { index in
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
            }
        }
    }

    /// Root mean square in 0...1.
    static func rms(_ data: Data) -> Float {
        data.withUnsafeBytes { raw -> Float in
            let count = raw.count / 2
            guard count > 0 else { return 0 }
            var sum: Float = 0
            for index in 0..<count {
                let sample = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
                sum += sample * sample
            }
            return (sum / Float(count)).squareRoot()
        }
    }

    /// True when every sample is within `threshold` of zero (about -78 dBFS
    /// for 4): the provider's padding, not speech.
    static func isDigitalSilence(_ data: Data, threshold: Int16 = 4) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            let count = raw.count / 2
            for index in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                if sample > threshold || sample < -threshold { return false }
            }
            return true
        }
    }
}
