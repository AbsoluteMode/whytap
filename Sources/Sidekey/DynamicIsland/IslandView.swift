import AppKit
import Combine
import SwiftUI

/// Derived state shown by the Dynamic Island. Computed from
/// `AppState.phase` (drop flow) and `AppState.agentPhase` (agent flow)
/// via `IslandState.from(phase:agentPhase:)`. The island is a pure
/// view-of-state — no demo cycler, no interactive cycle.
///
/// Cases match the visual vocabulary the orb already speaks:
/// - `.idle` — silent ring
/// - `.listening` — active blob (voice flavour: drop or agent)
/// - `.thinking` — processing composition (drop or agent flavour)
/// - `.textInput` — agent gradient ring (text panel open, no request yet)
enum IslandState: Equatable {
    case idle
    case listening
    case thinking
    case textInput

    /// Pure mapping function. Drop flow has priority when both flows are
    /// somehow active simultaneously (shouldn't happen — the hotkey
    /// monitors suppress each other — but defensively we prefer the
    /// drop flow because it owns the primary user-facing surface).
    static func from(phase: AppPhase, agentPhase: AgentPhase, listening: Bool = false) -> IslandState {
        // Drop flow first — wins on contention.
        switch phase {
        case .recording:
            return .listening
        case .transcribing, .verifying, .inserting, .finishing:
            // `.finishing` is degraded batch recovery in flight (Task 7) — a
            // calm working state, same orb as the other processing phases.
            return .thinking
        case .deliveryFailed:
            // Total-offline terminal (Task 7): the orb rests; the Dynamic Island
            // wing carries the non-alarming failure + Retry.
            return .idle
        case .idle:
            break
        }

        // Agent execution and completion can both occur during one hold.
        if listening { return .listening }
        switch agentPhase {
        case .idle:
            return .idle
        case .voiceRecording:
            return .listening
        case .transcribing, .executing:
            return .thinking
        case .textInputActive:
            return .textInput
        }
    }

    /// Maps an `IslandState` + the originating flow to a `VoiceOrbMode`.
    /// The flow is needed because `.listening` / `.thinking` have two
    /// flavours: drop (white-on-dark / black-on-light blobs) vs agent
    /// (pink-violet blobs). We re-read `phase` / `agentPhase` rather
    /// than carrying a "which flow" tag on the state itself — keeps
    /// `IslandState` flat and the mapping side-effect-free.
    ///
    /// `activeSourceIsGoogle` is true when the R-Option Google gesture is
    /// driving the agent phase. Google phases resolve to their own orb
    /// modes (`.googleVoice` / `.googleTextInputActive`) so the orb glows
    /// Google colors instead of the default pink-violet agent palette.
    func orbMode(
        phase: AppPhase,
        agentPhase: AgentPhase,
        activeSourceIsGoogle: Bool = false,
        listening: Bool = false
    ) -> VoiceOrbMode {
        // Google branch: intercept agent phases before the generic mapping.
        // Safe to run before the `.listening` drop-vs-agent split: Drop (hold
        // Space) and the Google gesture (R-Option) are mutually exclusive at
        // the flow-store level (one gesture machine at a time), so
        // `activeSourceIsGoogle` is never true during a live drop and this can
        // never mask the `phase == .recording -> .dropVoice` outcome.
        if activeSourceIsGoogle {
            switch agentPhase {
            case .voiceRecording:
                return .googleVoice
            case .textInputActive:
                return .googleTextInputActive
            default:
                break
            }
        }

        switch self {
        case .idle:
            return .idle
        case .textInput:
            return .agentTextInputActive
        case .listening:
            // Drop flow wins (matches `from(...)`'s priority).
            if phase == .recording {
                return .dropVoice
            }
            return .agentVoice
        case .thinking:
            switch phase {
            case .transcribing, .verifying, .inserting, .finishing:
                // `.finishing` reaches here as a drop-flow working state (Task 7).
                return .dropProcessing
            case .idle, .recording, .deliveryFailed:
                // `.deliveryFailed` never maps to `.thinking` (it resolves to
                // `.idle` in `from(...)`); listed for exhaustiveness.
                // The Agent can work while the user still holds the key.
                return listening ? .agentVoice : .agentProcessing
            }
        }
    }
}

/// Edge commands, status and answer surfaces. The separate fan owns the
/// light, search, tool list, live input and meeting controls.
struct IslandView: View {

    let compactHeight: CGFloat

    /// Compact pill width on this screen.
    let compactWidth: CGFloat

    let edge: EdgeAnchor
    let onEdgeChange: (EdgePresentation) -> Void
    let previewContext: () -> EdgePreviewContext?

    /// Production action closures fired when the trigger orbs are
    /// clicked. Defaults to `.noOp` so previews and tests render
    /// without dragging in `AppDelegate`.
    let actions: IslandActions

    /// Called whenever the hover-expanded lower panel opens/closes so
    /// `IslandPanel` can widen the hit-test rect to include it.
    let onHoverChange: (Bool) -> Void

    /// Called while the language picker is open. The panel normally
    /// stays non-key so clicks do not steal focus; the search field is
    /// the one hover state that needs keyboard input.
    let onKeyboardFocusRequest: (Bool) -> Void
    let onHistoryFocusRequest: () -> Void
    @ObservedObject private var hoverHitBridge: IslandHoverHitBridge

    /// Reports the hover band height for the current panel mode so
    /// `IslandPanel` can grow its hit-test band when a tall inline panel
    /// (History) is on screen — and shrink it back on `.controls`.
    let onHoverPanelBandHeightChange: (CGFloat) -> Void

    /// Reports the rendered answer card height so `IslandPanel` can size the
    /// answer hit-zone to the visible card (not a fixed reservation that would
    /// eat clicks for windows under the island below a short answer).
    let onAgentAnswerHeightChange: (CGFloat) -> Void

    /// Presentation state for the agent surfaces (wing + answer panel).
    /// Derived from `AgentController` by the routing task; here it just
    /// drives the wing slot / answer column and the agent-aware priority
    /// gating.
    @ObservedObject private var agentFlow: IslandAgentFlowStore

    /// Selection chip state for the answer panel's useful-links block.
    @ObservedObject private var agentLinksSelection: UsefulLinksSelectionState

    /// Submits the composing wing's text as an agent prompt. Wired to
    /// `AgentController` by the routing task; defaults to a no-op so
    /// previews / tests render without it.
    /// Cancels the active agent flow (Esc in the composing wing, the
    /// answer panel's dismiss button). Wired by the routing task.
    let cancelAgentFlow: () -> Void

    /// Reports composing-field focus changes outward so `IslandPanel` can
    /// flip `agentKeyboardEnabled` (same route as `onKeyboardFocusRequest`
    /// for the language picker).
    let onAgentKeyboardFocusChange: (Bool) -> Void

    @MainActor
    init(
        compactHeight: CGFloat = IslandFrameLayout.defaultCompactHeight,
        compactWidth: CGFloat = IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth,
        edge: EdgeAnchor = .defaultPosition,
        onEdgeChange: @escaping (EdgePresentation) -> Void = { _ in },
        previewContext: @escaping () -> EdgePreviewContext? = { nil },
        appState: AppState? = nil,
        onHoverChange: @escaping (Bool) -> Void = { _ in },
        onKeyboardFocusRequest: @escaping (Bool) -> Void = { _ in },
        onHistoryFocusRequest: (() -> Void)? = nil,
        hoverHitBridge: IslandHoverHitBridge? = nil,
        onHoverPanelBandHeightChange: @escaping (CGFloat) -> Void = { _ in },
        onAgentAnswerHeightChange: @escaping (CGFloat) -> Void = { _ in },
        actions: IslandActions? = nil,
        agentFlow: IslandAgentFlowStore? = nil,
        agentLinksSelection: UsefulLinksSelectionState? = nil,
        cancelAgentFlow: @escaping () -> Void = {},
        onAgentKeyboardFocusChange: @escaping (Bool) -> Void = { _ in },
        displayPreferences: DisplayPreferences? = nil,
        hoverLayout: HoverLayoutStore? = nil,
        caseModel: CaseViewModel? = nil,
        vocabulary: (() -> VocabularyCache)? = nil
    ) {
        let resolvedActions = actions ?? .noOp
        self.compactHeight = compactHeight
        self.compactWidth = compactWidth
        self.edge = edge
        self.onEdgeChange = onEdgeChange
        self.previewContext = previewContext
        self.actions = resolvedActions
        self.onHoverChange = onHoverChange
        self.onKeyboardFocusRequest = onKeyboardFocusRequest
        self.onHistoryFocusRequest = onHistoryFocusRequest ?? { onKeyboardFocusRequest(true) }
        self._hoverHitBridge = ObservedObject(wrappedValue: hoverHitBridge ?? IslandHoverHitBridge())
        self.onHoverPanelBandHeightChange = onHoverPanelBandHeightChange
        self.onAgentAnswerHeightChange = onAgentAnswerHeightChange
        self.cancelAgentFlow = cancelAgentFlow
        self.onAgentKeyboardFocusChange = onAgentKeyboardFocusChange
        self._agentFlow = ObservedObject(
            wrappedValue: agentFlow ?? IslandAgentFlowStore(responseStore: AskResponseStore())
        )
        self._agentLinksSelection = ObservedObject(
            wrappedValue: agentLinksSelection ?? UsefulLinksSelectionState()
        )
        self._appState = ObservedObject(wrappedValue: appState ?? .shared)
        self._hoverStore = ObservedObject(wrappedValue: hoverLayout ?? .shared)
        self._displayPreferences = ObservedObject(wrappedValue: displayPreferences ?? .shared)
        self._dropMode = State(initialValue: resolvedActions.currentDropMode())
        self._selectedLanguage = State(initialValue: resolvedActions.currentLanguage())
        self._targetLanguage = State(initialValue: resolvedActions.currentTargetLanguage())
        let vocabularyStore = vocabulary?() ?? resolvedActions.vocabulary()
        self._vocabularyViewModel = StateObject(
            wrappedValue: IslandVocabularyViewModel(vocabulary: vocabularyStore)
        )
        self._fillerViewModel = StateObject(
            wrappedValue: IslandFillerViewModel()
        )
        self._caseViewModel = StateObject(
            wrappedValue: caseModel ?? CaseViewModel(service: .shared)
        )
    }

    @ObservedObject private var appState: AppState
    @ObservedObject private var hoverStore: HoverLayoutStore
    @ObservedObject private var displayPreferences: DisplayPreferences
    /// Hover over the compact pill rectangle (top portion of the host frame).
    /// Tracks the cursor inside `compactWidth × compactHeight` only — the
    /// area below the pill no longer participates in expansion gating.
    @State private var pillHovering = false
    /// Hover over the rendered hover panel (Row-1 + Row-2 tile grid). Only
    /// meaningful once expansion has already happened; lets the cursor
    /// travel from the pill down into the panel without dismissing.
    @State private var panelHovering = false
    /// Gated mouse-hover state (the latch `isHovering` reflects). Resolved by
    /// `IslandHoverGate` from `pillHovering` / `panelHovering` and its own
    /// prior value: the OPEN edge requires the visible pill, the STAY-open edge
    /// honours either region. Keeping the prior value here is what lets the gate
    /// distinguish "opening" from "staying open" so the drawer's fading hover
    /// band can never re-trigger an open before the cursor reaches the pill
    /// (ROO-259 bug B).
    @State private var mouseExpanded = false
    @State private var dropMode: TranscriptionMode
    @State private var dropModeStatus: TranscriptionMode?
    @State private var dropModeStatusGeneration = 0
    @State private var layoutStatusGeneration = 0
    /// Switch changed the layout: its code shows in the same right-band slot.
    // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
    @State private var layoutSwitchStatus: LayoutSwitchIslandStatus?
    @State private var expiredLayoutToken: Int?
    @State private var expiredDropGeneration: Int?
    @State private var hoverPanelMode: IslandHoverPanelMode = .controls
    @State private var savedDropRequest: HoverPanelRequest?
    @State private var measuredEdgeContent: EdgeContentHeight?
    @State private var edgeDrawerSession = 0
    @ObservedObject private var translationRing = EdgeTranslationRing.shared
    @State private var edgeLaunch: HoverTool?
    @State private var edgeLaunchGeneration = 0
    /// The drawer was opened by an explicit request (Settings -> Features
    /// Open/Edit, a tool's hotkey, a whytap link) while the eye hides hover.
    /// Until it closes, the pointer and keyboard keep it as usual.
    /// WHY: .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md
    @State private var explicitlyOpened = false
    /// A brightness-key glance: the strip shows without keyboard focus and closes sooner.
    @State private var hoverPanelGlance = false
    /// The pointer can end a glance without changing how Display was opened.
    @State private var brightnessOpenedByKey = false
    // NSTextView can hide the cursor during typing and end SwiftUI hover tracking.
    // Hold Vocab open until its actual responder/window focus ends.
    @State private var hoverVocabularyFocused = false
    /// Invalidation token for the programmatic-expansion auto-collapse timer:
    /// each change to `programmaticHoverExpansion` AND each ⌥N panel request
    /// bumps it (`armProgrammaticExpansionCollapse`), so a stale deferred
    /// collapse (from an earlier ⌥N) can't fire against a newer expansion —
    /// a repeat press extends the window instead of inheriting the old timer.
    @State private var programmaticExpansionCollapseGeneration = 0
    @State private var selectedLanguage: AppLanguage?
    /// The fan owns search and tools. The command host has no hit area
    /// until a specific command has been chosen.
    static func hoverPanelHeight(
        for mode: IslandHoverPanelMode,
        pinnedCaseHeight: CGFloat? = nil,
        measured: EdgeContentHeight? = nil
    ) -> CGFloat {
        guard mode != .controls else { return 0 }
        let base: CGFloat
        switch mode {
        case .tasks: base = TodoHoverView.contentHeight
        case .calendar: base = CalendarHoverView.contentHeight
        case .caseVault: base = pinnedCaseHeight ?? IslandCaseVaultStyle.panelHeight
        default: base = 0 // Other commands provide their own fixed or measured height.
        }
        return IslandDropModeControl.detachedPanelGap + mode.edgeHeight(base: base, measured: measured)
    }

    private var activeHoverPanelHeight: CGFloat {
        Self.hoverPanelHeight(for: hoverPanelMode, pinnedCaseHeight: appState.casePin?.panelHeight,
                              measured: measuredEdgeContent)
    }

    private var hoverDrawerHeight: CGFloat {
        max(0, activeHoverPanelHeight - IslandDropModeControl.detachedPanelGap)
    }

    /// Coordinate space the History rows report their frames in; the
    /// preview bubble overlay is anchored in the same space.
    static let hoverZoneSpace = HistoryHoverView.hoverZoneSpaceName

    /// Hovered History row whose content earned a preview bubble.
    @State private var historyPreviewAnchor: HistoryHoverPreviewAnchor?
    @ObservedObject private var todoPreview = TodoHoverPreviewState.shared
    @ObservedObject private var calendarPreview = CalendarEventPreviewState.shared
    @State private var calendarPreviewHeight: CGFloat = 0
    @State private var targetLanguage: AppLanguage?
    @StateObject private var vocabularyViewModel: IslandVocabularyViewModel
    @StateObject private var fillerViewModel: IslandFillerViewModel
    @StateObject private var caseViewModel: CaseViewModel

