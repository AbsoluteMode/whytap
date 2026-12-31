import Combine
import Foundation

/// Presentation state for the island agent surfaces (wing / acting slot /
/// answer panel). Pure derivation from `AppState.agentPhase`,
/// live STT transcript, and `AskResponseStore` — it does NOT own the
/// agent lifecycle (that stays in `AgentController`).
@MainActor
final class IslandAgentFlowStore: ObservableObject {
    enum Wing: Equatable {
        case editHint(HotkeyShortcut, gesture: HotkeyGesture)
        case hidden
        case recording(transcript: String)
        case composing
        case acting
        case actionCompleted
        /// Close controls ([Esc] [✕]) shown in the right wing while the answer
        /// panel is up. The wing is otherwise empty in that phase, so the
        /// dismiss affordance lives there instead of over the centred card.
        case answerControls
        /// Transient STT failure notice; auto-collapses to idle.
        case failed(message: String)
        /// Persistent total-offline Drop-delivery failure (Task 7,
        /// `AppPhase.deliveryFailed`). Unlike `.failed` this does NOT
        /// auto-collapse: the captured audio is retained and the wing offers a
        /// manual Retry and explicit Close. A fresh Drop press also abandons the
        /// failed take and starts a new turn (`.discardFailedTakeAndStart`),
        /// driving the phase off `.deliveryFailed` and clearing the wing; a
        /// successful Retry clears it the same way. So it is never a roach-motel.
        case deliveryFailed(message: String)
    }

    // A verified repeat is only a fallback on the idle surface. Keeping
    // it separate lets recording, answers and transient notices take priority.
    @Published private var editHint: Wing?
    @Published private var editHintSuppressed = false
    private(set) var wing: Wing {
        get {
            guard flowWing == .hidden, dropPhase == .idle, !editHintSuppressed else { return flowWing }
            return editHint ?? .hidden
        }
        set { flowWing = newValue }
    }

    func bindDropEditHint(session: DropEditSession, hotkeys: HotkeyPreferences) {
        session.$offersEdit
            .combineLatest(hotkeys.$dropVoiceShortcut, hotkeys.$dropVoiceGesture)
            .map { available, shortcut, gesture -> Wing? in
                guard available else { return nil }
                let resolved = HotkeyConfiguration.normalizedDropGesture(shortcut: shortcut, gesture: gesture)
                return .editHint(shortcut, gesture: resolved)
            }
            .removeDuplicates()
            .sink { [weak self] in self?.editHint = $0 }
            .store(in: &cancellables)
    }

    func setEditHintSuppressed(_ suppressed: Bool) {
        if editHintSuppressed != suppressed { editHintSuppressed = suppressed }
    }

    @Published private var flowWing: Wing = .hidden {
        didSet {
            if case .recording(let text) = flowWing, !text.isEmpty { return }
            if recordingTextWidth > 0 { recordingTextWidth = 0 }
        }
    }
    @Published private var recordingTextWidth: CGFloat = 0
    @Published private(set) var answerPanelVisible = false
    /// True only while the `.acting` wing belongs to an AGENT execution
    /// (`phase != .idle`), never a Drop's `.finishing`/`.verifying`
    /// `.acting` (those run with the agent `phase == .idle`). Drop and agent
    /// share one wing, so consumers that care about ownership must not key off
    /// `wing == .acting` alone.
    @Published private(set) var agentActing = false
    @Published private(set) var activityLabel: String = ""
    private(set) var recordingProviderBrand: TranscriptionProviderBrand?

    /// The submitted query text shown in the answer panel's query row.
    @Published private(set) var queryText: String = ""

    /// Live text being typed into the composer, mirrored from
    /// `IslandAgentComposerPanel` on each keystroke. Drives the composing
    /// capsule's width (`IslandAgentWingView.composingFaceWidth`) so the black
    /// surface and the composer field grow together with what is typed. Empty
    /// whenever the composer is closed.
    @Published private(set) var composingText: String = ""

