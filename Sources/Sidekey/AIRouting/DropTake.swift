import Foundation

/// Audio stays on the speech feature and route chosen at the start, including
/// batch recovery and Retry. A manual switch during capture changes only how
/// the complete transcript will be processed.
// WHY: docs/decisions/2026-12-23-drop-mode-during-recording.md
// WHY: .project-docs/decisions/2026-10-19-api-and-models.md
@MainActor
final class DropTake {
    static let shared = DropTake()

    private(set) var feature: AIFeature = .dropFast
    var outputMode: TranscriptionMode = .fast
    /// The route `feature` had when the take began; `nil` when it was Not set.
    private(set) var route: FeatureRoute?
    /// An edited server can retain its UUID while changing recipients.
    private(set) var serverBaseURL: String?
    private(set) var generation: UInt64 = 0

    /// Only one stage of one take can own Retry. A failed Smart cleanup
    /// cannot take precedence over a later recording.
    enum Retry {
        case audio(Data, app: String?, pid: pid_t?)
        // Closed edits can recover speech and save it, never write to a field.
        case editAudio(Data, app: String?, context: DropEditSession.Context)
        case editHistory(DropProcessingRetry, context: DropEditSession.Context)
        case processing(DropProcessingRetry)
        case paste(DropPasteRetry)
    }
    var pendingRetry: Retry?

    func detachedRecording() -> DropTake {
        let copy = DropTake()
        copy.feature = feature
        copy.outputMode = outputMode
        copy.route = route
        copy.serverBaseURL = serverBaseURL
        return copy
    }

    var recoveryID: UUID?
    var retryInFlight = false
    /// The text request can be an Edit in either dictation mode.
    var textFeature: AIFeature = .dropSmartCleanup

    init() {}

    func begin(mode: TranscriptionMode, route: FeatureRoute?, routing: AIRoutingStore? = nil) {
        invalidate()
        feature = .drop(mode)
        outputMode = mode
        self.route = route
        if case .server(let id) = route?.account {
            serverBaseURL = (routing ?? .shared).server(id)?.baseURL
        } else {
            serverBaseURL = nil
        }
    }

    func invalidate() {
        generation &+= 1
        recoveryID = nil
        textFeature = .dropSmartCleanup
        serverBaseURL = nil
        pendingRetry = nil
        retryInFlight = false
    }

    /// Sleep supersedes every outstanding callback. Preserve a parked Retry,
    /// including one still transcribing or processing. A paste already in
    /// progress may have reached its target and must not be replayed.
    func pauseForSleep(phase: AppPhase) -> AppPhase {
        generation &+= 1
        let retrying = retryInFlight && (phase == .finishing || phase == .verifying)
        if phase != .deliveryFailed && !retrying { pendingRetry = nil }
        retryInFlight = false
        return pendingRetry == nil ? .idle : .deliveryFailed
    }

    func finishRetry(generation: UInt64, phase: AppPhase) {
        guard generation == self.generation else { return }
        retryInFlight = false
        if phase != .deliveryFailed { pendingRetry = nil }
    }
}