    /// Combined hover state — `true` whenever the cursor is over either the
    /// compact pill OR (once already expanded) the hover panel below it.
    /// Used everywhere the old single `isHovering` flag was consulted so
    /// the rest of the view tree (background and hover callbacks)
    /// still sees a single "is the island lit up" boolean.
    ///
    /// Reads the `mouseExpanded` latch rather than `pillHovering ||
    /// panelHovering` directly: the latch is gated by `IslandHoverGate` so the
    /// drawer's lingering hover band cannot re-open a closed drawer during its
    /// fade-out (ROO-259 bug B). `recomputeMouseExpanded()` keeps the latch in
    /// sync on every raw-hover change.
    private var isHovering: Bool { mouseExpanded }

    /// Re-resolve the `mouseExpanded` latch from the raw `.onHover` signals via
    /// `IslandHoverGate`. Called whenever `pillHovering` / `panelHovering`
    /// change. The gate consults the latch's PRIOR value, so the open vs
    /// stay-open distinction is preserved.
    private func recomputeMouseExpanded() {
        let next = Self.mouseHoldsDrawer(
            pillHovering: pillHovering,
            panelHovering: panelHovering,
            wasExpanded: mouseExpanded,
            glance: hoverPanelGlance,
            // A tool lifted for reordering holds the drawer, even when the
            // pointer passes outside it mid-drag.
            interactionHeld: holdsHoverMenu || hoverHitBridge.holdsDrawer,
            screenshotPreparing: appState.screenshotPreparing
        )
        if mouseExpanded != next {
            mouseExpanded = next
        }
    }

    /// How long a programmatic (⌥N) Hover expansion stays open with no mouse
    /// hover before auto-collapsing. Long enough to read the surfaced panel,
    /// short enough that a keyboard-opened drawer never feels stuck.
    private static let programmaticExpansionTimeout: TimeInterval = 4
    /// A brightness key shows the strip for a glance only.
    private static let brightnessGlanceTimeout: TimeInterval = 2

    static func programmaticCollapseDelay(glance: Bool) -> TimeInterval {
        glance ? brightnessGlanceTimeout : programmaticExpansionTimeout
    }

    /// A glance leaves the keyboard with the user's app.
    static func panelWantsKeyboardFocus(_ mode: IslandHoverPanelMode, searchFocused: Bool, glance: Bool) -> Bool {
        searchFocused || (mode.needsKeyboardFocus && !glance)
    }

    /// A brightness key replaces the tools or the strip itself, never another panel under the
    /// pointer or text being typed.
    static func brightnessGlanceMayOpen(
        over mode: IslandHoverPanelMode, hovering: Bool, searchFocused: Bool, vocabularyFocused: Bool = false
    ) -> Bool {
        !searchFocused && !vocabularyFocused && (!hovering || mode == .controls || mode == .brightness)
    }

    /// A brightness key's strip opens "as from its tile" (keyboard on the slider, no
    /// timer) only over a drawer the pointer already holds open. With the eye on the
    /// pointer may rest on the pill with no drawer shown: that is still a glance, or
    /// the key would take the keyboard from the user's app and leave the strip open.
    // WHY: .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md
    static func brightnessKeyShowsGlance(isGlance: Bool, hovering: Bool, drawerWasShown: Bool) -> Bool {
        isGlance && !(hovering && drawerWasShown)
    }

    /// The held zone goes once the pointer is over the drawer's final frame. While the
    /// drawer shrinks, its animated frame still covers the held zone, and releasing there
    /// closed the drawer under a pointer still moving up to the strip.
    static func releasesHeldHoverZone(pointerY: CGFloat, drawerHeight: CGFloat) -> Bool {
        (0...max(0, drawerHeight)).contains(pointerY)
    }

    /// A glance opened without the pointer crossing the pill, so reaching its strip from below
    /// counts as entering the drawer rather than as the drawer's fading band.
    static func mouseHoldsDrawer(pillHovering: Bool, panelHovering: Bool, wasExpanded: Bool,
                                 glance: Bool, interactionHeld: Bool = false, screenshotPreparing: Bool = false) -> Bool {
        if screenshotPreparing { return wasExpanded }
        return interactionHeld || IslandHoverGate.mouseExpanded(
            pillHovering: pillHovering, panelHovering: panelHovering, wasExpanded: wasExpanded || glance
        )
    }

    /// Maps a Hover-slot inline-panel request (from a ⌥N hotkey) onto the
    /// private panel-mode state. `outputLanguagePicker` only opens in Smart mode
    /// — in Fast mode the picker is meaningless (no translation target), so the
    /// request is ignored (stays on `.controls`), mirroring the tile click's
    /// fast-mode gate (`IslandOutputLanguageControl.tap`).
    static func panelMode(
        for panel: HoverInlinePanel,
        mode: TranscriptionMode
    ) -> IslandHoverPanelMode {
        switch panel {
        case .calendar:
            return .calendar
        case .tasks:
            return .tasks
        case .history:
            return .history
        case .notifications:
            return .notifications
        case .monitor:
            return .monitor
        case .brightness:
            return .brightness
        case .vocabularyEditor:
            return .vocabularyEditor
        case .caseVault:
            return .caseVault
        case .fillerEditor:
            return .fillerEditor
        case .switchWords:
            return .switchWords
        case .inputLanguagePicker:
            return .languagePicker
        case .outputLanguagePicker:
            switch IslandOutputLanguageControl.tap(for: mode) {
            case .openPicker:
                return .outputLanguagePicker
            case .showSmartOnlyNotice:
                return .controls
            }
        }
    }

    /// The light dims only once every active surface has released it.
    private var isIdleHidden: Bool {
        !isCasePinned && appState.idleVisibility == .hiddenIdle
    }

    /// Direction-aware fade for the idle collapse (spec §5): a slightly slower
    /// "settling" fade-out (220 ms) and a snappier wake (160 ms). `.easeOut`
    /// both ways; only the SwiftUI content animates — the window never moves.
    private var idleFadeAnimation: Animation {
        .easeOut(
            duration: isIdleHidden
                ? IslandIdleConfig.sleepAnimationDuration
                : IslandIdleConfig.wakeAnimationDuration
        )
    }

    /// Live-derived island state — recomputed every body pass from the
    /// observed `AppState`. Recomputation is cheap (a `switch` over two
    /// enums) and avoids holding a stale snapshot.
    private var islandState: IslandState {
        IslandState.from(phase: appState.phase, agentPhase: appState.agentPhase,
                         listening: appState.agentLiveListening)
    }

    private var orbMode: VoiceOrbMode {
        islandState.orbMode(
            phase: appState.phase,
            agentPhase: appState.agentPhase,
            activeSourceIsGoogle: agentFlow.activeSourceIsGoogle,
            listening: appState.agentLiveListening
        )
    }

    // WHY: docs/decisions/2026-10-19-case-secrets-broker.md (2026-10-20 simplification)
    static func menuStaysOpen(_ mode: IslandHoverPanelMode, glance: Bool) -> Bool {
        mode != .controls && !glance
    }

    private var holdsHoverMenu: Bool {
        Self.menuStaysOpen(hoverPanelMode, glance: hoverPanelGlance)
    }

    private var isCasePinned: Bool { appState.casePin != nil }

    private var agentSurfaceActive: Bool {
        agentFlow.showsAgentSurface
    }

    private var agentResultOnly: Bool {
        !isCasePinned && agentFlow.showsPassiveResult
    }

    private var visibleCaseDecision: ApprovalFeedback? {
        // The dedicated meeting timer owns the recording feedback.
        if appState.meetingRecordingActive { return nil }
        return appState.caseDecision
    }

    // WHY: docs/decisions/2026-12-25-tools-during-voice.md
    // A recording or progress readout can share the drawer. The native
    // composer, Retry and approval controls still need their own surface.
    private var working: Bool {
        islandState == .listening || islandState == .thinking
    }

    // A saved reply can share the screen with the microphone.
    static func answerOwnsWing(visible: Bool, wing: IslandAgentFlowStore.Wing, mode: VoiceOrbMode) -> Bool {
        if mode == .agentVoice, case .recording = wing { return false }
        return visible
    }

    // WHY: .project-docs/decisions/2026-12-30-edge-light-priorities.md
    /// The user handed over a task and let the key go. The ring folds into
    /// the light, which keeps the Agent's colors until the result.
    private var agentWorks: Bool {
        !appState.agentLiveListening && !agentFlow.activeSourceIsGoogle
            && (appState.agentPhase == .transcribing || appState.agentPhase == .executing)
    }

    private var answerOwnsWing: Bool {
        Self.answerOwnsWing(visible: agentFlow.answerPanelVisible, wing: visibleWing, mode: orbMode)
    }

    private var canShareProgress: Bool {
        if visibleWing == .actionCompleted { return holdsHoverMenu }
        guard working, !answerOwnsWing else { return false }
        switch visibleWing {
        case .recording, .acting, .hidden: return true
        default: return false
        }
    }

    private var edgePresentation: EdgePresentation {
        let decision = answerOwnsWing && !canShareAnswer
        let request = appState.meetingSuggestionActive || appState.caseCardAttached
            || appState.caseApprovalActive || appState.layoutSwitchCardAttached
            || agentFlow.responseStoreForViews.actionablePermission != nil
            || decision
        let busy = agentSurfaceActive || islandState != .idle || appState.phase == .deliveryFailed
            || appState.meetingImportStatus != nil || appState.updateAvailable != nil
            || appState.justUpdatedVersion != nil
        let active = isHoverExpanded || busy || visibleCaseDecision != nil
        let standaloneAnswer = canShareAnswer && !isHoverExpanded
        let dictating = orbMode == .dropVoice || orbMode == .dropProcessing
        let agentVoice = !answerOwnsWing && (islandState == .listening
            || (agentFlow.activeSourceIsGoogle && appState.agentPhase == .transcribing))
        let composing = visibleWing == .composing && !isCasePinned
        let inputMode = dictating || agentVoice || composing ? orbMode : nil
        let tools = isHoverExpanded && !isCasePinned && (visibleWing == .hidden || canShareAnswer || canShareProgress)
            && appState.meetingImportStatus == nil && appState.updateAvailable == nil && visibleCaseDecision == nil
        let onEdge = inputMode != nil || (agentWorks && !decision)
        let canOpen = !isHoverExpanded && (!active || standaloneAnswer || onEdge)
        let update = appState.updateAvailable.flatMap { pending -> IslandUpdateGeometry? in
            guard !agentSurfaceActive, !isCasePinned, appState.meetingImportStatus == nil else { return nil }
            let stage = IslandUpdateAvailablePillStage(pending.stage)
            return IslandUpdateGeometry(stage: stage, edge: edge.side)
        }
        let timer = appState.meetingRecordingActive
        let computerUse = appState.agentPhase == .executing && appState.agentUsingMac
        // Keep a previous answer's controls, Drop and pinned tools in place.
        // Only use the separate readout when the compact wing cannot draw the check.
        let checkInWing = visibleWing == .actionCompleted && !isCasePinned && !canOpen && !tools
        let indicator = canOpen || tools ? nil : EdgeFanStatus(
            permitsHover: false, recording: timer, dimmed: false,
            voice: orbMode.isActive && !(agentWorks && orbMode == .agentProcessing) ? orbMode : nil,
            agentWorking: agentWorks, computerUse: computerUse, hasRequest: request, indicatorOnly: true,
            recordingPaused: appState.meetingRecordingPaused)
        return EdgePresentation(
            fan: canOpen || tools ? EdgeFanStatus(permitsHover: !tools && !request && !displayPreferences.hideIslandHoverWidgets,
                                         recording: appState.meetingRecordingActive, dimmed: isIdleHidden && !request,
                                         voice: tools ? nil : inputMode, drawerActivity: tools ? inputMode : nil,
                                         agentWorking: agentWorks, computerUse: computerUse, composing: composing,
                                         closesAnswer: standaloneAnswer,
                                         showsAnswerEscape: standaloneAnswer && inputMode == nil && !escapeStopsTask
                                            && appState.canCloseAnswerWithEscape,
                                         hasRequest: request,
                                         recordingPaused: appState.meetingRecordingPaused,
                                         drawerOpen: tools, command: tools ? hoverPanelMode.edgeTool
                                            : (standaloneAnswer || request || inputMode != nil ? nil : edgeLaunch ?? translationRing.command),
                                         dropMode: dropMode, editHint: suppressesEditHint ? nil : agentFlow.edgeEditHint) : nil,
            showsIsland: isHoverExpanded || agentFlow.answerPanelVisible || (active && !onEdge),
            wide: false,
            leading: isCasePinned || (edge.opensRight && !agentSurfaceActive),
            indicator: indicator, update: update, pinnedEditor: isCasePinned,
            markOnly: !isHoverExpanded && (agentResultOnly || (!isCasePinned && !busy && visibleCaseDecision != nil)),
            feedback: EdgeFeedback(mode: dropModeStatus, keyboard: layoutSwitchStatus,
                                   elapsed: timer ? appState.meetingMeter.elapsed : nil,
                                   paused: timer && appState.meetingRecordingPaused, smartOnly: edgeLaunch == .outputLang,
                                   actionCompleted: agentFlow.showsActionCompletion && !checkInWing),
            rowOffset: rowOffsetForAnswer,
            reservesCardClose: reservesCardClose
        )
    }

    private var reservesCardClose: Bool {
        let response = agentFlow.responseStoreForViews
        return response.displayedPermission == nil && response.approvalFeedback == nil
    }

    private var rowOffsetForAnswer: CGSize {
        guard !isCasePinned, agentFlow.answerPanelVisible else { return .zero }
        let left = IslandFrameLayout.rightSideWidth - EdgeAnchor.answerWidth
        switch visibleWing {
        case .answerControls: return CGSize(width: left, height: 0)
        case .deliveryFailed:
            // Put Retry on the near side even when a tall answer is open.
            let x: CGFloat = switch edge.side {
            case .left: left - (reservesCardClose ? IslandFrameLayout.answerCloseReach : 0)
            case .right: -activeWingExtension
            case .top, .bottom: ((left - activeWingExtension) / 2).rounded()
            }
            let y = edge.side == .bottom ? appState.agentAnswerCardHeight + IslandFrameLayout.agentWingGap : 0
            return CGSize(width: x, height: y)
        default: return .zero
        }
    }

    private var canShareAnswer: Bool {
        agentFlow.answerPanelVisible && (visibleWing == .answerControls || visibleWing == .acting)
            && agentFlow.responseStoreForViews.actionablePermission == nil
            && agentFlow.responseStoreForViews.approvalFeedback == nil
    }

    /// The × closes the earlier replies and leaves the released task alone.
    /// Escape stops that task, so it cannot be offered as the key for the ×.
    private var escapeStopsTask: Bool {
        visibleWing == .acting && agentFlow.responseStoreForViews.showsOnlySavedLiveAnswers
    }

