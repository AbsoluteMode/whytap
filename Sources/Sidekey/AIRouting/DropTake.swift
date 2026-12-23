import Foundation

/// The mode and route a Drop take started with. `begin` runs once, when the
/// take starts; everything that happens to the take afterwards (finishing the
/// stream, Retry, delivery) reads the mode from here, not from the current
/// preference, so a mode switch in the island mid-take changes the next take
/// and never this one. The Fast/Smart output rules stay in `DropOutputPolicy`.
// WHY: .project-docs/decisions/2026-10-19-api-and-models.md
@MainActor
final class DropTake {
    static let shared = DropTake()

    /// `.fast` until the first take begins.
    private(set) var mode: TranscriptionMode = .fast
    /// The route `feature` had when the take began; `nil` when it was Not set.
    private(set) var route: FeatureRoute?
    /// An edited server can retain its UUID while changing recipients.
    private(set) var serverBaseURL: String?
    private(set) var generation: UInt64 = 0

    /// Only one stage of one take can own Retry. A failed Smart cleanup
    /// cannot take precedence over a later recording.
    enum Retry {
        case audio(Data, app: String?, pid: pid_t?)
        case processing(DropProcessingRetry)
        case paste(DropPasteRetry)
    }
    var pendingRetry: Retry?
    var retryInFlight = false
    /// The text request can be an Edit in either dictation mode.
    var textFeature: AIFeature = .dropSmartCleanup

    init() {}

    /// The feature the take runs on.
    var feature: AIFeature { .drop(mode) }

    func begin(mode: TranscriptionMode, route: FeatureRoute?, routing: AIRoutingStore? = nil) {
        invalidate()
        self.mode = mode
        self.route = route
        if case .server(let id) = route?.account {
            serverBaseURL = (routing ?? .shared).server(id)?.baseURL
        } else {
            serverBaseURL = nil
        }
    }

    func invalidate() {
        generation &+= 1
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