    /// True while the on-screen surface (composer OR voice) belongs to the
    /// Google-search gesture (R-Option) rather than the agent (R-Command).
    /// Drives the composer placeholder (Task 6) and the orb palette (Task 7).
    /// Reset whenever the wing hides / the flow resets.
    @Published private(set) var activeSourceIsGoogle = false

    // Set by the Google gesture wiring (Task 8). The Google flow flips this
    // AFTER the `.voiceRecording`/`.textInputActive` phase change (so the agent
    // composer leak-guard in `agentPhaseChanged` cannot clear it first), and
    // never fires `recompute()` itself. Re-running `recompute()` here lets the
    // breathing provider logo re-resolve to the Google brand once the flag is
    // set — mirroring how the orb (which reads this `@Published` flag live)
    // re-renders Google colours on the same signal.
    func setActiveSourceIsGoogle(_ isGoogle: Bool) {
        activeSourceIsGoogle = isGoogle
        recompute()
    }

    /// Paste has no visible wing, but keeps priority until delivery finishes
    /// so hover and idle hints cannot interrupt the take.
    var isActive: Bool { wing != .hidden || answerPanelVisible || dropPhase == .inserting }

    /// Keep the original drawer editor mounted through recording, cleanup
    /// and insertion. An answer, agent turn or parked failure still owns the island.
    func blocksHoverDrawer(dropTargetsDrawer: Bool) -> Bool {
        if case .editHint = wing { return false }
        if dropTargetsDrawer, phase == .idle, !answerPanelVisible {
            switch (dropPhase, wing) {
            case (.recording, .recording), (.transcribing, .recording),
                 (.verifying, .acting), (.finishing, .acting), (.inserting, .hidden):
                return false
            default: break
            }
        }
        return isActive
    }

    /// Shared by the visible surface and AppKit's pointer routing.
    var wingFaceWidth: CGFloat {
        switch wing {
        case .editHint(let shortcut, let gesture):
            return DropEditHint(shortcut: shortcut, gesture: gesture).width
        case .hidden: return 0
        case .recording:
            return IslandAgentWingView.recordingFaceWidth(
                textWidth: recordingTextWidth,
                providerMarkVisible: recordingProviderBrand != nil
            )
        case .composing: return IslandAgentWingView.composingFaceWidth(text: composingText)
        case .acting:
            return IslandAgentWingView.actingFaceWidth(
                label: activityLabel,
                providerMarkVisible: recordingProviderBrand != nil
            )
        case .answerControls: return IslandFrameLayout.agentWingAnswerControlsWidth
        case .actionCompleted: return IslandFrameLayout.agentWingInCapsuleWidth
        case .failed: return IslandFrameLayout.agentWingFailedWidth
        case .deliveryFailed(let message): return IslandDeliveryFailureView.faceWidth(message: message)
        }
    }

    /// The ticker reports revealed text, including the fraction of the next
    /// glyph. Keep the high-water width for this take so revisions cannot
    /// shrink the shell. Do not publish once the visible width stops changing.
    func recordingTextWidthChanged(_ width: CGFloat, transcript: String) {
        guard case .recording(let current) = wing, current == transcript, !current.isEmpty,
              width.isFinite, width > 0 else { return }
        let next = min(IslandFrameLayout.agentWingRecordingWidth, width.rounded(.up))
        guard IslandAgentWingView.recordingFaceWidth(
            textWidth: next,
            providerMarkVisible: recordingProviderBrand != nil
        ) > wingFaceWidth else { return }
        recordingTextWidth = next
    }

    /// The response store the island views render from. Exposed read-only
    /// for view construction; the store itself stays private.
    var responseStoreForViews: AskResponseStore { responseStore }

    private let responseStore: AskResponseStore
    private let dropProviderBrand: @MainActor () -> TranscriptionProviderBrand?
    private let dropCleanupBrand: @MainActor () -> TranscriptionProviderBrand?
    /// Model-author mark for the native agent (legacy CLI mark otherwise), shown in the
    /// breathing provider logo during AGENT voice (Right Cmd hold). Injected so
    /// tests can supply a fake active provider; the default reads the shared
    /// `AgentProviderStore`. Returns nil when no CLI is connected.
    private let agentProviderBrand: @MainActor () -> TranscriptionProviderBrand?
    private var phase: AgentPhase = .idle
    private var transcript: String = ""