    /// A launch glyph acknowledges intent, never the result of an external action.
    /// Screenshot capture and Quit must not add another visible surface.
    private func showEdgeLaunch(_ tool: HoverTool?) {
        edgeLaunchGeneration += 1
        // The two translation panels drive their glyph for their entire lifetime.
        guard let tool, tool != .translate, tool != .subtitles else {
            edgeLaunch = nil
            return
        }
        edgeLaunch = tool
        let generation = edgeLaunchGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + (tool == .outputLang ? 2.4 : 0.42)) {
            if generation == edgeLaunchGeneration { edgeLaunch = nil }
        }
    }

    private func performEdgeAction(_ tool: HoverTool) {
        let effect = HoverSlotRouter.effect(for: tool)
        guard !effect.requiresExpansion, !tool.isComingSoon else { return }
        if tool == .screenshot {
            actions.openScreenshot()
            return
        }
        if isHoverExpanded { closeDrawer() }
        switch effect {
        case .toggleDropMode:
            showEdgeLaunch(nil)
            switchDropMode(to: actions.toggleDropMode(.island))
        case .toggleMeetingRecord:
            showEdgeLaunch(nil)
            // A stale Record click must never stop the meeting that just started.
            guard !appState.meetingRecordingActive, !working else { return }
            actions.toggleMeetingRecord()
        default:
            showEdgeLaunch(tool == .quit ? nil : tool)
            effect.invoke(on: actions)
        }
    }

    private func openEdgeTarget(_ target: EdgeFanTarget) {
        // A live readout owns the ring, but only a composer owns the tools.
        if target != .orb && target != .closeAnswer {
            guard let fan = edgePresentation.fan, fan.acceptsTools, !fan.hasRequest, !fan.drawerOpen else { return }
            openEdgeTool(target)
            return
        }
        guard let fan = edgePresentation.fan, fan.voice == nil else { return }
        if target == .orb, !fan.hasRequest, !fan.drawerOpen,
           translationRing.close(fan.command) { return }
        if fan.drawerOpen {
            if target == .orb { dismissHoverMenu() }
            return
        }
        guard !fan.hasRequest || target == .closeAnswer else { return }
        if target == .closeAnswer {
            if canShareAnswer { cancelAgentFlow() }
        } else {
            performEdgeAction(.settings)
        }
    }

    private func openEdgeTool(_ target: EdgeFanTarget) {
        let destination: IslandHoverPanelMode
        let mode = actions.currentDropMode()
        hoverHitBridge.requestedEdgeHotkey = nil
        showEdgeLaunch(nil)
        switch target {
        case .orb, .closeAnswer, .search: return
        case .add:
            destination = .edgeShortcuts
        case .hotkey(let tool):
            guard !tool.isComingSoon else { return }
            hoverHitBridge.requestedEdgeHotkey = tool
            destination = .edgeShortcuts
        case .tool(let tool):
            let effect = HoverSlotRouter.effect(for: tool)
            switch effect {
            case .openPanel(let panel):
                if panel == .tasks, TodoFloatingController.shared.reveal() { return }
                if panel == .calendar {
                    guard CalendarAvailability.isOpen else { return }
                    CalendarHoverModel.shared.openToday()
                }
                destination = Self.panelMode(for: panel, mode: mode)
                if panel == .outputLanguagePicker && destination == .controls {
                    showEdgeLaunch(.outputLang)
                    return
                }
            default:
                performEdgeAction(tool)
                return
            }
        }
        dropMode = mode
        selectedLanguage = actions.currentLanguage()
        targetLanguage = actions.currentTargetLanguage()
        hoverPanelGlance = false
        explicitlyOpened = true
        hoverPanelMode = destination
        appState.programmaticHoverExpansion = true
        requestPanelKeyboardFocus(destination, glance: false)
    }

    // Keep an outgoing command bound to its own content during the exit animation.
    // A late Back from that command cannot dismiss the next one.
    private var presentedPanelMode: Binding<IslandHoverPanelMode> {
        let command = hoverPanelMode
        return Binding(get: { command }, set: { next in
            guard command == hoverPanelMode else { return }
            if next == .controls { dismissHoverMenu() }
            else { hoverPanelMode = next }
        })
    }

    private func dismissHoverMenu() {
        guard !isCasePinned, !appState.screenshotPreparing else { return }
        guard hoverPanelMode != .caseVault || !caseViewModel.isSystemInteractionActive else { return }
        guard hoverPanelMode != .calendar || !appState.calendarHoverConnectionActive else { return }
        closeDrawer()
    }

    private func closeDrawer() {
        // Release an in-flight recorder before deciding whether the drawer
        // can close. Otherwise clicking the ring can leave its input captured.
        if hoverHitBridge.holdsDrawer { hoverHitBridge.setEnabled(false) }
        appState.dropTargetsHoverEditor = false
        hoverPanelMode = .controls
        hoverVocabularyFocused = false
        hoverPanelGlance = false
        pillHovering = false
        panelHovering = false
        mouseExpanded = false
        appState.programmaticHoverExpansion = false
        explicitlyOpened = false
        onKeyboardFocusRequest(false)
    }

    // A repeat hint may replace the passive shortcut row. Never cover
    // controls for a meeting, update, approval or the open drawer.
    private var suppressesEditHint: Bool {
        isHoverExpanded || appState.meetingSuggestionActive || appState.meetingRecordingActive
            || appState.meetingImportStatus != nil || appState.updateAvailable != nil
            || appState.justUpdatedVersion != nil || appState.caseApprovalActive
            || appState.caseCardAttached || appState.caseDecision != nil || appState.layoutSwitchCardAttached
    }

    private var isHoverExpanded: Bool {
        hoverPanelMode != .controls && hoverExpansionAllowed
    }

    // A shortcut asks for permission before it supplies its destination.
    // The closed state never creates an empty command panel.
    private var hoverExpansionAllowed: Bool {
        // Union the mouse-hover signal with programmatic expansion (a Hover-slot
        // ⌥N press — D4), then gate the result on the policy so neither path
        // forces the drawer open over an approval, composer or Retry.
        isCasePinned || Self.hoverDrawerShown(
            eyeHidesHover: displayPreferences.hideIslandHoverWidgets,
            explicitlyOpened: explicitlyOpened,
            programmaticExpansion: appState.programmaticHoverExpansion,
            pointerOrFocusHolds: isHovering || hoverVocabularyFocused || holdsHoverMenu
                || hoverHitBridge.holdsDrawer,
            policyAllows: IslandHoverPolicy.allowsExpansion(
                meetingSuggestionActive: appState.meetingSuggestionActive,
                meetingRecordingActive: appState.meetingRecordingActive,
                agentFlowActive: agentFlow.blocksHoverDrawer(dropTargetsDrawer: appState.dropTargetsHoverEditor)
                    && !canShareProgress
                    && !(canShareAnswer && explicitlyOpened),
                caseApprovalActive: appState.caseApprovalActive || appState.layoutSwitchCardAttached
            )
        )
    }

    /// The eye hides automatic expansion. An
    /// explicitly opened drawer shows anyway, and while it is up the pointer and
    /// keyboard hold it as usual. A brightness key's glance is explicit too: it
    /// shows its strip for its usual 2 s without keyboard focus.
    /// WHY: .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md
    /// WHY: .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md
    static func hoverDrawerShown(eyeHidesHover: Bool, explicitlyOpened: Bool, programmaticExpansion: Bool,
                                 pointerOrFocusHolds: Bool, policyAllows: Bool) -> Bool {
        guard policyAllows else { return false }
        if eyeHidesHover && !explicitlyOpened { return false }
        return pointerOrFocusHolds || programmaticExpansion
    }

    /// Reserve the same preview and Agent margins as the AppKit host.
    private var outerWidth: CGFloat {
        compactWidth + IslandHoverPanelHitZone.leftHostReservation(compactWidth: compactWidth)
            + (agentSurfaceActive ? IslandFrameLayout.rightAgentZoneWidth : 0)
    }

    /// Full SwiftUI content height. Matches the host window: the expanded
    /// (hover-panel) height plus, while the agent flow is active, the
    /// downward answer-panel zone (`agentWingGap + agentAnswerZoneHeight`).
    /// Growing in lockstep with the window keeps the content top-pinned —
    /// a shorter content frame would let SwiftUI center it vertically and
    /// drop the island below the menu bar.
    private var outerHeight: CGFloat {
        compactHeight + IslandDropModeControl.hoverPanelHeight
            + (agentSurfaceActive
                ? IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight
                : 0)
    }

    /// Coarse identity of the current wing face — ignores the live
    /// transcript string so the body's layout animation fires on face
    /// transitions (hidden ↔ recording ↔ composing ↔ acting ↔ failed) but
    /// NOT on every recording delta.
    private var visibleWing: IslandAgentFlowStore.Wing {
        agentFlow.visibleWing
    }

    private var activeWingFaceWidth: CGFloat { isCasePinned ? 0 : agentFlow.visibleWingWidth }

    private var activeWingExtension: CGFloat {
        IslandFrameLayout.agentWingExtension(faceWidth: activeWingFaceWidth)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceRecordingWidthMotion

    var body: some View {
        let presentation = edgePresentation
        ZStack(alignment: .topTrailing) {
            islandRow

            if agentFlow.answerPanelVisible && !isCasePinned {
                agentAnswerLayer
            }
        }
        .frame(width: outerWidth, height: outerHeight, alignment: .topTrailing)
        .environment(\.islandEdgeStyle, true)
        .allowsHitTesting(presentation.showsIsland)
        .accessibilityHidden(!presentation.showsIsland)
        .onChange(of: presentation, initial: true) { _, presentation in
            onEdgeChange(presentation)
        }
        .onReceive(hoverHitBridge.edgeActions, perform: openEdgeTarget)
        // The separate Edge composer owns focus even when there is no compact
        // row. Don't mount a second, invisible recording ticker just for this.
        .onChange(of: visibleWing == .composing && !isCasePinned, initial: true) { _, wantsFocus in
            onAgentKeyboardFocusChange(wantsFocus)
        }
        .animation(reduceRecordingWidthMotion ? nil : EdgeCommandMotion(.history).animation,
                   value: agentFlow.answerPanelVisible)
        .transaction { transaction in
            if reduceRecordingWidthMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        // Top-leading keeps the visible controls and their AppKit hit zones
        // aligned when the host grows to accommodate the answer.
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        // AppKit has already positioned the content in the visible frame.
        .ignoresSafeArea()
    }

    /// The island row: left notification morph slot, the island capsule
    /// stack, and — while the agent flow is active — the right-side wing
    /// zone. The wing zone is a FIXED `rightAgentZoneWidth` reservation so
    /// the island capsule's right edge stays put as the wing changes width
    /// (recording 260 / composing up to 300 / acting up to 120). The wing is
    /// left-aligned inside the zone (gap, then wing) so its left edge sits
    /// at `windowRight - rightAgentZoneWidth + agentWingGap` — matching
    /// `IslandAgentHitZones.wingRect`.
    private var islandRow: some View {
        HStack(alignment: .top, spacing: 0) {
            // Left morph slot: PERMANENTLY reserved at `leftNotificationWidth`
            // whether or not a notification is present, so nothing resizes on
            // show/hide — only the pill's own `.transition` plays. The empty
            // slot renders nothing visible (transparent) and its hit-testing
            // is gated in `IslandPanel` via `leftZoneWidth` (click-through
            // when empty, hittable when a pill is present). Trailing-aligned
            // so the pill hugs the island's left edge; the 8pt gap is kept
            // only when a pill is shown (empty slot needs no gap).
            notificationSlot
                .frame(
                    width: IslandFrameLayout.leftNotificationWidth,
                    height: compactHeight,
                    alignment: .trailing
                )
                .padding(.trailing, 0)

            // `islandStack` already self-sizes to `compactWidth ×
            // (compactHeight + hoverPanelHeight)` via its own inner `.frame`.
            //
            // The separate fan dims its light. Hide this host without moving it.
            islandStack
                .opacity(isIdleHidden ? 0 : 1)
                .animation(idleFadeAnimation, value: isIdleHidden)

            if agentSurfaceActive {
                agentWingZone
            }
        }
        .frame(
            width: outerWidth,
            height: compactHeight + IslandDropModeControl.hoverPanelHeight,
            // Leave the preview margin on the left even when its slot is empty.
            alignment: .topTrailing
        )
        // AppKit has already positioned the content in the visible frame.
        .ignoresSafeArea()
    }

    /// Fixed-width transparent spacer reserving `rightAgentZoneWidth` to the
    /// right of the capsule while the agent flow is active. The agent phase
    /// content itself no longer lives here — it is drawn INSIDE the island's
    /// stretched single surface (see `islandStack`'s `.overlay`), so the
    /// island reads as one continuous shape rather than a separate component
    /// beside it. This spacer exists only to keep the row's trailing-aligned
    /// width math (`outerWidth`) and the hit zones unchanged: it pins the
    /// capsule's right edge at `windowRight - rightAgentZoneWidth`, matching
    /// `IslandAgentHitZones.wingRect`'s origin.
    private var agentWingZone: some View {
        Color.clear
            .frame(
                width: IslandFrameLayout.rightAgentZoneWidth,
                height: compactHeight
            )
            .allowsHitTesting(false)
    }

    /// The agent answer column, hung below the capsule row. Its right edge
    /// aligns with the RECORDING wing's right edge (capsule right + gap +
    /// `agentWingRecordingWidth`) — product feedback asked for the panel
    /// to sit further right than the collapsed acting slot it originally
    /// aligned to.
    ///
    /// Built as: intrinsic-width (336pt) panel, pushed DOWN by the capsule
    /// row + the vertical gap and RIGHT-anchored via a trailing pad equal to
    /// the gap between the recording-FORM right edge and the window right
    /// edge. The agent content now begins in the right band; the island form
    /// grows only by each face's EXTENSION, so the recording-form right edge
    /// sits at `windowRight - rightAgentZoneWidth + agentWingRecordingExtension`,
    /// leaving a trailing pad of `rightAgentZoneWidth -
    /// agentWingRecordingExtension`. The surrounding `.frame(alignment:
    /// .topTrailing)` pins the padded box to the window's top-right. This
    /// reproduces `IslandAgentHitZones`' `answerRect` exactly (both key off
    /// `agentWingRecordingExtension`) so the rendered panel and the hit zone
    /// coincide — clicks land.
    private var agentAnswerLayer: some View {
        IslandAgentAnswerPanelView(
            responseStore: agentFlow.responseStoreForViews,
            linksSelection: agentLinksSelection,
            panelWidth: EdgeAnchor.answerWidth
        )
        .environment(\.islandAnswerHitBridge, hoverHitBridge)
        // Measure the rendered card height (before the layout paddings) and
        // report it so the answer hit-zone tracks the visible card — a fixed
        // reservation left a tall click-eating band below short answers.
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onAgentAnswerHeightChange(proxy.size.height) }
                    .onChange(of: proxy.size.height) { _, height in
                        onAgentAnswerHeightChange(height)
                    }
            }
        )
        .padding(.top, rowOffsetForAnswer.height > 0 ? 0 : compactHeight + IslandFrameLayout.agentWingGap)
        // Match the AppKit answer rectangle and the active tool offset.
        .padding(.trailing, IslandFrameLayout.rightAgentZoneWidth)
        .offset(x: isHoverExpanded ? edge.answerOffset(compactWidth: compactWidth) : 0)
        .frame(
            width: outerWidth,
            height: outerHeight,
            alignment: .topTrailing
        )
        .transition(EdgeCommandMotion(.history).transition(from: edge.side, reduced: reduceRecordingWidthMotion))
    }

    /// The left morph slot is reserved but empty: keeping the width constant
    /// is what stops the island content from re-laying-out when the window
    /// frame changes (see `outerWidth`).
    @ViewBuilder
    private var notificationSlot: some View {
        EmptyView()
    }

    /// Edge accessory row and the open command share a stable host.
    private var islandStackContent: some View {
        let presentation = edgePresentation
        let rowWidth = presentation.rowWidth(in: compactWidth)
        let rowAlignment: Alignment = presentation.leading ? .leading : .trailing
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                IslandCompactRow(
                    compactHeight: compactHeight,
                    showsRow: presentation.showsRow,
                    updateGeometry: presentation.update,
                    restartDeferralReason: presentation.update?.stage == .readyToInstall
                        ? UpdateController.restartDeferralReason(appState) : nil,
                    meetingImport: appState.meetingImportStatus,
                    updateAvailable: appState.updateAvailable,
                    updateHitBridge: hoverHitBridge,
                    justUpdatedVersion: appState.justUpdatedVersion,
                    onJustUpdatedDismiss: {
                        appState.updateController?.dismissJustInstalledIndicator()
                    },
                    agentFlowActive: agentSurfaceActive || isCasePinned,
                    agentResultOnly: agentResultOnly,
                    caseDecision: visibleCaseDecision,
                    markOnly: presentation.markOnly,
                    actions: actions
                )
                .frame(width: rowWidth, height: compactHeight, alignment: .top)
                .background(alignment: .leading) {
                    if presentation.markOnly {
                        ConfirmationSurface(radius: compactHeight / 2)
                    } else if presentation.update == nil {
                        EdgePanelSurface(capsule: true)
                            .frame(width: rowWidth + activeWingExtension, height: compactHeight)
                    }
                }
                .frame(width: rowWidth, alignment: .leading)
                .contentShape(Rectangle())
                .onHover { hovering in
                    let next = hovering && presentation.update == nil && presentation.showsIsland
                        && !hoverHitBridge.blocksPillAfterTodoDrag && IslandHoverPolicy.allowsExpansion(
                        meetingSuggestionActive: appState.meetingSuggestionActive,
                        meetingRecordingActive: appState.meetingRecordingActive,
                        caseApprovalActive: appState.caseApprovalActive || appState.layoutSwitchCardAttached
                    )
                    if next {
                        dropMode = actions.currentDropMode()
                        selectedLanguage = actions.currentLanguage()
                        targetLanguage = actions.currentTargetLanguage()
                    }
                    pillHovering = next
                }
                .frame(width: compactWidth, alignment: rowAlignment)
                .overlay(alignment: .leading) {
                    // Keep the agent surface over the same hit zones as the compact row.
                    ZStack(alignment: .topLeading) {
                        if let pin = appState.casePin {
                            IslandCaseCloseButton(height: compactHeight, close: { appState.closeCasePin(pin.id) },
                                                  pressed: appState.caseClosePressed)
                                .frame(width: compactWidth, alignment: rowAlignment)
                                .transition(.identity)
                        } else if visibleWing != .hidden && presentation.showsRow {
                            IslandAgentWingView(
                                wing: visibleWing,
                                faceWidth: activeWingFaceWidth,
                                activityLabel: agentFlow.activityLabel,
                                recordingProviderBrand: agentFlow.recordingProviderBrand,
                                height: compactHeight,
                                onComposingFocusChange: onAgentKeyboardFocusChange,
                                feedback: agentFlow.responseStoreForViews.approvalFeedback,
                                resultOnly: agentResultOnly,
                                showsEscape: appState.canCloseAnswerWithEscape,
                                onCloseAnswer: cancelAgentFlow,
                                isGoogle: agentFlow.activeSourceIsGoogle,
                                deliveryHitBridge: hoverHitBridge,
                                onRetryDelivery: actions.retryDelivery,
                                onDismissDeliveryFailure: actions.dismissDeliveryFailure,
                                onRecordingTextWidthChange: agentFlow.recordingTextWidthChanged
                            )
                            .frame(height: compactHeight, alignment: .top)
                            .offset(x: compactWidth + activeWingExtension - activeWingFaceWidth)
                            .transition(.identity)
                        }
                    }
                    .frame(
                        width: IslandFrameLayout.mergedCapsuleWidth(
                            compactWidth: compactWidth,
                            extension: activeWingExtension
                        ),
                        height: compactHeight,
                        alignment: .topLeading
                    )
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: IslandFrameLayout.cameraTopCornerRadius,
                            bottomLeadingRadius: IslandFrameLayout.cameraBottomCornerRadius(
                                compactHeight: compactHeight,
                                meetingSuggestionActive: appState.meetingSuggestionActive
                            ),
                            bottomTrailingRadius: IslandFrameLayout.cameraBottomCornerRadius(
                                compactHeight: compactHeight,
                                meetingSuggestionActive: appState.meetingSuggestionActive
                            ),
                            topTrailingRadius: IslandFrameLayout.cameraTopCornerRadius,
                            style: .continuous
                        )
                    )
                    .allowsHitTesting(isCasePinned || visibleWing != .hidden)
                }

                .modifier(EdgeCompactReveal(side: edge.side, presentation: presentation,
                                            compactWidth: compactWidth, wingWidth: activeWingExtension))
                .offset(presentation.rowOffset)
                .allowsHitTesting(presentation.showsRow)
                .accessibilityHidden(!presentation.showsRow)

                if isHoverExpanded {
                    VStack(spacing: 0) {
                        // Transparent gap between the island and the detached
                        // drawer. Kept INSIDE the panel's hover/hit zone so the
                        // cursor can travel island -> gap -> tiles without the
                        // expansion collapsing mid-traverse.
                        Color.clear.frame(height: IslandDropModeControl.detachedPanelGap)

                        IslandDropModeHoverPanel(
                            panelWidth: compactWidth,
                            mode: dropMode,
                            selectedLanguage: selectedLanguage,
                            targetLanguage: targetLanguage,
                            panelMode: presentedPanelMode,
                            hoverHitBridge: hoverHitBridge,
                            onVocabularyFocusChange: { focused in
                                guard hoverPanelMode == .vocabularyEditor else { return }
                                hoverVocabularyFocused = focused
                                onHoverChange(isHoverExpanded)
                            },
                            hoverStore: hoverStore,
                            hotkeys: HotkeyPreferences.shared,
                            vocabularyViewModel: vocabularyViewModel,
                            fillerViewModel: fillerViewModel,
                            caseViewModel: caseViewModel,
                            casePin: $appState.casePin,
                            caseShortcutState: appState,
                            onCaseBusyChange: { appState.caseEditorBusy = $0 },
                            onOpenHistory: actions.openHistory,
                            historyCards: actions.historyCards,
                            savedDropRequest: $savedDropRequest,
                            savedDropCards: actions.savedDropCards,
                            onSelectHistoryMode: actions.selectHistoryMode,
                            onCopyHistoryCards: actions.copyHistoryCards,
                            onHistoryPreviewAnchorChange: { card, frame in
                                if let frame {
                                    historyPreviewAnchor = HistoryHoverPreviewAnchor(
                                        card: card, rowFrame: frame
                                    )
                                } else if historyPreviewAnchor?.card == card {
                                    historyPreviewAnchor = nil
                                }
                            },
                            onPasteHistoryCards: actions.pasteHistoryCards,
                            historyPasteTargetName: actions.historyPasteTargetName,
                            edgeSession: edgeDrawerSession,
                            onSelectLanguage: { language in
                                selectedLanguage = language
                                actions.setLanguage(language)
                                presentedPanelMode.wrappedValue = .controls
                            },
                            onSelectOutputLanguage: { language in
                                targetLanguage = language
                                actions.setTargetLanguage(language)
                                presentedPanelMode.wrappedValue = .controls
                            }
                        )
                        .environment(\.brightnessOpenedByKey, brightnessOpenedByKey)
                        .frame(width: compactWidth, height: hoverDrawerHeight)
                        .onPreferenceChange(EdgeContentHeight.self) { size in
                            guard isHoverExpanded, measuredEdgeContent != size else { return }
                            if let size, size.mode != hoverPanelMode { return }
                            measuredEdgeContent = size
                        }
                        .background(IslandHoverMenuDismissObserver(
                            enabled: !isCasePinned && holdsHoverMenu && !(hoverPanelMode == .caseVault && caseViewModel.isSystemInteractionActive)
                                && !(hoverPanelMode == .calendar && appState.calendarHoverConnectionActive),
                            ignores: { event in
                                if hoverPanelMode == .history && hoverHitBridge.escapeBelongsToHistory(event) { return true }
                                if hoverHitBridge.showsToolMenu || hoverHitBridge.escapeBelongsToDrag(event)
                                    || (event.type == .keyDown && hoverHitBridge.hotkeyEditor != nil) { return true }
                                if event.type == .keyDown, event.keyCode == 53,
                                   let editor = event.window?.firstResponder as? NSTextView,
                                   editor.hasMarkedText() || (editor.isFieldEditor && !editor.string.isEmpty
                                        && (hoverPanelMode == .languagePicker
                                            || hoverPanelMode == .outputLanguagePicker)) { return true }
                                return event.window is IslandNotificationPanel || event.window is EdgeFanPanel
                            },
                            onDismiss: dismissHoverMenu
                        ))
                        // After removing or adding a tool, a click outside or Escape
                        // closes the drawer (dismissals -> dismissHoverMenu). Escape
                        // typed into another Whytap window still reaches it.
                        .background(IslandHoverMenuDismissObserver(
                            enabled: hoverHitBridge.editHold.holdsDrawer && !hoverHitBridge.showsToolMenu,
                            consumesEscapeElsewhere: false,
                            ignores: { event in
                                (event.type == .keyDown && hoverHitBridge.hotkeyEditor != nil)
                                    || hoverHitBridge.escapeBelongsToDrag(event)
                            },
                            onDismiss: { hoverHitBridge.dismissAfterEdit() }
                        ))
                        .onReceive(hoverHitBridge.dismissals) { dismissHoverMenu() }
                        // History too: on macOS 14/15 it once opted out and its gaps showed other windows.
                        // WHY: .project-docs/decisions/2026-11-21-history-backdrop-always.md
                        // The glass backdrop also reports its frame: a dragged tile that
                        // has left it entirely is removed.
                        // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
                        .islandHoverGlassSurface(reportingDrawerTo: hoverHitBridge)
                        .environment(\.brightnessEdgeSide, hoverPanelMode == .brightness ? edge.side : nil)
                        .modifier(EdgeCommandEntrance(mode: hoverPanelMode, side: edge.side))
                        // The pointer reached the shorter strip: the held zone below it can go.
                        .onContinuousHover { phase in
                            // Local space: the drawer's top stays put while it shrinks.
                            guard case .active(let location) = phase else { return }
                            // The pointer moves over the drawer's final frame after an
                            // edit: from now on leaving it closes the drawer as usual.
                            if hoverHitBridge.editHold.holdsDrawer,
                               Self.releasesHeldHoverZone(pointerY: location.y, drawerHeight: hoverDrawerHeight) {
                                hoverHitBridge.notePointer(inside: true)
                            }
                        }
                    }
                    // A held zone extends below the drawer as transparent hover space.
                    .frame(width: compactWidth, height: activeHoverPanelHeight, alignment: .top)
                    // Hover trigger zone for the lower panel (gap + drawer as
                    // one hit zone) — only present once expansion has already
                    // happened. Keeps the expanded state alive while the cursor
                    // travels from the compact pill down through the gap into
                    // the tile grid (and to its children: Row-1 PDF orbs,
                    // Row-2 visual tiles).
                    .contentShape(Rectangle())
                    .onHover { panelHovering = $0 }
                    .offset(y: EdgeCommandLayout.drawerInset(anchor: edge, bandHeight: activeHoverPanelHeight,
                        answerHeight: agentFlow.answerPanelVisible ? appState.agentAnswerCardHeight : 0))
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
        }
        .frame(
            width: compactWidth,
            height: compactHeight + activeHoverPanelHeight,
            alignment: .top
        )
        .coordinateSpace(name: Self.hoverZoneSpace)
        // All three previews share the transparent margins outside the
        // clipped drawer. Only the drawer receives pointer events.
        .overlay(alignment: .topLeading) {
            if let anchor = historyPreviewAnchor, !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .history {
                HistoryHoverPreviewBubble(
                    card: anchor.card,
                    assetsDirectory: actions.historyAssetsDirectory()
                )
                .modifier(previewPlacement(rowTop: anchor.rowFrame.minY))
                .allowsHitTesting(false)
                .transition(previewTransition)
            }
        }
        .overlay(alignment: .topLeading) {
            if let anchor = todoPreview.anchor, !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .tasks,
               let task = PlannerStore.shared.archive.tasks.first(where: { $0.id == anchor.taskID }) {
                TodoHoverPreviewBubble(task: task)
                .modifier(previewPlacement(rowTop: anchor.rowFrame.minY))
                .allowsHitTesting(false)
                .transition(previewTransition)
            }
        }
        // Calendar's event details, same zone; lifted to stay inside the island area.
        .overlay(alignment: .topLeading) {
            if let anchor = calendarPreview.anchor, !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .calendar,
               CalendarAvailability.isOpen {
                let area = compactHeight + activeHoverPanelHeight
                let edgePreview = previewContext() != nil
                CalendarEventPreviewBubble(content: anchor.content)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { calendarPreviewHeight = $0 }
                    .frame(width: CalendarEventPreviewPolicy.bubbleWidth, height: edgePreview ? nil : area, alignment: .top)
                    .modifier(previewPlacement(rowTop: edgePreview ? anchor.rowFrame.minY
                        : CalendarEventPreviewPolicy.bubbleTop(eventTop: anchor.rowFrame.minY,
                            bubbleHeight: calendarPreviewHeight, areaHeight: area)))
                    .allowsHitTesting(false)
                    .transition(previewTransition)
            }
        }
        .animation(previewAnimation, value: historyPreviewAnchor)
        .animation(previewAnimation, value: todoPreview.anchor)
        .animation(previewAnimation, value: calendarPreview.anchor)
        .animation(isHoverExpanded || reduceRecordingWidthMotion ? nil : .easeOut(duration: 0.12),
                   value: isHoverExpanded)
        .animation(nil, value: hoverPanelMode)
    }

    private func previewPlacement(rowTop: CGFloat) -> EdgePreviewPlacement {
        EdgePreviewPlacement(rowTop: rowTop, opensRight: edge.opensRight, compactWidth: compactWidth,
                             context: previewContext)
    }

    private var previewAnimation: Animation? {
        reduceRecordingWidthMotion ? nil : .easeOut(duration: 0.12)
    }

    private var previewTransition: AnyTransition {
        guard !reduceRecordingWidthMotion else { return .identity }
        // A preview belongs to a row, even when the ring is above it.
        return .asymmetric(insertion: .offset(x: edge.opensRight ? -6 : 6).combined(with: .opacity),
                           removal: .opacity)
    }

    // Keep view construction and its observers separate: the composed island
    // otherwise exceeds the compiler's SwiftUI expression complexity budget.
    private var islandStackWithPointerState: some View {
        islandStackContent
        // Re-resolve the gated `mouseExpanded` latch on every raw-hover edge.
        // The gate (ROO-259 bug B) requires the visible pill to OPEN but either
        // region to STAY open, so the drawer's fading hover band can't re-open a
        // closed drawer before the cursor reaches the pill.
        // After an edit in the drawer the hold waits for the pointer to come
        // back and leave again (WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md).
        .onChange(of: pillHovering) { _, _ in
            hoverHitBridge.notePointer(inside: pillHovering || panelHovering)
            recomputeMouseExpanded()
        }
        .onChange(of: panelHovering) { _, _ in
            hoverHitBridge.notePointer(inside: pillHovering || panelHovering)
            recomputeMouseExpanded()
        }
        .onChange(of: activeHoverPanelHeight) { _, height in
            onHoverPanelBandHeightChange(height)
        }
        // WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
        .onChange(of: hoverHitBridge.holdsDrawer) { _, _ in recomputeMouseExpanded() }
        // Observe the actual release. A fast capture can begin and end in
        // one SwiftUI frame without triggering onChange.
        .onReceive(appState.$screenshotPreparing) { preparing in
            if !preparing { dismissExpiredStatuses() }
        }
        .onChange(of: appState.screenshotPreparing) { _, preparing in
            guard !preparing else { return }
            recomputeMouseExpanded()
            if appState.programmaticHoverExpansion { armProgrammaticExpansionCollapse() }
        }
        .onChange(of: isHovering) { _, newValue in
            onHoverChange(isHoverExpanded)
            if newValue {
                // Mouse takes over the drawer: drop the programmatic latch in both
                // directions. On exit it collapses the keyboard-opened drawer (D4);
                // on enter it hands animation control back to the hover path.
                appState.programmaticHoverExpansion = false
                // The pointer reached a glance: the strip is the user's now.
                if hoverPanelGlance {
                    hoverPanelGlance = false
                    requestPanelKeyboardFocus(hoverPanelMode, glance: false)
                }
            } else if !isCasePinned && !hoverVocabularyFocused && !holdsHoverMenu {
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
                // The mouse left the island: drop any programmatic (⌥N)
                // expansion so a keyboard-opened drawer collapses on mouse-exit
                // like a normal hover and never stays latched (D4).
                appState.programmaticHoverExpansion = false
            }
        }
        .onChange(of: caseViewModel.isSystemInteractionActive) { _, active in
            guard !active, !isCasePinned else { return }
            if hoverPanelMode == .caseVault && isHoverExpanded {
                // Restore keyboard use only after the system sheet has finished.
                requestPanelKeyboardFocus(.caseVault, glance: false)
            }
        }
        .onChange(of: appState.calendarHoverConnectionActive) { _, active in
            if !active && hoverPanelMode == .calendar && isHoverExpanded {
                requestPanelKeyboardFocus(.calendar, glance: false)
            }
        }
        .onChange(of: hoverPanelMode) { oldValue, newValue in
            // A logical opening ends immediately, independently of exit animation.
            if oldValue == .brightness { brightnessOpenedByKey = false }
            if oldValue == .tasks { TodoHoverModel.shared.end() }
            if newValue == .tasks { TodoHoverModel.shared.begin() }
            if oldValue == .calendar { CalendarHoverModel.shared.end() }
            if newValue == .calendar { CalendarHoverModel.shared.begin() }
            recomputeMouseExpanded()
            if newValue != .history { savedDropRequest = nil }
            if newValue != .vocabularyEditor { hoverVocabularyFocused = false }
            hoverHitBridge.setEnabled(isHoverExpanded)
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
            if !isCasePinned {
                requestPanelKeyboardFocus(newValue, glance: hoverPanelGlance)
            }
            if newValue != .history {
                historyPreviewAnchor = nil
            }
            if newValue != .tasks { todoPreview.anchor = nil }
            if newValue != .calendar { calendarPreview.clear() }
        }
    }

    private var islandStack: some View {
        islandStackWithPointerState
        .onChange(of: appState.casePin?.id, initial: true) { previous, current in
            if current != nil {
                hoverPanelGlance = false
                hoverPanelMode = .caseVault
                explicitlyOpened = true
            } else if previous != nil {
                closeDrawer()
            }
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        .onChange(of: appState.casePin?.panelHeight) { _, _ in
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        .onChange(of: displayPreferences.hideIslandHoverWidgets) { _, hidden in
            if hidden && !isCasePinned {
                hoverVocabularyFocused = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
                appState.programmaticHoverExpansion = false
                explicitlyOpened = false
            }
            onHoverChange(isHoverExpanded)
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        .onChange(of: suppressesEditHint, initial: true) { _, suppressed in
            agentFlow.setEditHintSuppressed(suppressed)
        }
        .onChange(of: isHoverExpanded) { _, expanded in
            if !expanded {
                explicitlyOpened = false
                edgeDrawerSession += 1
                measuredEdgeContent = nil
            }
            hoverHitBridge.setEnabled(expanded)
            // The AppKit hit band follows keyboard-held search and inline tools too.
            onHoverChange(expanded)
            if !expanded {
                appState.dropTargetsHoverEditor = false
                hoverPanelGlance = false
                hoverVocabularyFocused = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
            }
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        // A Hover-slot ⌥N for an inline-panel tool lands here (D1). Honour it
        // only while expansion is allowed (D4) and the drawer is open; otherwise
        // the inline-panel action is ignored (`.inlinePanel` tiles need the
        // drawer). Action/navigate tools never set a request — they fire their
        // IslandActions closure directly in `AppDelegate`.
        .onChange(of: appState.programmaticHoverPanelRequest) { _, request in
            guard let request, !isCasePinned else { return }
            // A physical editor is the destination of this take. Replacing
            // the drawer would destroy it before the transcript arrives.
            if appState.phase.dropInFlight && appState.dropTargetsHoverEditor && holdsHoverMenu { return }
            // A closed Calendar ("Soon") never opens its panel, whoever asks.
            if request.panel == .calendar, !CalendarAvailability.isOpen {
                appState.programmaticHoverExpansion = false
                return
            }
            // Every request opens its panel even with the eye on: Settings,
            // a tool's hotkey, a whytap link and a brightness key's glance are
            // all explicit; the eye hides only the drawer under the mouse.
            // WHY: .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md
            // WHY: .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md
            // A hardware brightness key must not replace a command in use
            // just because its editor has focus and the pointer moved away.
            if request.isGlance && explicitlyOpened && !hoverPanelGlance {
                appState.programmaticHoverExpansion = false
                return
            }
            dropMode = actions.currentDropMode()
            if request.panel == .outputLanguagePicker && Self.panelMode(for: request.panel, mode: dropMode) == .controls {
                appState.programmaticHoverExpansion = false
                showEdgeLaunch(.outputLang)
                return
            }
            showEdgeLaunch(nil)
            let wasExpanded = isHoverExpanded
            if appState.programmaticHoverExpansion {
                explicitlyOpened = true
            }
            guard hoverExpansionAllowed else {
                explicitlyOpened = false
                return
            }
            if request.isGlance, !Self.brightnessGlanceMayOpen(
                over: hoverPanelMode, hovering: isHovering, searchFocused: false,
                vocabularyFocused: hoverVocabularyFocused
            ) {
                // Text entry or the pointer holds the drawer; the key only changed the level.
                // A drawer this glance did not open keeps its own explicit state.
                if !wasExpanded { explicitlyOpened = false }
                appState.programmaticHoverExpansion = false
                return
            }
            // Under the pointer the strip opens as from its tile, otherwise for a glance. The
            // mode may not change (⌥N on a glance, a key on the open strip), so ask here too.
            let glance = Self.brightnessKeyShowsGlance(isGlance: request.isGlance, hovering: isHovering,
                                                       drawerWasShown: wasExpanded)
            let mode = Self.panelMode(for: request.panel, mode: dropMode)
            // Compare the visible tool, since the user can also open a panel
            // with the pointer. A temporary brightness glance stays open for
            // the first shortcut to give it keyboard focus.
            if request.togglesIfOpen, wasExpanded, holdsHoverMenu, mode == hoverPanelMode {
                dismissHoverMenu()
                return
            }
            if request.panel == .calendar { CalendarHoverModel.shared.openToday() }
            // A key adjusting an already open strip keeps its navigation.
            if mode == .brightness && (hoverPanelMode != .brightness || !request.isGlance) {
                brightnessOpenedByKey = request.isGlance
            }
            hoverPanelGlance = glance
            savedDropRequest = mode == .history && request.dropHistoryID != nil ? request : nil
            hoverPanelMode = mode
            requestPanelKeyboardFocus(mode, glance: glance)
            // A repeat ⌥N while the drawer is already open leaves
            // `programmaticHoverExpansion` at true (true -> true is not a
            // change event), so the expansion onChange never re-fires and the
            // FIRST press's collapse timer would still govern — ⌥3 pressed
            // 3.5s after ⌥2 would collapse the just-opened History 0.5s in.
            // The request's monotonic token fires THIS handler on every press:
            // extend the window here. Gated on the programmatic flag — a
            // mouse-held drawer doesn't run the timer.
            if appState.programmaticHoverExpansion {
                armProgrammaticExpansionCollapse()
            }
        }
        // Programmatic (⌥N) expansion with no mouse hover: auto-collapse after a
        // short window so a keyboard-opened drawer never latches open when the
        // cursor is elsewhere. If the mouse enters meanwhile, `isHovering` keeps
        // it open and clearing this flag is harmless (the mouse governs).
        .onChange(of: appState.programmaticHoverExpansion) { _, isOn in
            guard isOn else {
                // Turning off: invalidate the pending deferred collapse so a
                // stale timer can't fire against a future expansion.
                programmaticExpansionCollapseGeneration += 1
                return
            }
            armProgrammaticExpansionCollapse()
        }
        // ⌥N Drop-Mode toggle: sync the tile's local state and show the same
        // transient right-band ON Smart/Fast status the tile click shows. The
        // monotonic token makes repeated toggles to the same mode re-fire.
        .onReceive(NotificationCenter.default.publisher(for: .sidekeyDropModeChanged)) { _ in
            dropMode = actions.currentDropMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            // The local agent plugin can change languages while a picker is open.
            selectedLanguage = actions.currentLanguage()
            targetLanguage = actions.currentTargetLanguage()
        }
        .onChange(of: appState.dropModeHotkeyToggle) { _, toggle in
            guard let toggle else { return }
            switchDropMode(to: toggle.mode)
        }
        .onChange(of: appState.layoutSwitchStatus) { _, status in
            guard let status else { return }
            showLayoutSwitchStatus(status)
        }
        .onChange(of: appState.meetingSuggestionActive) { _, isActive in
            if isActive && !isCasePinned {
                hoverVocabularyFocused = false
                pillHovering = false
                panelHovering = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
                appState.programmaticHoverExpansion = false
            }
        }
        // Starting a recording must leave open commands and editors intact.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Whytap Edge — \(accessibilityLabel)")
        // AppKit has already positioned the content in the visible frame.
        .ignoresSafeArea()
    }

    private var accessibilityLabel: String {
        if appState.meetingRecordingActive {
            return appState.meetingRecordingPaused
                ? "meeting recording paused"
                : "meeting recording"
        }
        if appState.meetingSuggestionActive {
            return "meeting suggestion"
        }

        switch islandState {
        case .idle:      return "idle"
        case .listening: return "listening"
        case .thinking:  return "thinking"
        case .textInput: return "text input"
        }
    }

    // The original timers keep running during Shot. Only dismiss a status
    // that actually expired and has not since been replaced.
    private func dismissExpiredStatuses() {
        guard expiredLayoutToken != nil || expiredDropGeneration != nil else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            if let token = expiredLayoutToken, layoutSwitchStatus?.token == token { layoutSwitchStatus = nil }
            if expiredDropGeneration == dropModeStatusGeneration { dropModeStatus = nil }
        }
        expiredLayoutToken = nil
        expiredDropGeneration = nil
    }

    /// The command and the hotkey publish the same Edge readout.
    // WHY: .project-docs/decisions/2026-11-28-drop-mode-switch-motion.md
    private func switchDropMode(to mode: TranscriptionMode) {
        dropMode = mode
        showDropModeStatus(mode)
    }

    /// Keyboard layout and Drop mode can acknowledge changes independently.
    private func showLayoutSwitchStatus(_ status: LayoutSwitchIslandStatus) {
        layoutSwitchStatus = status
        layoutStatusGeneration += 1
        let generation = layoutStatusGeneration
        // Without the Backspace sign the code only confirms the layout: a moment is enough.
        DispatchQueue.main.asyncAfter(deadline: .now() + (status.undoable ? SwitchSession.undoWindow : 1.2)) {
            guard layoutStatusGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                if appState.screenshotPreparing { expiredLayoutToken = status.token }
                else { layoutSwitchStatus = nil }
            }
        }
    }

    private func showDropModeStatus(_ mode: TranscriptionMode) {
        if edgeLaunch == .outputLang { showEdgeLaunch(nil) }
        dropModeStatus = mode
        dropModeStatusGeneration += 1
        let generation = dropModeStatusGeneration

        DispatchQueue.main.asyncAfter(
            deadline: .now() + IslandDropModeControl.statusDisplaySeconds
        ) {
            guard dropModeStatusGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                if appState.screenshotPreparing { expiredDropGeneration = generation }
                else { dropModeStatus = nil }
            }
        }
    }

    /// The search and inline tools take keyboard focus; a glance leaves it with the user's app.
    private func requestPanelKeyboardFocus(_ mode: IslandHoverPanelMode, glance: Bool) {
        let wantsFocus = isHoverExpanded && Self.panelWantsKeyboardFocus(
            mode, searchFocused: false, glance: glance
        )
        if wantsFocus && mode == .history { onHistoryFocusRequest() }
        else { onKeyboardFocusRequest(wantsFocus) }
    }

    /// Arms (or re-arms) the programmatic-expansion auto-collapse window:
    /// bumps the generation so any pending deferred collapse goes stale, then
    /// schedules a fresh one. Shared by the expansion onChange (first ⌥N) and
    /// the panel-request onChange (every subsequent ⌥N), so switching panels
    /// extends the window instead of inheriting the first press's timer. The
    /// deferred block collapses only if the mouse never arrived.
    private func armProgrammaticExpansionCollapse() {
        programmaticExpansionCollapseGeneration += 1
        let generation = programmaticExpansionCollapseGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.programmaticCollapseDelay(glance: hoverPanelGlance)) {
            guard programmaticExpansionCollapseGeneration == generation, !appState.screenshotPreparing else { return }
            if !isHovering && !hoverVocabularyFocused && !holdsHoverMenu {
                appState.programmaticHoverExpansion = false
            }
        }
    }
}

