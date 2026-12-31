import Foundation
import Observation

enum AppPhase: Equatable {
    case idle
    case recording
    case transcribing
    case verifying
    case inserting
    /// Degraded resilient-Drop recovery: the live stream broke mid-turn but
    /// the audio was retained locally and is being batch-transcribed. A calm
    /// "working" state ("дочитываю…"), NOT an error — only reached on the
    /// `.degraded` path (resilient-delivery flag on).
    case finishing
    /// Total-offline resilient-Drop outcome: batch recovery also failed, so the
    /// captured audio is kept and a manual Retry is offered. A non-alarming
    /// error state; only reached on the `.degraded` path (flag on).
    case deliveryFailed

    var dropInFlight: Bool { self != .idle && self != .deliveryFailed }
}

enum AgentPhase: Equatable {
    case idle
    /// User tapped R-Cmd, the text-input panel is on screen. No request
    /// has been dispatched yet; UI surfaces this with the gradient-ring orb.
    case textInputActive
    case voiceRecording
    case transcribing
    case executing
}

/// The microphone updates only the active orb and the onboarding preview.
/// Views observing AppState should not invalidate on every sample.
@MainActor
final class DictationMeter: ObservableObject {
    @Published fileprivate(set) var levels: [Float] = []
}

/// Track each property separately. The Toolbox reads the full duration, the
/// island reads its formatted timer, and only a mounted meter reads levels.
@Observable @MainActor
final class MeetingRecordingMeter {
    @ObservationIgnored private var blend = EdgeMeetingTint()
    private(set) var tint: Double?

    // A handoff can change the color without changing the peak. In silence
    // repeated ticks must not wake the timer or its paused timeline.
    func updateTint(_ level: MeetingRecorderAudioLevel) {
        blend.update(level)
        if tint != blend.mix { tint = blend.mix }
    }

    fileprivate(set) var levels: [Double] = []
    fileprivate(set) var duration: TimeInterval = 0
    private(set) var elapsed = IslandMeetingRecordingSlot.formattedElapsed(0)