    /// Drop flow (hold-Space dictation) phase + live transcript. The island
    /// wing mirrors the agent's recording→thinking arc for drop too, but only
    /// while the agent flow itself is idle — agent surfaces take priority.
    /// Drop writes `AppState.phase`; the agent writes `AppState.agentPhase`,
    /// so the two never contend for the wing.
    private var dropPhase: AppPhase = .idle
    private var dropDeliveryFailureMessage: String?
    private var dropTranscript: String = ""
    /// The key is released and the take waits for the model on this Mac.
    /// Cleared by the next phase change.
    private var dropModelPreparing = false

    /// Keep the live take and its provider visible alongside an Agent answer.
    struct DropFace {
        let wing: Wing
        var label = ""
        var provider: TranscriptionProviderBrand?
    }

    private(set) var dropFace = DropFace(wing: .hidden)

    private func makeDropFace() -> DropFace {
        switch dropPhase {
        case .transcribing where dropModelPreparing:
            return DropFace(wing: .acting, label: Self.preparingLocalModelLabel)
        case .recording, .transcribing:
            return DropFace(wing: .recording(transcript: dropTranscript), provider: dropProviderBrand())
        case .verifying:
            return DropFace(wing: .acting, label: AgentActivityCategorizer.label(toolLabel: nil, status: .thinking),
                            provider: dropCleanupBrand())
        case .finishing:
            return DropFace(wing: .acting, label: Self.finishingLabel)
        case .deliveryFailed:
            return DropFace(wing: .deliveryFailed(message: dropDeliveryFailureMessage ?? Self.deliveryFailedMessage))
        case .inserting, .idle:
            return DropFace(wing: .hidden)
        }
    }

    // The Edge light carries the passive shortcut. It must not also open
    // the agent window or leave an invisible wing over the editor.
    var editHintState: DropEditDiagnostics.Edge? {
        guard editHint != nil else { return nil }
        if dropPhase != .idle { return .drop }
        if flowWing != .hidden { return .otherWing }
        return editHintSuppressed ? .suppressed : .requested
    }

    var edgeEditHint: EdgeEditHint? {
        guard case let .editHint(shortcut, gesture) = wing else { return nil }
        return EdgeEditHint(shortcut: shortcut, gesture: gesture)
    }

    var showsAgentSurface: Bool {
        // Keep the flow's own priority even during an invisible delivery.
        // Only the passive Edge legend is exempt from that priority.
        if case .editHint = wing { return answerPanelVisible }
        return isActive
    }

    /// The retry buttons must stay hittable even with an answer on screen.
    var visibleWing: Wing {
        if case .editHint = wing { return .hidden }
        if answerPanelVisible && dropPhase == .deliveryFailed { return dropFace.wing }
        return wing
    }

    /// Both decisions and action completion use the result slot once work
    /// stops. A pending question or an ordinary answer still needs controls.
    var showsPassiveResult: Bool {
        guard phase == .idle, dropPhase == .idle else { return false }
        switch wing {
        case .actionCompleted: return true
        case .answerControls: return responseStore.approvalFeedback != nil
        default: return false
        }
    }

    var visibleWingWidth: CGFloat {
        if showsPassiveResult { return IslandFrameLayout.agentWingInCapsuleWidth }
        switch visibleWing {
        case .hidden: return 0
        case .deliveryFailed(let message): return IslandDeliveryFailureView.faceWidth(message: message)
        default: return wingFaceWidth
        }
    }

    private var cancellables: Set<AnyCancellable> = []