// MARK: - Right-band priority helper

/// Pure-function helper extracted from `IslandWrapRow` so its right-band
/// priority logic is unit-testable without instantiating SwiftUI views.
///
/// Priorities (top first):
///   - PA — agent flow (wing capsule + answer column) — preempts EVERYTHING
///   - P0 — meeting suggestion countdown / meeting recording slot
///   - P1 — update available pill (ROO-186 Stage 2)
///   - P2 — passive hints / trigger orbs (default state)
///
/// The agent flow sits above P0: while a wing or answer panel is on
/// screen the right band and the rightward window extension belong to the
/// agent, so the meeting recording slot, update pill, Drop Mode status,
/// passive hints, and trigger orbs all yield. (The meeting RECORDING
/// keeps running — only its right-band slot is hidden.)
///
/// `IslandWrapRow.hasPriorityRightState` / `showsUpdateAvailable`
/// delegate to these static functions so the view layer stays a thin
/// pass-through and the rules can be exhaustively covered in
/// `IslandWrapRowPriorityTests`.
enum IslandRightBandPriority {

    /// `true` iff at least one priority right-band slot (PA / P0 / P1 /
    /// Drop Mode status) is active — the trigger orbs / passive hints must
    /// yield to it. An active agent flow is itself a priority state even
    /// when every other slot is clear (the passive hints sit under the
    /// agent answer column and must stay hidden).
    static func hasPriorityRightState(
        showsMeetingCountdown: Bool,
        showsMeetingRecording: Bool,
        showsUpdateAvailable: Bool,
        showsDropModeStatus: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        agentFlowActive
            || showsMeetingCountdown
            || showsMeetingRecording
            || showsUpdateAvailable
            || showsDropModeStatus
    }