    fileprivate func setDuration(_ value: TimeInterval) {
        guard value != duration else { return }
        let nextSecond = value.rounded(.down) != duration.rounded(.down)
        duration = value
        if nextSecond {
            let next = IslandMeetingRecordingSlot.formattedElapsed(value)
            if elapsed != next { elapsed = next }
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var phase: AppPhase = .idle
    /// True if this take began in an editor inside the island's hover drawer.
    @Published var dropTargetsHoverEditor = false
    /// Fixed, privacy-safe copy for a retained Smart-processing failure.
    @Published var dropDeliveryFailureMessage: String?
    @Published var agentPhase: AgentPhase = .idle
    /// True between replies too, so updates cannot interrupt the microphone.
    @Published var agentLiveActive = false
    /// The Agent voice key is down. The microphone stays on while it works.
    @Published var agentLiveListening = false
    /// Visible translation work (including unsent input) or an active session.
    @Published var translationActive = false
    /// A screenshot selection/editor, including in-flight local OCR and unsaved edits.
    @Published var screenshotActive = false
    /// Hold the existing hover state only until explicit capture has frozen its pixels.
    @Published var screenshotPreparing = false
    /// A Settings shortcut recorder currently owns bare Escape cancellation.
    @Published var hotkeyRecordingActive = false
    /// Inline or floating Tasks visibility or a retained unsent draft.
    @Published var todoActive = false
    /// The current-day calendar and its inline connection/details surfaces.
    @Published var calendarHoverActive = false
    /// Only a permission operation owned by Hover; Settings must not pin Hover.
    @Published var calendarHoverConnectionActive = false
    /// Native calendar permission or browser OAuth in Settings or Calendar.
    @Published var calendarConnectionActive = false

    /// The idle controller dims the Edge light and releases inactive hit
    /// regions. Default to active until the controller is installed.
    @Published private(set) var idleVisibility: IdleVisibility = .active

    /// Setter for `AppDelegate`'s controller→AppState mirror. Kept a method (not
    /// a public setter) so only the wiring layer publishes it.
    func setIdleVisibility(_ visibility: IdleVisibility) {
        guard idleVisibility != visibility else { return }
        idleVisibility = visibility
    }

    let dictationMeter = DictationMeter()
    var audioLevels: [Float] { dictationMeter.levels }
    @Published var hotkeyFlash: Bool = false
    @Published var rightCommandHeld: Bool = false
    @Published var rightOptionHeld: Bool = false
    @Published var toolsExpanded: Bool = false
    @Published var meetingSuggestionActive: Bool = false
    /// A Case Approve prompt is attached under the island (`CaseApprovalController`).
    /// Holds idle-hide off and keeps the hover drawer closed while it is up.
    @Published var caseApprovalActive: Bool = false
    @Published var agentApprovalActive = false

    /// A pinned editor reserves the drawer and its close button across app changes.
    @Published var casePin: IslandCasePin?
    @Published var caseClosePressed = false
    var caseEditorBusy = false
    // The Edge field owns Escape while it is active. Its text stays in the fan.
    @Published var edgeSearchActive = false
    @Published var editEscapeActive = false

    /// The Edge ring and Escape handler share one decision.
    nonisolated static func canCloseAnswerWithEscape(
        phase: AppPhase, screenshot: Bool, approval: Bool, recordingShortcut: Bool, pinned: Bool,
        searchingEdge: Bool, editing: Bool = false
    ) -> Bool {
        !editing && !pinned && !searchingEdge && phase != .recording && !screenshot && !approval && !recordingShortcut
    }

    var canCloseAnswerWithEscape: Bool {
        Self.canCloseAnswerWithEscape(phase: phase, screenshot: screenshotActive,
                                      approval: caseApprovalActive, recordingShortcut: hotkeyRecordingActive,
                                      pinned: casePin != nil, searchingEdge: edgeSearchActive, editing: editEscapeActive)
    }

    func acceptCaseDraft(_ request: CaseKeyDraftPresenter.Request) -> Bool {
        guard !caseEditorBusy, !hotkeyRecordingActive else { return false }
        if let pin = casePin {
            guard pin.pending == nil, pin.projectID == request.projectID else { return false }
            casePin?.pending = .add(request)
        } else {
            casePin = IslandCasePin(projectID: request.projectID, pending: .add(request))
        }
        return true
    }

    func closeCasePin(_ id: UUID) {
        guard casePin?.id == id else { return }
        casePin = nil
    }

    /// Only key use competes with the Agent card for Option shortcuts.
    @Published var caseKeyApprovalActive = false
    /// Passive right-wing feedback. Never owns Escape, hover or the Agent flow.
    @Published var caseDecision: ApprovalFeedback?
    /// A harness connection card is attached under the island: the prompt or
    /// the short confirmation after it. Geometry only (the island's square
    /// bottom edge). The confirmation takes no keys, so nothing that yields
    /// keys to the prompt may depend on this.
    @Published var caseCardAttached: Bool = false
    /// Switch's exception question (or its confirmation) is attached under
    /// the island: the island stays out of idle-hide, keeps its drawer closed
    /// and squares its bottom edge, as for a Case prompt. It takes no Escape.
    // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
    @Published var layoutSwitchCardAttached: Bool = false
    /// Adaptive Dictation's chip is beside Edge. It wakes a dimmed light and
    /// holds back other questions, but never the tools.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    @Published var adaptiveCardAttached: Bool = false
    /// Height of the agent answer card below the island (0 when none); the Case
    /// prompt goes under it so both stay readable.
    @Published var agentAnswerCardHeight: CGFloat = 0
    @Published var meetingSuggestionDeadline: Date?
    /// The result of files put in the island's drop area. Owned by
    /// `MeetingFileImportController`.
    @Published var meetingImportStatus: MeetingImportIslandStatus?
    /// Dropped files are still being decoded: they exist only in this
    /// process, so an automatic restart waits (UpdateController).
    @Published var meetingImportStaging = false

    @Published private(set) var meetingRecordingActive: Bool = false
    @Published private(set) var meetingRecordingPaused: Bool = false
    let meetingMeter = MeetingRecordingMeter()
    var meetingRecordingDuration: TimeInterval { meetingMeter.duration }
    var meetingRecordingLevels: [Double] { meetingMeter.levels }

    /// Active scheduled-update prompt, owned by `UpdateController`. The
    /// Dynamic Island right band (Stage 2 of ROO-186) observes this via
    /// `@ObservedObject` and renders `IslandUpdateAvailablePill` when
    /// non-nil. Set on gentle-reminders discovery, cleared on Update click
    /// (resume) or Skip click (dismiss until process restart). Default is
    /// nil so the UI is no-op for installations without an active discovery.
    @Published var updateAvailable: PendingUpdate?

    /// Display version of an update that JUST applied on the previous launch,
    /// surfaced as a transient "Updated vX.Y" island indicator (variant A —
    /// shown post-relaunch in the new binary, so the one-button auto-install +
    /// relaunch flow is preserved). Set on launch by `JustUpdatedIndicator`
    /// when the persisted install marker matches the running `CFBundleVersion`;
    /// self-clears after ~5 s or on tap. Default nil → no-op indicator.
    /// Distinct from `updateAvailable` (an in-flight Sparkle update): this is a
    /// post-hoc confirmation with no download/skip/dismiss lifecycle.
    @Published var justUpdatedVersion: String?

    /// Held weak — `AppDelegate` owns the controller. Stage 2 click handlers
    /// in `IslandUpdateAvailablePill` will call into this without reaching
    /// back into `AppDelegate`, mirroring `meetingsCoordinator` ownership.
    weak var updateController: UpdateController?

    /// True while the mouse cursor is inside the floating orb area
    /// (orb panel frame, optionally unioned with the keybindings-hint
    /// panel frame). Drives the orb→actions visual swap: both
    /// `FloatingDotPanel` and `KeybindingsHintPanel` subscribe and
    /// fade their normal contents out / fade the action icons in.
    /// Owned at the singleton level because two separate `NSPanel`s
    /// need to react to the same hover signal.
    @Published var orbHovered: Bool = false

    /// A failed installation is distinct from missing permission. Settings
    /// exposes the actionable status and Retry without background alerts.
    @Published var hotkeyRegistrationFailed: Bool = false
    @Published var dropHotkeyStatus: DropHotkeyStatus = .unavailable

    /// Set by a Hover-slot hotkey (⌥N) to expand the Hover drawer WITHOUT a
    /// mouse hover (D4). `IslandView.isHoverExpanded` unions this with the
    /// mouse-hover signal but still gates the result on
    /// `IslandHoverPolicy.allowsExpansion`, so ⌥N never forces the drawer open
    /// during a meeting suggestion / agent flow. Reset to `false` when the
    /// cursor leaves the island (the next mouse-exit collapses it) so it never
    /// stays latched.
    @Published var programmaticHoverExpansion: Bool = false

    /// One-shot request from a Hover-slot hotkey to open a specific inline
    /// sub-panel (for `.inlinePanel` tools). `IslandView` observes this, maps it
    /// onto its private panel-mode state, then the request is cleared. `nil`
    /// means "no pending panel request" (action/navigate tools don't set it).
    /// Bumped through a monotonic token so two consecutive requests for the same
    /// panel still register as distinct events.
    @Published var programmaticHoverPanelRequest: HoverPanelRequest?

    /// One-shot "Drop mode was toggled by its hover-slot hotkey" event.
    /// `IslandView` observes it to sync its local `dropMode` state and to show
    /// the same transient `ON Smart`/`ON Fast` right-band status the tile click
    /// shows. The monotonic `token` makes two consecutive toggles to the same
    /// mode distinct `@Published` events (mirrors `HoverPanelRequest`).
    @Published var dropModeHotkeyToggle: DropModeHotkeyToggle?

    private var dropModeHotkeyToggleToken = 0

    /// Switch retyped a word and changed the layout; the island shows the
    /// layout code for a moment. Each event has its own token.
    @Published var layoutSwitchStatus: LayoutSwitchIslandStatus?

    func publishDropModeHotkeyToggle(_ mode: TranscriptionMode) {
        dropModeHotkeyToggleToken += 1
        dropModeHotkeyToggle = DropModeHotkeyToggle(
            mode: mode,
            token: dropModeHotkeyToggleToken
        )
    }

    /// Singleton-level handle on the Meeting Notes coordinator. Owned
    /// strongly by `AppDelegate`; held here as a weak ref so any caller
    /// (status menu rebuild, hotkey guard introduced in Stage 4) can ask
    /// "is a meeting recording right now?" without reaching back into the
    /// app delegate. Stage 1a wires the property; Stages 2-9 add real
    /// behaviour the rest of the app needs to read.
    weak var meetingsCoordinator: MeetingsCoordinator?

    /// True while Meeting Notes owns or is acquiring the microphone.
    /// Dictation and automatic restarts wait until the recorder is done.
    var isMeetingRecording: Bool {
        meetingsCoordinator?.hasRecordingInProgress ?? false
    }

    /// Push a new normalized [0..1] level. Keeps the buffer bounded.
    /// Also feeds the global `NoiseFloorEstimator` so the orb's voice
    /// gate adapts to the user's ambient room tone.
    func pushAudioLevel(_ level: Float) {
        var next = audioLevels
        if next.count == AudioMeter.bufferSize { next.removeFirst() }
        next.append(level)
        dictationMeter.levels = next
        NoiseFloorEstimator.shared.record(level)
    }

    func clearAudioLevels() {
        if !audioLevels.isEmpty { dictationMeter.levels = [] }
    }

    func updateMeetingRecordingState(
        audioLevel: Double,
        duration: TimeInterval,
        paused: Bool
    ) {
        if !meetingRecordingActive { meetingRecordingActive = true }
        if meetingRecordingPaused != paused { meetingRecordingPaused = paused }
        if paused { meetingMeter.updateTint(.silent) }
        meetingMeter.setDuration(max(0, duration))
        let next = IslandMeetingRecordingSlot.appendingLevel(
            to: meetingRecordingLevels,
            level: paused ? 0 : audioLevel
        )
        if meetingMeter.levels != next { meetingMeter.levels = next }
    }

    func clearMeetingRecordingState() {
        if meetingRecordingActive { meetingRecordingActive = false }
        if meetingRecordingPaused { meetingRecordingPaused = false }
        meetingMeter.updateTint(.silent)
        meetingMeter.setDuration(0)
        if !meetingMeter.levels.isEmpty { meetingMeter.levels = [] }
    }

    /// Production uses `shared`; isolated controllers/tests may inject a
    /// transient state without changing the application's shared interaction.
    init() {}

    func setHotkeyModifierKey(_ key: HotkeyModifierKey, held: Bool) {
        switch key {
        case .rightCommand:
            rightCommandHeld = held
            if held {
                rightOptionHeld = false
            }
        case .rightOption:
            rightOptionHeld = held
            if held {
                rightCommandHeld = false
            }
        }
    }
}

/// Payload of `AppState.dropModeHotkeyToggle`.
struct DropModeHotkeyToggle: Equatable {
    let mode: TranscriptionMode
    let token: Int
}