    init(
        responseStore: AskResponseStore,
        dropState: AppState? = nil,
        dropProviderBrand: @escaping @MainActor () -> TranscriptionProviderBrand? = {
            TranscriptionProviderBrand.currentDrop()
        },
        dropCleanupBrand: @escaping @MainActor () -> TranscriptionProviderBrand? = {
            TranscriptionProviderBrand.currentDropCleanup()
        },
        agentProviderBrand: @escaping @MainActor () -> TranscriptionProviderBrand? = {
            AgentProviderStore.shared.activeProvider.map {
                TranscriptionProviderBrand.agent($0, route: AIRoutingStore.shared.route(for: .agent))
            }
        }
    ) {
        self.responseStore = responseStore
        self.dropProviderBrand = dropProviderBrand
        self.dropCleanupBrand = dropCleanupBrand
        self.agentProviderBrand = agentProviderBrand
        responseStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFromResponseStore() }
            .store(in: &cancellables)
        // Mirror the live drop phase so the island shows the dictation
        // listening frame + a Smart post-process "thinking…" slot — the same
        // wing surfaces the agent voice flow uses.
        //
        // WHY DispatchQueue.main (NOT RunLoop.main): the accessory app is
        // backgrounded right after a Drop paste (focus moves to the target
        // app). RunLoop.main only delivers Combine values while the main
        // RunLoop runs in `.default` mode, so a backgrounded app never receives
        // the trailing `.idle` — the island stays stuck on "thinking…" after a
        // short phrase (reproduced only on prod / in the background, never in a
        // foreground dev session or a unit test where the RunLoop is active).
        // DispatchQueue.main delivers regardless of activation.
        // WHY: docs/decisions/2026-06-16-island-drop-thinking-stuck.md
        let state = dropState ?? AppState.shared
        state.$phase
            .combineLatest(state.$dropDeliveryFailureMessage)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase, message in
                self?.dropPhaseChanged(phase, failureMessage: message)
            }
            .store(in: &cancellables)
    }

    func agentPhaseChanged(_ newPhase: AgentPhase) {
        if case .failed = wing, newPhase != .idle {
            // Starting a new cycle dismisses the transient failure notice
            // early; a trailing `.idle` (e.g. the tail of the cancel path)
            // must not — the notice owns its ~2s on screen.
            wing = .hidden
        }
        if newPhase != .textInputActive {
            // Composer closed (or never open) — collapse the capsule back to its
            // placeholder floor so the next compose opens snug.
            composingText = ""
        }
        if newPhase == .voiceRecording || newPhase == .textInputActive {
            transcript = ""
            // A fresh recording / composing phase begins a NEW turn — the
            // prior turn's answer panel must close so the input/recording wing
            // can take over. The orb-era controller force-closed the response
            // panel here; with the panel gone the flow store owns the reset.
            // (The normal lifecycle also clears this via the `.idle` tail, but
            // interrupting an in-flight turn with a new gesture never passes
            // through idle.)
            answerPanelVisible = false
            queryText = ""
            // Agent-composer / agent-voice leak-guard: clear a prior Google
            // turn's source flag at the START of every new agent turn. The
            // Google gesture re-sets the flag AFTER this phase change (see
            // `AppDelegate.makeGoogleCallbacks`), so a Google turn keeps it; a
            // plain agent turn never sets it again and stays the agent palette.
            // This reset lived in `recompute()`'s `.voiceRecording`/
            // `.textInputActive` branches, but `recompute()` runs repeatedly
            // (response-store refreshes, the Google-flag setter) and must NOT
            // clobber a flag the Google flow just set — so it moved here, where
            // it fires once per turn.
            activeSourceIsGoogle = false
        }
        if newPhase == .idle {
            transcript = ""
            // A turn that finished with answer content (success or a
            // dispatched-turn error) drives the controller to `.idle`, but its
            // result must stay on screen until the next turn or an explicit
            // dismiss — matching the orb-era panel, which stayed open after
            // `done`. Only force the panel closed when there is nothing left to
            // show (e.g. cancel/silence paths reset the store before idle).
            if !hasAnswerContent && responseStore.displayedPermission == nil {
                answerPanelVisible = false
                queryText = ""
            }
        }
        phase = newPhase
        recompute()
    }

    func transcriptUpdated(_ text: String) {
        // Same transient-blank latch as the drop wing (display-only — the agent
        // query uses the session's resolved result). Non-empty always shown so
        // the ticker stays LIVE; do NOT length-gate (it froze the drop wing on
        // long dictations). `transcript` resets to "" at turn start/idle.
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        transcript = text
        recompute()
    }

    /// Live drop (hold-Space) phase changed. Drives the wing through the same
    /// recording→thinking arc as the agent: the listening frame while
    /// `.recording`/`.transcribing` (the latter brackets recording — session
    /// setup + the brief stop moment), then "thinking…" during Smart cleanup.
    /// The wing closes when insertion starts. Wired in production from
    /// `AppState.$phase`; exposed for direct driving in tests.
    func dropPhaseChanged(_ newPhase: AppPhase, failureMessage: String? = nil) {
        dropPhase = newPhase
        dropDeliveryFailureMessage = failureMessage
        dropModelPreparing = false
        if newPhase == .idle {
            dropTranscript = ""
        }
        dropFace = makeDropFace()
        recompute()
    }

    /// The released take waits for the model on this Mac to load: a working
    /// slot with its own label replaces "listening…" until the phase moves on.
    // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
    func dropLocalModelPreparing() {
        guard dropPhase == .transcribing else { return }
        dropModelPreparing = true
        dropFace = makeDropFace()
        recompute()
    }

    /// Live STT partial for the drop recording wing — wired from the drop
    /// streaming session's `onTranscriptUpdate` (the same sink the agent voice
    /// flow uses, inherited via `StreamingSessionRunning`).
    func dropTranscriptUpdated(_ text: String) {
        // Latch through a transient blank partial. ElevenLabs commits a
        // segment on a speech pause and briefly emits "" before the next
        // utterance; without this the wing collapses to "listening…" mid-turn.
        // Everything non-empty is shown so the ticker stays LIVE.
        //
        // NB: do NOT gate by length (a prior attempt used `count > current`).
        // On a long dictation (~20-30s) the provider re-segments and revises
        // the tail, so the snapshot stops strictly growing — a length gate then
        // FREEZES the wing on the peak line while the user keeps talking. The
        // recording face grows with revealed text. Paste uses the resolved result.
        // `.idle` clears the displayed text for the next turn.
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        dropTranscript = text
        dropFace = makeDropFace()
        recompute()
    }

    /// Records the prompt the user just submitted so the answer panel can
    /// echo it in its query row. Cleared when the cycle returns to idle.
    func querySubmitted(_ text: String) {
        queryText = text
    }

    /// Live composer text changed — mirror it so the composing capsule width
    /// tracks what is typed. No `recompute()`: the wing stays `.composing`; only
    /// the derived face width (read off `composingText`) changes, and the
    /// `@Published` mutation already nudges the surfaces + view to re-read it.
    func composingTextChanged(_ text: String) {
        composingText = text
    }

    /// STT failed or produced no speech: show a short notice in the wing,
    /// then auto-collapse. `autoDismissDelay` is injectable for tests.
    func sttFailed(message: String, autoDismissDelay: Duration = .seconds(2)) {
        phase = .idle
        answerPanelVisible = false
        recordingProviderBrand = nil
        wing = .failed(message: message)
        Task { [weak self] in
            try? await Task.sleep(for: autoDismissDelay)
            guard let self, case .failed = self.wing else { return }
            self.activeSourceIsGoogle = false
            self.wing = .hidden
        }
    }

    /// True when the response store carries something the answer panel should
    /// render: streamed text, blocks, or a terminal error message.
    private var hasAnswerContent: Bool {
        !responseStore.streamingText.isEmpty
            || !responseStore.blocks.isEmpty
            || responseStore.errorMessage != nil
    }

    /// Re-reads the response store (also wired to objectWillChange).
    func refreshFromResponseStore() {
        if responseStore.displayedPermission != nil || hasAnswerContent {
            // A terminal event (`done` / `error`) drives the controller
            // to `.idle` synchronously, so the deferred refresh that carries
            // the final content runs with `phase == .idle`; still open the
            // panel then so a completed turn's answer (or error) is visible.
            answerPanelVisible = true
        } else if phase == .idle && answerPanelVisible {
            // An empty terminal reply may have reached idle during feedback.
            answerPanelVisible = false
            queryText = ""
        } else if phase == .executing, responseStore.currentToolLabel != nil {
            // A tool can retract an early preview. Restore the progress wing.
            answerPanelVisible = false
        }
        activityLabel = AgentActivityCategorizer.label(
            toolLabel: responseStore.currentToolLabel,
            status: responseStore.status
        )
        recompute()
    }

    private var completionTask: Task<Void, Never>?

    func showActionCompletion(autoDismissDelay: Duration = .milliseconds(1600)) {
        guard phase == .idle, dropPhase == .idle, responseStore.actionCompleted,
              !hasAnswerContent, responseStore.displayedPermission == nil else { return }
        completionTask?.cancel()
        completionTask = Task { [weak self] in
            do { try await Task.sleep(for: autoDismissDelay) } catch { return }
            self?.completionTask = nil
            self?.recompute()
        }
        recompute()
    }

    private func recompute() {
        if completionTask != nil, phase != .idle || dropPhase != .idle || answerPanelVisible || !responseStore.actionCompleted {
            completionTask?.cancel()
            completionTask = nil
        }
        if case .failed = wing {
            // The transient failure notice is cleared only by its own
            // timer or by an explicit new cycle in `agentPhaseChanged` —
            // background response-store refreshes must not blink it away.
            recordingProviderBrand = nil
            if agentActing { agentActing = false }
            return
        }
        if answerPanelVisible {
            recordingProviderBrand = nil
            // The wing hosts the close controls ([Esc] [✕]) while the answer
            // is up — it would otherwise sit empty next to the centred card.
            wing = .answerControls
            // Escape is already covered by `answerPanelVisible` itself.
            if agentActing { agentActing = false }
            return
        }
        switch phase {
        case .voiceRecording:
            // Breathing provider logo resolves by recording SOURCE: Google
            // search (R-Option hold) shows the Google mark; otherwise the
            // native agent's selected model author (R-Cmd hold). The Google
            // flag is set AFTER the phase change and re-runs `recompute()` via
            // `setActiveSourceIsGoogle`, so this branch re-resolves to `.google`
            // once the flag flips. `agentProviderBrand()` is nil when no agent is connected.
            recordingProviderBrand = activeSourceIsGoogle
                ? TranscriptionProviderBrand.google
                : agentProviderBrand()
            wing = .recording(transcript: transcript)
        case .textInputActive:
            recordingProviderBrand = nil
            wing = .composing
        case .transcribing, .executing:
            recordingProviderBrand = nil
            wing = .acting
        case .idle:
            switch dropPhase {
            case .recording, .transcribing, .finishing, .verifying, .inserting, .deliveryFailed:
                recordingProviderBrand = dropFace.provider
                if dropFace.wing == .acting || dropPhase == .inserting { activityLabel = dropFace.label }
                wing = dropFace.wing
            case .idle:
                recordingProviderBrand = nil
                activeSourceIsGoogle = false
                wing = completionTask == nil ? .hidden : .actionCompleted
            }
        }
        // Ownership marker: ONLY an agent execution `.acting` (agent phase
        // still live). A Drop's `.acting` runs with `phase == .idle`, so this
        // stays false for Drop. Guard the assignment so an unchanged value
        // emits no extra `objectWillChange` — keeps the wing+brand publication
        // atomic.
        let nextAgentActing = (wing == .acting && phase != .idle)
        if agentActing != nextAgentActing { agentActing = nextAgentActing }
    }

    /// Working-state label shown in the `.acting` slot while a degraded Drop is
    /// being batch-recovered (`AppPhase.finishing`).
    static let finishingLabel = "finishing…"

    /// Working-state label while a released take waits for the model on this
    /// Mac to load.
    static let preparingLocalModelLabel = "preparing local model…"

    /// Non-alarming copy for the persistent total-offline Drop-delivery failure
    /// wing (`AppPhase.deliveryFailed`). The Retry affordance sits beside it.
    static let deliveryFailedMessage = "Couldn't deliver — offline"
}