    /// `true` iff the meeting recording slot should render in the right
    /// band. An active agent flow preempts it — the recording itself keeps
    /// running, only the slot is hidden so it does not collide with the
    /// agent surfaces.
    static func showsMeetingRecording(
        meetingRecordingNonNil: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        meetingRecordingNonNil && !agentFlowActive
    }

    /// `true` iff a dropped file's slot should render: its result. The agent flow and the live meeting layers
    /// (the "Take notes" countdown, a recording) preempt it; the work goes on.
    static func showsMeetingImport(
        meetingImportNonNil: Bool,
        showsMeetingCountdown: Bool,
        showsMeetingRecording: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        meetingImportNonNil
            && !agentFlowActive
            && !showsMeetingCountdown
            && !showsMeetingRecording
    }

    /// `true` iff the update pill itself should render. The agent flow
    /// (PA) and P0 meeting layers preempt the pill (`updateAvailable`
    /// value stays set on `AppState` but the pill is hidden); the pill
    /// re-appears once those clear, provided the user has not Skipped the
    /// version.
    static func showsUpdateAvailable(
        updateAvailableNonNil: Bool,
        showsMeetingCountdown: Bool,
        showsMeetingRecording: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        updateAvailableNonNil
            && !agentFlowActive
            && !showsMeetingCountdown
            && !showsMeetingRecording
    }

