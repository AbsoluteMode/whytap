import Foundation

/// Common contract for any drop transcription session (direct-to-provider
/// in production, fakes in tests). Lets `TranscriptionSessionFactory`
/// route without the caller knowing which provider runs.
///
/// Inherits `AgentRealtimeVoiceSessioning` (`run`/`stop`/`cancel`) so the same
/// factory-built session can drive both the drop flow and the agent voice
/// factory. `stop()` finalizes (end-of-stream) on a user hotkey release;
/// `cancel()` tears down on app termination / sleep without waiting for the
/// provider.
@MainActor
protocol StreamingSessionRunning: AgentRealtimeVoiceSessioning {
    func run() async -> StreamingSessionResult
    func stop() async
    func cancel() async

    /// PCM16 retained locally for the current turn. The degraded-recovery path
    /// (AppDelegate) batch-transcribes this when a session resolves `.degraded`
    /// after a live-stream blip. Defaults to empty for sessions that do not
    /// retain audio (e.g. BYOK direct), whose degrade path is deferred.
    func capturedAudioPCM16() -> Data
}

extension StreamingSessionRunning {
    func capturedAudioPCM16() -> Data { Data() }
}

enum BYOKStreamEvent: Equatable {
    case partial(String)
    case final(String)
    case done(String)
    case error(String)
}

/// How `DirectProviderStreamingSession` composes the live transcript out of
/// an upstream's `.final`/`.partial` texts.
///
/// - `.wordBoundary`: finals are whole words/segments with no spacing of
///   their own (Deepgram/ElevenLabs/OpenAI) — insert a space between
///   adjacent segments unless one already touches whitespace.
/// - `.verbatim`: finals are per-token fragments that carry their own
///   leading spaces at word boundaries (Soniox tokens) — concatenate
///   untouched; inserting spaces splits words into syllables.
///
/// WHY: docs/decisions/2026-07-22-hub-token-join-and-batch-recovery-deadline.md
enum BYOKTranscriptJoin: Equatable {
    case wordBoundary
    case verbatim
}

enum BYOKStreamErrorCode {
    static let endOfStreamSendFailed = "end_of_stream_send_failed"
    /// The provider refused the session or a turn (an OpenAI Realtime
    /// `error` or failed transcription). Drop treats it like a broken
    /// connection: the take's own audio goes to the batch rung, whose answer
    /// names the reason (refused key, no credit, busy).
    // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
    static let providerRefused = "provider_refused"
}

/// A recoverable prefix is useful for dictation. Live must also know the
/// provider reached the end of the audio before the text can run a command.
/// State is local to one stream. Writes and replies use different queues.
/// WHY: .project-docs/decisions/2026-12-26-agent-live.md
final class BYOKCommandInput: @unchecked Sendable {
    private enum State { case sending, ending, confirmed, incomplete }
    private let lock = NSLock()
    private var state = State.sending

    func endRequested() { lock.withLock { if state == .sending { state = .ending } } }
    func acknowledged() { lock.withLock { if state == .ending { state = .confirmed } } }
    func lostAudio() { lock.withLock { state = .incomplete } }
    var confirmed: Bool { lock.withLock { state == .confirmed } }
}

protocol BYOKUpstreamSession: AnyObject {
    var commandInputConfirmed: Bool { get }
    var events: AsyncStream<BYOKStreamEvent> { get }

    /// Composition semantics for this upstream's `.final`/`.partial` texts.
    /// Session-level (not per-event) on purpose: every live upstream speaks
    /// ONE provider's token shape for its whole lifetime.
    var finalsJoin: BYOKTranscriptJoin { get }

    /// Token-framed providers end every transcript frame with its partial
    /// tail (possibly empty). Only that event has the complete display text.
    var emitsPartialAfterFrameFinals: Bool { get }

    /// Every partial is the whole uncommitted segment so far (ElevenLabs),
    /// and finals arrive only when a segment is committed. Subtitles translate
    /// the stable start of such a partial instead of waiting for the commit.
    var partialsSpanSegment: Bool { get }

    func sendAudio(_ pcm: Data) async
    func endInput() async
    func close() async
    func usageSnapshot() async -> BYOKUsageSnapshot?
}

struct BYOKUsageSnapshot: Sendable {
    var acceptedAudioBytes: Int?
    var failed = false
    var providerReference: String? = nil
}

extension BYOKUpstreamSession {
    /// New adapters must supply their own end-of-input evidence for Live.
    var commandInputConfirmed: Bool { false }
    func usageSnapshot() async -> BYOKUsageSnapshot? { nil }
    var emitsPartialAfterFrameFinals: Bool { false }
    var partialsSpanSegment: Bool { false }
    /// Default matches the historical behavior: BYOK providers emit whole
    /// words/segments, so segments are joined at word boundaries.
    var finalsJoin: BYOKTranscriptJoin { .wordBoundary }
}

protocol BYOKTranscriptionAdapter {
    func open(language: String?, terms: [String]) async throws -> BYOKUpstreamSession
}
