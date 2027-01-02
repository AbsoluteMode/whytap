import AppKit
import Combine
import Foundation

/// Drives the Right-Option Google-search gesture: a typed query (tap) or a
/// spoken query (hold) is turned into a Google results URL and opened in the
/// default browser. No CLI, no answer panel — the result lives in the browser.
@MainActor
final class GoogleSearchController {
    /// Opens a URL in the default browser. Injected for tests.
    private let openURL: (URL) -> Void
    /// Builds a realtime voice session (same factory shape the agent uses).
    /// Returns nil in tests / when realtime voice is unavailable.
    private let voiceSessionFactory: @MainActor () async -> (any StreamingSessionRunning)?
    /// Bridges live partial transcripts into the island wing — mirrors the agent
    /// voice path's `session.onTranscriptUpdate -> islandAgentFlow.transcriptUpdated`.
    /// Default no-op for tests / when there is no island surface.
    private let onTranscript: (String) -> Void
    private let onVoiceRecordingChanged: (Bool) -> Void
    private let preferences: UserPreferencesCache?
    private var capabilityChanges: AnyCancellable?
    var onRecognitionFailure: ((Error, Data, String, RecoveryDestination) -> Void)?
    private var partial = ""
    private var destination: RecoveryDestination?
    private var stopping = false

    private var runTask: Task<Void, Never>?
    private var voiceSession: (any StreamingSessionRunning)?

    init(
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        preferences: UserPreferencesCache? = nil,
        voiceSessionFactory: @escaping @MainActor () async -> (any StreamingSessionRunning)?,
        onTranscript: @escaping (String) -> Void = { _ in },
        onVoiceRecordingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.openURL = openURL
        self.voiceSessionFactory = voiceSessionFactory
        self.onTranscript = onTranscript
        self.onVoiceRecordingChanged = onVoiceRecordingChanged
        self.preferences = preferences
        if let preferences {
            // Settings and sync publish on the main actor. Cancel before a
            // queued final transcript can win a race with the disabled flag.
            capabilityChanges = NotificationCenter.default.publisher(for: .sidekeyCapabilityFlagsChanged)
                .sink { [weak self] _ in
                    if !preferences.currentGoogleEnabled { self?.handleCancel() }
                }
        }
    }

    // MARK: Text (tap)

    func submitText(_ text: String) {
        guard preferences?.currentGoogleEnabled != false,
              let url = GoogleSearchURL.make(query: text) else { return }
        openURL(url)
    }

    // MARK: Voice

    func handleVoiceTap() async {
        if runTask == nil { handleHoldStart() }
        else { await handleHoldEnd() }
    }

    func handleHoldStart() {
        teardownVoiceSession()
        guard preferences?.currentGoogleEnabled != false else { return }
        partial = ""
        destination = onRecognitionFailure == nil ? nil : RecoveryDestination(.voiceSearch)
        runTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard let session = await self.voiceSessionFactory() else {
                if !Task.isCancelled { self.finishRecording() }
                return
            }
            if Task.isCancelled { await session.cancel(); return }
            // Bridge live partials into the island wing, exactly as the agent
            // voice path does — without this the Google wing shows no words.
            session.onTranscriptUpdate = { [weak self, weak session] text in
                guard let self, let session, self.voiceSession === session else { return }
                self.partial = text
                self.onTranscript(text)
            }
            self.voiceSession = session
            let result = await session.run()
            guard !Task.isCancelled, self.voiceSession === session else { return }
            self.handleStreamResult(result)
        }
        onVoiceRecordingChanged(true)
    }

    func handleHoldEnd() async {
        guard !stopping else { return }
        if let session = voiceSession {
            stopping = true
            await session.stop()  // resolves run() -> handleStreamResult
        } else if runTask != nil {
            teardownVoiceSession()
        }
    }

    func handleCancel() {
        teardownVoiceSession()
    }

    private func teardownVoiceSession() {
        runTask?.cancel()
        if let session = voiceSession {
            session.onTranscriptUpdate = nil
            Task { await session.cancel() }
        }
        finishRecording()
    }

    private func finishRecording() {
        guard runTask != nil else { return }
        stopping = false
        runTask = nil
        voiceSession = nil
        onVoiceRecordingChanged(false)
    }

    private func handleStreamResult(_ result: StreamingSessionResult) {
        let audio = voiceSession?.capturedAudioPCM16() ?? Data()
        let partial = self.partial
        self.partial = ""
        let destination = self.destination
        self.destination = nil
        finishRecording()
        switch result {
        case .transcript(let text), .endpointDetected(let text):
            submitText(text)
        case .failed(let error):
            if let destination { onRecognitionFailure?(error, audio, partial, destination) }
        case .degraded:
            if let destination { onRecognitionFailure?(ModelFailure(.unavailable), audio, partial, destination) }
        case .cancelled: break
        }
    }

    /// Test seam: drives `handleStreamResult` directly without a live session.
    func handleStreamResultForTesting(_ result: StreamingSessionResult) async {
        handleStreamResult(result)
    }
}