    /// `true` iff the transient Drop Mode status should occupy the
    /// right-band notification slot. The agent flow, meeting state, and
    /// update notification all win because they own the band / are
    /// actionable; otherwise a recent Fast/Smart toggle briefly replaces
    /// passive hints / trigger orbs.
    static func showsDropModeStatus(
        dropModeStatusNonNil: Bool,
        showsMeetingCountdown: Bool,
        showsMeetingRecording: Bool,
        showsUpdateAvailable: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        dropModeStatusNonNil
            && !agentFlowActive
            && !showsMeetingCountdown
            && !showsMeetingRecording
            && !showsUpdateAvailable
    }

    /// Hover trigger orbs are visible during the regular expanded hover
    /// state, but yield to every higher-priority right-band slot — the
    /// agent flow (PA), the meeting suggestion countdown (P0), an active
    /// meeting recording slot (P0), the update available pill (P1), and
    /// the transient Drop Mode status pill. The user can still hover the
    /// island to reach the lower drop-mode panel during a meeting; the
    /// orbs themselves just stay hidden so they do not visually collide
    /// with the meeting recording slot in the right band. (Agent flow
    /// additionally blocks expansion entirely — see
    /// `IslandHoverPolicy.allowsExpansion` — so `hoverExpanded` is already
    /// `false` then; the guard here is belt-and-suspenders.)
    static func showsHoverTriggerOrbs(
        hoverExpanded: Bool,
        showsMeetingCountdown: Bool = false,
        showsMeetingRecording: Bool = false,
        showsUpdateAvailable: Bool,
        showsDropModeStatus: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        hoverExpanded
            && !agentFlowActive
            && !showsMeetingCountdown
            && !showsMeetingRecording
            && !showsUpdateAvailable
            && !showsDropModeStatus
    }

}

// MARK: - Compact Edge status

private struct IslandCompactRow: View {
    private var slotTransition: AnyTransition {
        return reduceMotion ? .identity : .opacity
    }

    let compactHeight: CGFloat
    let showsRow: Bool
    let updateGeometry: IslandUpdateGeometry?
    let restartDeferralReason: String?
    let meetingImport: MeetingImportIslandStatus?
    let updateAvailable: PendingUpdate?
    let updateHitBridge: IslandHoverHitBridge
    /// Display version of an update that just applied on the previous launch
    /// (variant A). When non-nil the transient "Updated" pill occupies the same
    /// P1 slot as `updateAvailable` (the two are mutually exclusive — one shows
    /// before restart, the other after). Mirrors `AppState.justUpdatedVersion`.
    let justUpdatedVersion: String?
    /// Dismisses the transient "Updated" pill on tap. Wiring calls
    /// `UpdateController.dismissJustInstalledIndicator()`.
    let onJustUpdatedDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `true` while the agent flow owns the right band + the rightward
    /// window extension — every right-band slot and the passive hints
    /// yield to it.
    let agentFlowActive: Bool
    let agentResultOnly: Bool
    let caseDecision: ApprovalFeedback?
    let markOnly: Bool
    let actions: IslandActions

    private var showsMeetingImport: Bool {
        IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: meetingImport != nil,
            showsMeetingCountdown: false,
            showsMeetingRecording: false,
            agentFlowActive: agentFlowActive
        )
    }

    /// What the lower slots treat as "a meeting owns the band".
    private var showsUpdateAvailable: Bool {
        IslandRightBandPriority.showsUpdateAvailable(
            updateAvailableNonNil: updateAvailable != nil,
            showsMeetingCountdown: false,
            showsMeetingRecording: showsMeetingImport,
            agentFlowActive: agentFlowActive
        )
    }

    /// Transient post-relaunch "Updated" pill visibility (variant A). Shares the
    /// P1 update slot: it yields to the agent flow and the P0 meeting layers,
    /// exactly like `showsUpdateAvailable`. `updateAvailable` and
    /// `justUpdatedVersion` are mutually exclusive in practice (before vs after
    /// restart), so no tie-break between the two is needed.
    private var showsJustUpdated: Bool {
        IslandRightBandPriority.showsUpdateAvailable(
            updateAvailableNonNil: justUpdatedVersion != nil,
            showsMeetingCountdown: false,
            showsMeetingRecording: showsMeetingImport,
            agentFlowActive: agentFlowActive
        )
    }

    /// The P1 update slot is occupied by EITHER the in-flight update pill or the
    /// post-relaunch indicator. Lower-priority status and passive hints yield to it.
    private var updateSlotOccupied: Bool {
        showsUpdateAvailable || showsJustUpdated
    }

    private var hasPriorityOverCase: Bool {
        IslandRightBandPriority.hasPriorityRightState(
            showsMeetingCountdown: false,
            showsMeetingRecording: showsMeetingImport,
            showsUpdateAvailable: updateSlotOccupied,
            showsDropModeStatus: false,
            agentFlowActive: agentFlowActive
        )
    }

    private var showsCaseDecision: Bool { caseDecision != nil && !hasPriorityOverCase }

    private var hasPriorityRightState: Bool {
        hasPriorityOverCase || caseDecision != nil
    }

    var body: some View {
        if markOnly && agentResultOnly {
            // The agent wing draws the result over this slot.
            Color.clear
        } else if markOnly, let decision = caseDecision {
            CaseDecisionMark(decision: decision, compactHeight: compactHeight)
        } else {
            fullRow
        }
    }

    private var fullRow: some View {
        ZStack {
            if showsRow && !hasPriorityRightState {
                IslandPassiveHintsRolling(compactHeight: compactHeight)
                    .allowsHitTesting(false)
            }

            if showsMeetingImport, let meetingImport {
                IslandMeetingImportPill(
                    status: meetingImport,
                    onOpen: actions.openImportedMeeting
                )
                .onAppear { actions.importedMeetingShown() }
                .transition(slotTransition)
                .contentShape(Capsule())
            }

            if showsUpdateAvailable, let updateAvailable, let updateGeometry {
                IslandUpdateAvailablePill(
                    displayVersion: updateAvailable.displayVersion,
                    geometry: updateGeometry,
                    onDownload: { updateAvailable.startDownload() },
                    onSkip: { updateAvailable.hide() },
                    onInstall: { updateAvailable.install() },
                    onLater: { updateAvailable.dismiss() },
                    restartDeferralReason: restartDeferralReason,
                    hitBridge: updateHitBridge
                )
                .id(updateAvailable.buildVersion)
                .transition(slotTransition)
            }

            if showsJustUpdated, let justUpdatedVersion {
                IslandJustUpdatedPill(
                    displayVersion: justUpdatedVersion,
                    onDismiss: onJustUpdatedDismiss
                )
                .transition(slotTransition)
            }

            if showsCaseDecision, let decision = caseDecision {
                CaseDecisionMark(decision: decision, compactHeight: compactHeight)
            }
        }
        .frame(width: showsUpdateAvailable ? updateGeometry?.width : IslandFrameLayout.rightSideWidth,
               alignment: .center)
    }
}

// MARK: - Compact row

private struct CaseDecisionMark: View {
    let decision: ApprovalFeedback
    let compactHeight: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: decision.holding)) { _ in
            ActionResultMark(.decision(decision.frame()))
        }
        .frame(width: IslandFrameLayout.rightSideWidth, height: compactHeight)
        .allowsHitTesting(false)
        .transition(.identity)
    }
}

// MARK: - Type Helper status

/// One mark per action. A combined correction shares one hint while Backspace
/// still takes it back.
struct IslandLayoutSwitchStatusView: View {
    let status: LayoutSwitchIslandStatus

    private var threeMarks: Bool { status.action == .correction(.all) && status.undoable }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: threeMarks ? 1.5 : 4) {
                language
                spelling
                punctuation
                undo
                backspace
            }
            .font(.system(size: threeMarks ? 9.5 : 10.5, weight: .semibold))
            .fixedSize()
            .padding(.horizontal, 4)
            // The side panel has less horizontal room than the notch.
            HStack(spacing: 3) {
                VStack(spacing: 0) {
                    HStack(spacing: 2) { language; punctuation }
                    HStack(spacing: 2) { spelling; undo }
                }
                backspace
            }
            .fixedSize()
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .lineLimit(1)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.accessibilityLabel)
    }

    @ViewBuilder private var language: some View {
        if let label = status.label { Text(verbatim: label) }
    }

    @ViewBuilder private var spelling: some View {
        if case .correction(let changes) = status.action,
           changes.contains(.typos) || (changes == .layout && status.label == nil) {
            HStack(spacing: 0) {
                Text(verbatim: "Aa")
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.34, green: 0.94, blue: 0.58))
            }
        }
    }

    @ViewBuilder private var punctuation: some View {
        if case .correction(let changes) = status.action, changes.contains(.punctuation) {
            Text(verbatim: "!?").font(.system(size: threeMarks ? 10.5 : 12, weight: .bold, design: .rounded))
        }
    }

    @ViewBuilder private var undo: some View {
        if status.action == .undo || status.action == .undoEarlier {
            Image(systemName: "arrow.uturn.backward")
        }
    }

    @ViewBuilder private var backspace: some View {
        if status.undoable {
            Image(systemName: "delete.left")
                .font(.system(size: threeMarks ? 8.5 : 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
        }
    }
}

// MARK: - Passive hints

private struct IslandPassiveHintsRolling: View {
    let compactHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced
    // Observe the live hotkey config so a rebound shortcut (or the
    // Drop hold-Space gesture) flows into the passive hint rather than a
    // hardcoded glyph. Same singleton-resolving pattern as the floating
    // `KeybindingsHintView` / `ShortcutChips`.
    @ObservedObject private var hotkeys: HotkeyPreferences = .shared

    var body: some View {
        let hints = IslandPassiveHints.hints(for: hotkeys.configuration)
        TimelineView(.periodic(from: .now, by: IslandPassiveHints.cycleIntervalSeconds)) { context in
            let index = IslandPassiveHints.activeHintIndex(
                at: context.date.timeIntervalSinceReferenceDate,
                count: hints.count,
                interval: IslandPassiveHints.cycleIntervalSeconds
            )

            IslandPassiveHintView(
                hint: hints[index],
                compactHeight: compactHeight
            )
            .id(index)
            .transition(.opacity)
            .animation(reduced ? nil : .easeInOut(duration: 0.14), value: index)
        }
    }
}

private struct IslandPassiveHintView: View {
    let hint: IslandPassiveHint
    let compactHeight: CGFloat

    private var fitScale: CGFloat {
        min(1, max(0.78, compactHeight / 33))
    }

    var body: some View {
        let keycapLayoutSize = hint.keycapLayoutSize(baseSize: KeycapView.compactSize)
        let shortcutRowHeight = hint.keycapLayoutHeight(baseSize: KeycapView.compactSize)

        VStack(spacing: 1) {
            Text(hint.title)
                .font(.system(size: IslandPassiveHints.titleFontSize, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            HStack(spacing: 3) {
                if let actionLabel = hint.actionLabel {
                    Text(actionLabel)
                        .font(.system(
                            size: IslandPassiveHints.secondaryTextFontSize,
                            weight: IslandPassiveHints.secondaryTextWeight.swiftUIFontWeight
                        ))
                        .foregroundStyle(.white.opacity(IslandPassiveHints.secondaryTextOpacity))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }

                switch hint.shortcutStyle {
                case .keycaps:
                    ForEach(Array(hint.keyContents.enumerated()), id: \.offset) { _, content in
                        let layoutWidth = hint.keycapLayoutWidth(
                            for: content,
                            baseSize: KeycapView.compactSize
                        )
                        KeycapView(content: content, compact: true)
                            .scaleEffect(hint.keyScale)
                            .frame(width: layoutWidth, height: keycapLayoutSize)
                    }

                case .inlineText:
                    IslandInlineShortcut(contents: hint.keyContents)
                }
            }
            .frame(height: max(10, shortcutRowHeight))
        }
        .frame(
            width: IslandFrameLayout.rightSideWidth,
            height: compactHeight,
            alignment: .center
        )
        .scaleEffect(fitScale)
        .offset(y: IslandPassiveHints.verticalOffset)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var parts = [hint.title]
        if let actionLabel = hint.actionLabel {
            parts.append(actionLabel)
        }
        parts.append(contentsOf: hint.keyContents.map(\.spokenName))
        return parts.joined(separator: ", ")
    }
}

private struct IslandInlineShortcut: View {
    let contents: [KeycapContent]

    var body: some View {
        Text(contents.map(\.islandInlineShortcutText).joined(separator: " "))
            .font(.system(
                size: IslandPassiveHints.inlineShortcutFontSize,
                weight: IslandPassiveHints.inlineShortcutTextWeight.swiftUIFontWeight
            ))
            .foregroundStyle(.white.opacity(IslandPassiveHints.inlineShortcutTextOpacity))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

enum IslandHoverPanelMode: Equatable, CaseIterable {
    case controls
    case edgeShortcuts
    case languagePicker
    case outputLanguagePicker
    case history
    case tasks
    case calendar
    case monitor
    case notifications
    case vocabularyEditor
    case fillerEditor
    case switchWords
    case caseVault
    case brightness

    var needsKeyboardFocus: Bool {
        switch self {
        // Brightness takes key status like Monitor so its slider and switch get clicks.
        case .languagePicker, .outputLanguagePicker, .history, .monitor, .notifications, .vocabularyEditor, .fillerEditor,
             .switchWords, .caseVault, .brightness, .tasks, .calendar, .edgeShortcuts:
            return true
        case .controls:
            return false
        }
    }
}

struct IslandDropModeHoverPanel: View {
    let panelWidth: CGFloat
    let mode: TranscriptionMode
    let selectedLanguage: AppLanguage?
    let targetLanguage: AppLanguage?
    @Binding var panelMode: IslandHoverPanelMode
    @ObservedObject var hoverHitBridge: IslandHoverHitBridge
    let onVocabularyFocusChange: (Bool) -> Void
    @ObservedObject var hoverStore: HoverLayoutStore
    /// Saved shortcuts follow tool IDs across reorders and external changes.
    @ObservedObject var hotkeys: HotkeyPreferences
    @ObservedObject var vocabularyViewModel: IslandVocabularyViewModel
    @ObservedObject var fillerViewModel: IslandFillerViewModel
    @ObservedObject var caseViewModel: CaseViewModel
    var casePin: Binding<IslandCasePin?> = .constant(nil)
    var caseShortcutState: AppState?
    var onCaseBusyChange: (Bool) -> Void = { _ in }
    let onOpenHistory: () -> HistoryStripMode
    let historyCards: (HistoryStripMode) async -> [HistoryStripCard]
    @Binding var savedDropRequest: HoverPanelRequest?
    let savedDropCards: (Int64) async -> [HistoryStripCard]
    let onSelectHistoryMode: (HistoryStripMode) -> Void
    let onCopyHistoryCards: ([HistoryStripCard]) -> Void
    let onHistoryPreviewAnchorChange: (HistoryStripCard, CGRect?) -> Void
    let onPasteHistoryCards: ([HistoryStripCard]) -> Void
    let historyPasteTargetName: () -> String?
    var edgeSession = 0
    let onSelectLanguage: (AppLanguage?) -> Void
    let onSelectOutputLanguage: (AppLanguage?) -> Void

    @State private var historyMode: HistoryStripMode = .clipboard
    @State private var historyTargetAppName: String?
    /// Cards for the open History panel. Loaded OFF the main thread (the
    /// fetch is a synchronous SQLite read) and cached here so the SwiftUI
    /// `body` never blocks on disk I/O during the island's per-frame
    /// re-render. WHY: docs/decisions/2026-06-24-island-history-off-main.md
    @State private var historyCardsCache: [HistoryStripCard] = []
    private struct HistoryLoad: Equatable {
        let mode: HistoryStripMode
        let request: HoverPanelRequest?
    }

    private var historyLoad: HistoryLoad? {
        guard panelMode == .history else { return nil }
        return HistoryLoad(mode: savedDropRequest == nil ? historyMode : .drop, request: savedDropRequest)
    }

    @State private var loadedHistory: HistoryLoad?

    // Explicit navigation overrides the remembered tab only for this opening.
    // Selecting another tab immediately returns to normal History behavior.
    private var selectedHistoryMode: Binding<HistoryStripMode> {
        Binding(get: { historyLoad?.mode ?? historyMode }, set: {
            historyMode = $0
            savedDropRequest = nil
        })
    }
    /// The More section is in the view tree (hidden until opened).
    private var hitTargetContext: String {
        "\(panelMode)|\(mode)|" + hoverStore.slots.map(\.rawValue).joined(separator: ",")
    }

    private var hitTargetSurface: IslandHoverHitTargetID.Surface {
        panelMode == .edgeShortcuts ? .edgeShortcuts : .navigation
    }

    var body: some View {
        VStack(spacing: 0) {
            if let title = panelMode.edgeTitle, let tool = panelMode.edgeTool {
                EdgeCommandHeader(title: title, tool: tool) { panelMode = .controls }
            }
            panelContents
        }
        .id(panelMode)
        .id(edgeSession)
        .transition(.identity)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.islandHoverNavigation,
            IslandHoverNavigationContext(bridge: hoverHitBridge, context: hitTargetContext))
        .islandHoverHitRegion(bridge: hoverHitBridge, surface: .navigation)
        .animation(nil, value: panelMode)
        .onChange(of: panelMode, initial: true) { _, newMode in
            hoverHitBridge.setSurface(hitTargetSurface)
            hoverHitBridge.setContext(hitTargetContext)
            if newMode == .history {
                historyMode = onOpenHistory()
                historyTargetAppName = historyPasteTargetName()
            }
        }
        .onAppear {
            hoverHitBridge.layoutStore = hoverStore
            hoverHitBridge.hotkeys = hotkeys
        }
        .onDisappear {
            hoverHitBridge.setEnabled(false)
        }
        .onChange(of: hoverStore.slots) { _, _ in
            // An external layout edit can move the cell out of the viewport.
            hoverHitBridge.hotkeyEditor?.cancel()
            hoverHitBridge.setContext(hitTargetContext)
        }
        .onChange(of: mode) { _, _ in hoverHitBridge.setContext(hitTargetContext) }
        // A second notice can target another row while Drop is already
        // open. Never show clickable stale rows during that asynchronous load.
        .task(id: historyLoad) {
            guard let requested = historyLoad else {
                historyCardsCache = []
                loadedHistory = nil
                return
            }
            let cards: [HistoryStripCard]
            if let id = requested.request?.dropHistoryID {
                cards = await savedDropCards(id)
            } else {
                cards = await historyCards(requested.mode)
            }
            guard !Task.isCancelled, requested == historyLoad else { return }
            historyCardsCache = cards
            loadedHistory = requested
        }
    }

    @ViewBuilder
    private var panelContents: some View {
        if panelMode == .edgeShortcuts {
            EdgeShortcutPicker(store: hoverStore, hotkeys: hotkeys, bridge: hoverHitBridge, mode: mode,
                               context: hitTargetContext, width: panelWidth,
                               done: { hoverHitBridge.dismissals.send(()) })
        } else if panelMode == .languagePicker {
            IslandLanguagePickerPanel(
                selectedLanguage: selectedLanguage,
                onSelectLanguage: onSelectLanguage
            )
            .transition(.identity)
        } else if panelMode == .outputLanguagePicker {
            IslandLanguagePickerPanel(
                selectedLanguage: targetLanguage,
                leadingOption: IslandLanguageControl.offOption(),
                onSelectLanguage: onSelectOutputLanguage
            )
            .transition(.identity)
        } else if panelMode == .history {
            HistoryHoverView(
                mode: selectedHistoryMode,
                cards: loadedHistory == historyLoad ? historyCardsCache : [],
                targetAppName: historyTargetAppName,
                onSelectMode: onSelectHistoryMode,
                onCopy: onCopyHistoryCards,
                onPreviewAnchorChange: onHistoryPreviewAnchorChange,
                onPaste: { cards in
                    onPasteHistoryCards(cards)
                    panelMode = .controls  // release key before synth Cmd+V
                },
                onEdgeBack: { panelMode = .controls },
                pendingRowCount: loadedHistory != historyLoad ? historyCardsCache.count : nil,
                savedDropID: savedDropRequest?.dropHistoryID,
                onKeyMonitorReady: { keys in
                    hoverHitBridge.edgeHistoryKeys = keys
                }
            )
            .id(savedDropRequest?.token)
            .transition(.identity)
        } else if panelMode == .notifications {
            NotifyHoverPanel(onBack: { panelMode = .controls })
                .transition(.identity)
        } else if panelMode == .monitor {
            MonitorHoverPanel(onBack: { panelMode = .controls })
                .transition(.identity)
        } else if panelMode == .tasks {
            TodoHoverView(model: .shared, controller: .shared, onBack: {
                guard panelMode == .tasks else { return }
                if TodoHoverModel.shared.detached {
                    hoverHitBridge.dismissForTodoDetach()
                } else {
                    panelMode = .controls
                }
            })
                .transition(.identity)
        } else if panelMode == .calendar {
            CalendarHoverView(model: .shared, onBack: { panelMode = .controls })
                .transition(.identity)
        } else if panelMode == .brightness {
            IslandBrightnessStrip(onBack: { panelMode = .controls })
                .transition(.identity)
        } else if panelMode == .vocabularyEditor {
            IslandVocabularyEditorPanel(
                viewModel: vocabularyViewModel,
                onFocusChange: onVocabularyFocusChange
            )
            .transition(.identity)
        } else if panelMode == .fillerEditor {
            IslandFillerEditorPanel(
                viewModel: fillerViewModel
            )
            .transition(.identity)
        } else if panelMode == .switchWords {
            IslandSwitchWordsPanel(controller: LayoutSwitchController.shared)
                .transition(.identity)
        } else if panelMode == .caseVault {
            IslandCaseVaultPanel(
                viewModel: caseViewModel,
                onDismiss: {
                    panelMode = .controls
                },
                pinBinding: casePin,
                shortcutState: caseShortcutState,
                onBusyChange: onCaseBusyChange
            )
            .transition(.identity)
        }
    }

}

struct IslandLanguagePickerPanel: View {
    let selectedLanguage: AppLanguage?
    var leadingOption: IslandLanguageOption = IslandLanguageControl.autoOption()
    let onSelectLanguage: (AppLanguage?) -> Void

    @State private var query = ""
    @Environment(\.islandEdgeStyle) private var edge
    @State private var placeholderStartDate = Date()
    @Environment(\.islandHoverNavigation) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var highlightedID: String?
    @State private var expandedLanguageGroup: IslandLanguageOption?
    /// The chip under the pointer and its frame in the panel's space.
    @State private var hoveredChip: IslandLanguageHoveredChip?

    static let coordinateSpaceName = "IslandLanguagePickerPanel"

    private var options: [IslandLanguageOption] {
        if isFiltering {
            return IslandLanguageControl.filteredOptions(query: query, leading: leadingOption)
        }

        if let expandedLanguageGroup {
            return IslandLanguageControl.variantOptions(for: expandedLanguageGroup)
        }

        return IslandLanguageControl.pickerOptions(
            selectedLanguage: selectedLanguage,
            leading: leadingOption
        )
    }

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isChoosingLanguageVariant: Bool {
        expandedLanguageGroup != nil && !isFiltering
    }

    private var gridContent: IslandLanguagePickerLayout.Content {
        if isFiltering { return .filtered }
        return isChoosingLanguageVariant ? .variants : .fullGrid
    }

    var body: some View {
        if edge {
            EdgeLanguagePicker(selected: selectedLanguage, leading: leadingOption, choose: onSelectLanguage)
        } else {
            flagGrid
        }
    }

    private var flagGrid: some View {
        GeometryReader { proxy in
            let options = self.options
            let grid = IslandLanguagePickerLayout.grid(
                panelSize: proxy.size,
                count: options.count,
                content: gridContent
            )
            let inputFrame = grid.input

            ZStack {
                IslandLanguageFlagCloud(
                    options: options,
                    selectedLanguage: selectedLanguage,
                    leadingOptionID: leadingOption.id,
                    grid: grid,
                    isFiltering: isFiltering,
                    isChoosingLanguageVariant: isChoosingLanguageVariant,
                    highlightedID: highlightedID,
                    onActivateOption: activateOption,
                    onHoverChip: { hoveredChip = $0 },
                    onUnhoverChip: { id in
                        if hoveredChip?.id == id { hoveredChip = nil }
                    }
                )

                ZStack {
                    if query.isEmpty {
                        IslandLanguagePlaceholder(startDate: placeholderStartDate)
                    }

                    IslandLanguageSearchField(
                        text: Binding(get: { query }, set: updateQuery),
                        onCommand: handleCommand
                    )
                    .switchLayoutOnTyping()
                }
                .padding(.horizontal, 8)
                .frame(width: inputFrame.width, height: inputFrame.height)
                .modifier(IslandFieldSurface(radius: nil, opacity: 0.14))
                .position(x: inputFrame.midX, y: inputFrame.midY)
                .accessibilityLabel("Search language")

                if let hoveredChip,
                   IslandLanguagePickerLayout.showsNameHint(anchor: hoveredChip.frame, visibleArea: grid.viewport),
                   let option = options.first(where: { $0.id == hoveredChip.id }),
                   option.language != nil {
                    // Only language chips get a hint; Auto/Off show their text
                    // and are the only pinned chips, so the anchor is a
                    // scrolling chip seen through the viewport.
                    let text = IslandLanguageControl.nameHint(for: option)
                    let frame = IslandLanguagePickerLayout.nameHintFrame(
                        anchor: hoveredChip.frame,
                        size: IslandLanguagePickerLayout.nameHintSize(for: text),
                        panelSize: proxy.size,
                        visibleArea: grid.viewport
                    )
                    IslandLanguageNameHint(text: text)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .coordinateSpace(name: Self.coordinateSpaceName)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hoveredChip?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { placeholderStartDate = Date() }
    }

    private func updateQuery(_ value: String) {
        query = value
        hoveredChip = nil
        let filter = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { highlightedID = nil; return }
        expandedLanguageGroup = nil
        let results = IslandLanguageControl.filteredOptions(query: filter, leading: leadingOption)
        let exact = results.first { $0.id.caseInsensitiveCompare(filter) == .orderedSame }
        highlightedID = (exact ?? results.first)?.id
    }

    private func handleCommand(_ command: IslandHoverSearchCommand) {
        let items = options
        let current = items.firstIndex { $0.id == highlightedID }
        switch command {
        case .next, .previous:
            guard !items.isEmpty else { return }
            let step = command == .next ? 1 : -1
            let first = step > 0 ? 0 : items.count - 1
            let next = current.flatMap {
                IslandHoverToolSearch.nextSelection(current: $0, direction: step, count: items.count)
            } ?? first
            highlightedID = items[next].id
        case .activate:
            if let current { activateOption(items[current]) }
        case .cancel:
            if !query.isEmpty {
                updateQuery("")
            } else if let group = expandedLanguageGroup {
                expandedLanguageGroup = nil
                highlightedID = group.id
            } else {
                navigation?.bridge.dismissals.send(())
            }
        }
    }

    private func activateOption(_ option: IslandLanguageOption) {
        hoveredChip = nil
        guard !isFiltering, option.hasLanguageVariants else {
            expandedLanguageGroup = nil
            onSelectLanguage(option.language)
            return
        }

        expandedLanguageGroup = option
        highlightedID = IslandLanguageControl.variantOptions(for: option).first?.id
    }
}

@MainActor
private struct IslandLanguageSearchField: NSViewRepresentable {
    @Binding var text: String
    let onCommand: (IslandHoverSearchCommand) -> Void

    func makeNSView(context: Context) -> IslandLanguageSearchTextView {
        let textView = IslandLanguageSearchTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.string = text
        textView.setAccessibilityLabel("Search languages")
        textView.setAccessibilityHelp("Use the up and down arrows to choose a language. Press Return to select.")
        Self.configure(textView)
        return textView
    }

    func updateNSView(_ textView: IslandLanguageSearchTextView, context: Context) {
        context.coordinator.parent = self
        textView.delegate = context.coordinator
        if !textView.hasMarkedText(), textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            let location = min(selectedRange.location, text.utf16.count)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private static func configure(_ textView: IslandLanguageSearchTextView) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineBreakMode = .byClipping

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = IslandInk.ns.withAlphaComponent(0.92)
        textView.insertionPointColor = textView.languageCursorColor
        textView.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        textView.alignment = .center
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: textView.font as Any,
            .foregroundColor: textView.textColor as Any,
            .paragraphStyle: paragraphStyle,
        ]
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.maximumNumberOfLines = 1
        textView.textContainer?.lineBreakMode = .byClipping
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width, .height]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: IslandLanguageSearchField

        init(parent: IslandLanguageSearchField) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string.replacingOccurrences(of: "\n", with: "")
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)): parent.onCommand(.previous)
            case #selector(NSResponder.moveDown(_:)): parent.onCommand(.next)
            case #selector(NSResponder.insertNewline(_:)): parent.onCommand(.activate)
            case #selector(NSResponder.cancelOperation(_:)): parent.onCommand(.cancel)
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(textView)
                if textView.window?.firstResponder === textView { parent.onCommand(.next) }
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(textView)
                if textView.window?.firstResponder === textView { parent.onCommand(.previous) }
            default: return false
            }
            return true
        }
    }
}

@MainActor
private final class IslandLanguageSearchTextView: NSTextView {
    var languageCursorColor: NSColor {
        NSColor(
            white: IslandLanguageInputStyle.cursorWhiteComponent,
            alpha: IslandLanguageInputStyle.cursorAlpha
        )
    }

    override var acceptsFirstResponder: Bool { true }

    private var keyObserver: AnyCancellable?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        LanguageSearchEscapeRouting.setFocused(self, window?.isKeyWindow == true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        LanguageSearchEscapeRouting.setFocused(self, false)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObserver = nil
        LanguageSearchEscapeRouting.setFocused(self, false)
        guard window != nil else { return }
        // Losing key status can leave the same field first responder.
        let center = NotificationCenter.default
        keyObserver = center.publisher(for: NSWindow.didBecomeKeyNotification)
            .merge(with: center.publisher(for: NSWindow.didResignKeyNotification))
            .sink { [weak self] note in
                guard let self, let panel = note.object as? NSWindow, panel === self.window else { return }
                LanguageSearchEscapeRouting.setFocused(self, note.name == NSWindow.didBecomeKeyNotification
                    && panel.firstResponder === self)
            }
        // Focus once per attachment. Updating the selection must not pull
        // keyboard focus away from a button reached with Tab.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if window.firstResponder !== self {
                window.makeFirstResponder(self)
            }
            LanguageSearchEscapeRouting.setFocused(self, window.isKeyWindow && window.firstResponder === self)
        }
    }

    override func drawInsertionPoint(
        in rect: NSRect,
        color: NSColor,
        turnedOn flag: Bool
    ) {
        guard flag else { return }
        var cursorRect = rect
        cursorRect.size.width = IslandLanguageInputStyle.cursorWidth
        cursorRect.origin.x = rect.midX - cursorRect.width / 2
        languageCursorColor.setFill()
        cursorRect.fill()
    }
}

private struct IslandLanguagePlaceholder: View {
    let startDate: Date

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            label("Search languages")
        } else {
            TimelineView(.periodic(from: startDate, by: IslandLanguageControl.placeholderIntervalSeconds / 10)) { context in
                label(IslandLanguageControl.placeholder(at: context.date.timeIntervalSince(startDate)))
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(IslandInk.color.opacity(0.42))
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct IslandLanguageFlagCloud: View {
    let options: [IslandLanguageOption]
    let selectedLanguage: AppLanguage?
    /// The id of the leading (neutral) option — "auto" for the input picker,
    /// "off" for the output picker. When `selectedLanguage` is nil, this
    /// option gets the selected highlight instead of always using "auto".
    let leadingOptionID: String
    let grid: IslandLanguagePickerLayout.Grid
    let isFiltering: Bool
    let isChoosingLanguageVariant: Bool
    let highlightedID: String?
    let onActivateOption: (IslandLanguageOption) -> Void
    let onHoverChip: (IslandLanguageHoveredChip) -> Void
    let onUnhoverChip: (String) -> Void

    var body: some View {
        let pinned = Array(options.prefix(grid.pinnedFrames.count))
        let scrolling = Array(
            options.dropFirst(pinned.count).prefix(grid.flagFrames.count)
        )
        let viewport = grid.viewport

        ZStack {
            ForEach(Array(pinned.enumerated()), id: \.element.id) { index, option in
                let frame = grid.pinnedFrames[index]
                chip(option, frame: frame)
                    .position(x: frame.midX, y: frame.midY)
            }

            // Flags never draw outside the drawer: rows beyond its height
            // scroll inside this clipped viewport, which also bounds hit-testing.
            // WHY: .project-docs/decisions/2026-11-28-language-picker-scrolls-inside-panel.md
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    FlagLayout(grid: grid) {
                        ForEach(Array(scrolling.enumerated()), id: \.element.id) { index, option in
                            chip(option, frame: grid.flagFrames[index])
                        }
                    }
                }
                .scrollDisabled(!grid.requiresScrolling)
                .scrollIndicators(grid.requiresScrolling ? .automatic : .hidden)
                .onChange(of: highlightedID, initial: true) { _, id in
                    if grid.requiresScrolling, let id { reader.scrollTo(id, anchor: .center) }
                }
            }
            .id(scrolling.map(\.id))
            .frame(width: viewport.width, height: viewport.height)
            .clipped()
            .contentShape(Rectangle())
            .position(x: viewport.midX, y: viewport.midY)
        }
    }

    private func chip(_ option: IslandLanguageOption, frame: CGRect) -> some View {
        IslandLanguageFlagChip(
            option: option,
            selected: isSelected(option),
            enlarged: isFiltering,
            showsLanguageLabel: isChoosingLanguageVariant,
            highlighted: highlightedID == option.id,
            action: {
                onActivateOption(option)
            },
            onHoverChange: { hovering, panelFrame in
                if hovering {
                    onHoverChip(IslandLanguageHoveredChip(id: option.id, frame: panelFrame))
                } else {
                    onUnhoverChip(option.id)
                }
            }
        )
        .frame(width: frame.width, height: frame.height)
        .id(option.id)
    }

    // Positioning each chip with .position makes each scroll target as tall
    // as the whole grid. Give the reader the actual sized cells instead.
    private struct FlagLayout: Layout {
        let grid: IslandLanguagePickerLayout.Grid

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            CGSize(width: grid.viewport.width, height: grid.contentHeight)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for (view, frame) in zip(subviews, grid.flagFrames) {
                let cell = grid.contentFrame(frame)
                view.place(at: CGPoint(x: bounds.minX + cell.minX, y: bounds.minY + cell.minY),
                           anchor: .topLeading, proposal: ProposedViewSize(cell.size))
            }
        }
    }

    private func isSelected(_ option: IslandLanguageOption) -> Bool {
        guard let selectedLanguage else {
            return option.id == leadingOptionID
        }
        return option.language?.code == selectedLanguage.code
    }
}

struct IslandLanguageHoveredChip: Equatable {
    let id: String
    let frame: CGRect
}

/// Name of the hovered language: a small capsule in the search field's
/// style, placed by `IslandLanguagePickerLayout.nameHintFrame`.
private struct IslandLanguageNameHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: IslandLanguagePickerLayout.nameHintFontSize, weight: .medium))
            .foregroundStyle(IslandInk.color.opacity(0.92))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, IslandLanguagePickerLayout.nameHintHorizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.black.opacity(0.78)))
            .overlay(Capsule().stroke(IslandInk.color.opacity(0.18), lineWidth: 0.8))
    }
}

private struct IslandLanguageFlagChip: View {
    let option: IslandLanguageOption
    let selected: Bool
    let enlarged: Bool
    let showsLanguageLabel: Bool
    let highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    let action: () -> Void
    /// Hover state with the chip's frame in the picker panel's space; sent
    /// again when the frame moves (scrolling) while hovered.
    let onHoverChange: (Bool, CGRect) -> Void

    @State private var hovering = false
    @State private var panelFrame: CGRect = .zero

    var body: some View {
        let usesCapsuleChrome = showsLanguageLabel
            || IslandLanguageFlagChipStyle.usesCapsuleChrome(for: option)

        let active = enabled && (focused || highlighted)
        let shape = RoundedRectangle(cornerRadius: usesCapsuleChrome ? 16 : 7, style: .continuous)
        let strength = selected ? (hovering ? 0.32 : 0.22) : hovering ? 0.16 : usesCapsuleChrome ? 0.08 : 0
        let border = active ? 0.92 : selected ? 0.48 : usesCapsuleChrome ? 0.08 : 0
        Button(action: action) {
            chipContent
                .scaleEffect(hovering && !reduceMotion ? IslandLanguageFlagChipStyle.hoverScale(for: option) : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(shape.fill(IslandInk.color.opacity(strength)))
                .overlay(shape.strokeBorder(IslandInk.color.opacity(border), lineWidth: active ? 1.2 : 0.7))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .focused($focused)
        .focusEffectDisabled()
        .opacity(enabled ? 1 : 0.45)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(IslandLanguagePickerPanel.coordinateSpaceName))
        } action: { frame in
            panelFrame = frame
            if hovering || active { onHoverChange(true, frame) }
        }
        .onHover { inside in
            hovering = inside && enabled
            onHoverChange((inside && enabled) || active, panelFrame)
        }
        .onChange(of: active) { _, value in onHoverChange(value || hovering, panelFrame) }
        .onChange(of: enabled) { _, value in if !value { hovering = false } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovering)
        .accessibilityLabel(IslandLanguageControl.nameHint(for: option))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private struct PressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.58 : 1)
        }
    }

    @ViewBuilder
    private var chipContent: some View {
        if showsLanguageLabel {
            Text(option.label)
                .font(.system(
                    size: IslandLanguageFlagChipStyle.variantLanguageFontSize,
                    weight: .medium
                ))
                .foregroundStyle(IslandInk.color.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.64)
        } else {
            // Emoji flags everywhere — uniform across the ~99-language
            // set (the bundled PNG flags only covered ~44 countries).
            Text(option.flag)
                .font(.system(
                    size: IslandLanguageFlagChipStyle.fontSize(for: option, enlarged: enlarged),
                    weight: .semibold
                ))
                .foregroundStyle(IslandInk.color.opacity(option.language == nil ? 0.82 : 1))
                .lineLimit(1)
                .minimumScaleFactor(0.64)
        }
    }
}

@MainActor
private enum IslandLanguageFlagAsset {
    private static let subdirectory = "LanguageFlags"
    private static var cache: [String: NSImage] = [:]

    static func image(for option: IslandLanguageOption) -> NSImage? {
        guard option.language != nil, let countryCode = option.countryCode else {
            return nil
        }

        let resourceName = IslandLanguageControl.flagAssetResourceName(
            forCountryCode: countryCode
        )
        if let cached = cache[resourceName] {
            return cached
        }

        guard let url = Bundle.main.url(
            forResource: resourceName,
            withExtension: "png",
            subdirectory: subdirectory
        ), let image = NSImage(contentsOf: url) else {
            return nil
        }

        image.isTemplate = false
        cache[resourceName] = image
        return image
    }
}


struct IslandDetachedHoverPanelBackground: View {
    /// Legacy material for macOS before 26 and builds with an older SDK.
    /// Modern hover surfaces use IslandHoverGlassSurfaceModifier on content.
    var cornerRadius: CGFloat = IslandDropModeControl.detachedPanelCornerRadius

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: cornerRadius,
            style: .continuous
        )
        glassBase(in: shape)
            .overlay(depthWash(in: shape))
            .overlay(alignment: .top) { topSpecular }
            .overlay(edgeLens(in: shape))
            .overlay(crispRim(in: shape))
            .clipShape(shape)
    }

    /// Keep the dark wash only on the legacy fallback. It sits over the
    /// material at legacyDarkLayerOpacity so the window underneath never
    /// reads through, blurred or not.
    // WHY: .project-docs/decisions/2026-10-17-native-hover-glass.md,
    // .project-docs/decisions/2026-11-21-history-backdrop-always.md
    private func glassBase(in shape: RoundedRectangle) -> some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(.black.opacity(IslandDetachedHoverPanelGlassStyle.legacyDarkLayerOpacity)))
    }

    /// Vertical darkening: the slab reads thicker toward the bottom.
    private func depthWash(in shape: RoundedRectangle) -> some View {
        shape.fill(
            LinearGradient(
                colors: [
                    Color.black.opacity(
                        IslandDetachedHoverPanelGlassStyle.depthWashTopOpacity
                    ),
                    Color.black.opacity(
                        IslandDetachedHoverPanelGlassStyle.depthWashBottomOpacity
                    ),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    /// Soft ceiling-light reflection hugging the top edge. Wider than the
    /// panel and mostly clipped away, so only a gentle dome of light shows.
    private var topSpecular: some View {
        Ellipse()
            .fill(
                Color.white.opacity(
                    IslandDetachedHoverPanelGlassStyle.specularOpacity
                )
            )
            .frame(height: IslandDetachedHoverPanelGlassStyle.specularHeight)
            .scaleEffect(x: 1.25)
            .blur(radius: IslandDetachedHoverPanelGlassStyle.specularBlurRadius)
            .offset(y: -IslandDetachedHoverPanelGlassStyle.specularHeight * 0.62)
    }

    /// Wide blurred inner stroke — the bent-light band of a real glass edge.
    private func edgeLens(in shape: RoundedRectangle) -> some View {
        shape
            .inset(by: IslandDetachedHoverPanelGlassStyle.lensStrokeWidth / 2)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(
                            IslandDetachedHoverPanelGlassStyle.lensStrokeTopOpacity
                        ),
                        Color.white.opacity(
                            IslandDetachedHoverPanelGlassStyle.lensStrokeBottomOpacity
                        ),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: IslandDetachedHoverPanelGlassStyle.lensStrokeWidth
            )
            .blur(radius: IslandDetachedHoverPanelGlassStyle.lensBlurRadius)
    }

    /// Crisp sub-pixel rim on the very edge — the facet cut.
    private func crispRim(in shape: RoundedRectangle) -> some View {
        shape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(
                        IslandDetachedHoverPanelGlassStyle.rimTopOpacity
                    ),
                    Color.white.opacity(
                        IslandDetachedHoverPanelGlassStyle.rimBottomOpacity
                    ),
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: IslandDetachedHoverPanelGlassStyle.rimWidth
        )
    }
}

private extension IslandPassiveTextWeight {
    var swiftUIFontWeight: Font.Weight {
        switch self {
        case .medium:
            return .medium
        }
    }
}

private extension KeycapContent {
    var islandInlineShortcutText: String {
        switch self {
        case .text(let value):
            return value
        case .symbol(let name, _):
            return name
        case .prefixedGlyph(let prefix, let glyph, _):
            return "\(prefix) \(glyph)"
        }
    }
}
