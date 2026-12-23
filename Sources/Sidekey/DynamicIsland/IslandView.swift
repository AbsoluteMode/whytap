import AppKit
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
    static func from(phase: AppPhase, agentPhase: AgentPhase) -> IslandState {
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
        activeSourceIsGoogle: Bool = false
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
                return .agentProcessing
            }
        }
    }
}

/// SwiftUI root for the Dynamic Island. The pill literally wraps the
/// macOS notch — orb on the LEFT of the notch, trigger area on the
/// RIGHT, hardware cutout in the middle (rendered as a spacer so the
/// black pill background appears continuous with the physical notch).
///
/// **State**:
/// - `isHovering` — hover-driven. The passive state shows rotating
///   two-line hints in the right band; hover reveals the two trigger
///   orbs and opens the lower Drop Mode control.
/// - Orb composition derives from `AppState.phase` + `AppState.agentPhase`
///   via `IslandState.from(...)`. No interactive cycle — the pill is a
///   view-of-state surface.
///
/// **Layout dimensions** are forwarded from `IslandPanel` (which reads
/// them off the selected screen — `IslandScreenResolver.currentDescriptor()`):
/// - `compactHeight` — pill height in compact state (= notch height,
///   clamped to `[24, 44]`).
/// - `compactWidth` — `leftSideWidth + notchWidth + rightSideWidth`.
/// - `notchWidth` — real notch cutout width or synthetic placeholder
///   on non-notched screens.
struct IslandView: View {

    /// Compact pill height (= clamped live menu-bar / notch height).
    let compactHeight: CGFloat

    /// Compact pill width on this screen.
    let compactWidth: CGFloat

    /// Width of the gap between the left and right panels — the literal
    /// notch cutout on notched screens, synthetic placeholder elsewhere.
    let notchWidth: CGFloat
    let edge: EdgeAnchor?
    let edgeWorkHeight: CGFloat
    let onEdgeChange: (EdgePresentation?) -> Void
    let previewRange: () -> ClosedRange<CGFloat>?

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
        notchWidth: CGFloat = IslandFrameLayout.syntheticNotchWidth,
        edge: EdgeAnchor? = nil,
        edgeWorkHeight: CGFloat = 600,
        onEdgeChange: @escaping (EdgePresentation?) -> Void = { _ in },
        previewRange: @escaping () -> ClosedRange<CGFloat>? = { nil },
        appState: AppState? = nil,
        onHoverChange: @escaping (Bool) -> Void = { _ in },
        onKeyboardFocusRequest: @escaping (Bool) -> Void = { _ in },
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
        self.notchWidth = notchWidth
        self.edge = edge
        self.edgeWorkHeight = edgeWorkHeight
        self.onEdgeChange = onEdgeChange
        self.previewRange = previewRange
        self.actions = resolvedActions
        self.onHoverChange = onHoverChange
        self.onKeyboardFocusRequest = onKeyboardFocusRequest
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
    /// Sequences the wing entrance: form grows empty → content fades in.
    @StateObject private var wingReveal = IslandWingRevealCoordinator()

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
    @State private var hoverPanelMode: IslandHoverPanelMode = .controls
    @State private var measuredEdgeContent: EdgeContentHeight?
    @State private var edgeDrawerSession = 0
    @State private var edgeLaunch: HoverTool?
    @State private var edgeLaunchGeneration = 0
    /// The drawer was opened by an explicit request (Settings -> Features
    /// Open/Edit, a tool's hotkey, a whytap link) while the eye hides hover.
    /// Until it closes, the pointer and keyboard keep it as usual.
    /// WHY: .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md
    @State private var explicitlyOpened = false
    /// While the pointer is still where the taller panel was, the hover zone keeps
    /// that height so the short Brightness strip does not close the drawer under it.
    @State private var hoverPanelHeightHold: CGFloat?
    /// Text entry holds the drawer open without taking focus on ordinary hover.
    @State private var hoverSearchFocused = false
    /// A brightness-key glance: the strip shows without keyboard focus and closes sooner.
    @State private var hoverPanelGlance = false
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
    /// The drawer's More tools section is open; it closes with the drawer.
    // WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md
    @State private var hoverMoreToolsExpanded = false

    /// Hover band height for a panel mode. History renders ~267pt of
    /// content (mode row + 5 visible rows + hint) — far taller than the
    /// default 145pt band — so the band grows with the mode. When a track is
    /// active the hover-gated player strip sits at the top of the band
    /// (between the island and the hover panel), so the band grows by the
    /// strip's height too (same precedent as History's tall band — see
    /// `historyHoverPanelHeight` / `onHoverPanelBandHeightChange`).
    static func hoverPanelHeight(
        for mode: IslandHoverPanelMode,
        musicActive: Bool,
        toolCount: Int = HoverLayoutStore.columns,
        moreTools: Int? = nil,
        pinnedCaseHeight: CGFloat? = nil,
        edge: Bool = false,
        edgeWorkHeight: CGFloat = 600,
        measured: EdgeContentHeight? = nil
    ) -> CGFloat {
        var base: CGFloat
        switch mode {
        case .controls:
            let limit = edge && moreTools != nil
                ? EdgeCommandLayout.moreRows(pinned: toolCount, music: musicActive, visibleHeight: edgeWorkHeight)
                : IslandHoverMoreToolsLayout.maxVisibleRows
            base = IslandDropModeControl.controlsHoverPanelHeight(toolCount: toolCount, moreTools: moreTools,
                                                                  edge: edge, moreRowLimit: limit)
        case .monitor, .notifications:
            base = IslandDropModeControl.controlsHoverPanelHeight(toolCount: toolCount)
        case .tasks:
            base = IslandDropModeControl.detachedPanelGap + TodoHoverView.contentHeight
        case .calendar:
            base = IslandDropModeControl.detachedPanelGap + CalendarHoverView.contentHeight
        case .history:
            base = IslandDropModeControl.historyHoverPanelHeight
        case .caseVault:
            base = IslandDropModeControl.detachedPanelGap + (pinnedCaseHeight ?? IslandCaseVaultStyle.panelHeight)
        case .brightness:
            base = IslandDropModeControl.detachedPanelGap + IslandBrightnessStrip.contentHeight
        case .languagePicker, .outputLanguagePicker:
            base = IslandDropModeControl.languagePickerHoverPanelHeight
        default:
            base = IslandDropModeControl.hoverPanelHeight
        }
        if edge {
            let gap = IslandDropModeControl.detachedPanelGap
            base = gap + mode.edgeHeight(base: base - gap, measured: measured)
        }
        return base + (musicActive
            ? IslandDropModeControl.musicStripHeight + IslandDropModeControl.musicStripBottomGap
            : 0)
    }

    /// `true` while the hover-gated player strip is shown — a track is active
    /// AND the island is hover-expanded. Drives the band growth and the
    /// strip insertion at the top of the hover drawer.
    private var showsHoverMusicStrip: Bool {
        isHoverExpanded && hoverNowPlaying != nil
    }

    /// Height of the rendered drawer for the current mode.
    private var visibleHoverPanelHeight: CGFloat {
        Self.hoverPanelHeight(
            for: hoverPanelMode,
            musicActive: hoverNowPlaying != nil,
            toolCount: hoverStore.slots.count,
            moreTools: moreToolsCount(for: hoverPanelMode),
            pinnedCaseHeight: appState.casePin?.panelHeight,
            edge: edge != nil, edgeWorkHeight: edgeWorkHeight, measured: measuredEdgeContent
        )
    }

    /// Rows in the expanded More section (only over the tool grid).
    private func moreToolsCount(for mode: IslandHoverPanelMode) -> Int? {
        hoverMoreToolsExpanded && mode == .controls ? hoverStore.unpinnedTools.count : nil
    }

    /// The drawer itself, below the gap or the music strip.
    private var hoverDrawerHeight: CGFloat {
        visibleHoverPanelHeight
            // Subtract the ACTUAL top gap used above (the music-strip case uses
            // the smaller `musicStripTopGap`), so the panel reclaims those pixels
            // and the VStack still sums to `visibleHoverPanelHeight`.
            - (showsHoverMusicStrip
                ? IslandDropModeControl.musicStripTopGap
                : IslandDropModeControl.detachedPanelGap)
            // Strip + the gap below it that separates the player card from this
            // panel (both counted into the band height), so the panel keeps full size.
            - (showsHoverMusicStrip
                ? IslandDropModeControl.musicStripHeight + IslandDropModeControl.musicStripBottomGap
                : 0)
    }

    /// Hover zone and host band: the drawer, or a still-held taller height.
    private var activeHoverPanelHeight: CGFloat {
        Self.heldHoverPanelHeight(visibleHoverPanelHeight, hold: hoverPanelHeightHold)
    }

    static func heldHoverPanelHeight(_ height: CGFloat, hold: CGFloat?) -> CGFloat {
        max(height, hold ?? 0)
    }

    /// Playback for the COMPACT right-band wing — eye-INDEPENDENT. The wing is
    /// an always-on "a track is playing" indicator, so the "Hide Hover and
    /// Music" eye must not remove it (only the hover player widget is hidden).
    private var compactNowPlaying: NowPlayingSnapshot? {
        IslandMusicRouting.compactWingNowPlaying(
            appState.nowPlaying,
            hoverWidgetsHidden: displayPreferences.hideIslandHoverWidgets
        )
    }

    /// Playback for the HOVER player widget (the card between the island and the
    /// hover drawer) — gated by the "Hide Hover and Music" eye.
    private var hoverNowPlaying: NowPlayingSnapshot? {
        guard !isCasePinned else { return nil }
        return IslandMusicRouting.hoverWidgetNowPlaying(
            appState.nowPlaying,
            hoverWidgetsHidden: displayPreferences.hideIslandHoverWidgets
        )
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
    /// the rest of the view tree (background, camera chrome, hover-callback)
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

    /// A small local reveal for the right-side hover controls and lower
    /// Drop Mode panel.
    private static let hoverMotion = Animation.spring(response: 0.24, dampingFraction: 0.82)
    private static let widthGrowth = Animation.spring(response: 0.32, dampingFraction: 0.9)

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

    /// Animation for the passive-hint priority gate. Hiding is INSTANT
    /// (`nil`): the agent recording face inserts with `.transition(.identity)`
    /// in the same band, so an animated hint fade would overlap the already
    /// visible "listening…" — and that fade advances on the main thread,
    /// which dictation start keeps busy, stretching the half-faded overlap to
    /// hundreds of ms. Revealing the hints back animates normally.
    static func passiveHintGateAnimation(hasPriorityRightState: Bool) -> Animation? {
        hasPriorityRightState ? nil : hoverMotion
    }

    /// Animation for the hover drawer's expand/collapse and panel-mode swap.
    /// The mouse path animates with the standard `hoverMotion`; a hotkey-driven
    /// (programmatic) expansion renders instantly — replaying the hover-in
    /// motion for a keyboard action reads as a stray flicker.
    static func hoverExpansionAnimation(programmatic: Bool) -> Animation? {
        programmatic ? nil : hoverMotion
    }

    /// `true` while the compact pill should be faded to the bare notch after
    /// the idle timeout (`AppState.idleVisibility == .hiddenIdle`, spec §1). The
    /// engine only reaches this with every blocker clear, so no agent / meeting
    /// / notification / update surface is ever mid-fade.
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
        IslandState.from(phase: appState.phase, agentPhase: appState.agentPhase)
    }

    private var orbMode: VoiceOrbMode {
        islandState.orbMode(
            phase: appState.phase,
            agentPhase: appState.agentPhase,
            activeSourceIsGoogle: agentFlow.activeSourceIsGoogle
        )
    }

    /// Drop flow uses the live audio meter buffer; everything else
    /// shows a quiet orb (`[]` means `audioEnergy = 0` inside
    /// `VoiceOrbView`).
    private var orbLevels: [Float] {
        islandState == .listening ? appState.audioLevels : []
    }

    // WHY: docs/decisions/2026-10-19-case-secrets-broker.md (2026-10-20 simplification)
    static func menuStaysOpen(_ mode: IslandHoverPanelMode, glance: Bool) -> Bool {
        mode != .controls && !glance
    }

    private var holdsHoverMenu: Bool {
        Self.menuStaysOpen(hoverPanelMode, glance: hoverPanelGlance)
            || (edge != nil && explicitlyOpened && !hoverPanelGlance)
    }

    private var isCasePinned: Bool { appState.casePin != nil }

    private var edgePresentation: EdgePresentation? {
        guard let edge else { return nil }
        let request = appState.meetingSuggestionActive || appState.caseCardAttached
            || appState.caseApprovalActive || appState.layoutSwitchCardAttached
        let active = isHoverExpanded || agentFlow.isActive || islandState != .idle
            || appState.phase == .deliveryFailed || appState.caseDecision != nil
            || appState.meetingImportStatus != nil || appState.updateAvailable != nil
            || appState.justUpdatedVersion != nil
        let standaloneAnswer = canShareAnswer && !isHoverExpanded
        let dictating = orbMode == .dropVoice || orbMode == .dropProcessing
        let agentVoice = !agentFlow.answerPanelVisible && (islandState == .listening
            || appState.agentPhase == .transcribing || agentFlow.agentActing)
        let composing = visibleWing == .composing && !isCasePinned
        let inputMode = !isHoverExpanded && (dictating || agentVoice || composing) ? orbMode : nil
        let tools = isHoverExpanded && !isCasePinned && (visibleWing == .hidden || canShareAnswer)
            && appState.meetingImportStatus == nil && appState.updateAvailable == nil && appState.caseDecision == nil
        let canOpen = !isHoverExpanded && (!active || standaloneAnswer || inputMode != nil)
        let timer = appState.meetingRecordingActive && (agentFlow.isActive || inputMode != nil || request || tools || isCasePinned)
        return EdgePresentation(
            fan: canOpen || tools ? EdgeFanStatus(permitsHover: !tools && !request && !displayPreferences.hideIslandHoverWidgets,
                                         recording: appState.meetingRecordingActive, dimmed: isIdleHidden && !request,
                                         voice: inputMode, closesAnswer: standaloneAnswer, hasRequest: request,
                                         drawerOpen: tools, command: tools ? hoverPanelMode.edgeTool
                                            : (standaloneAnswer || request || inputMode != nil ? nil : edgeLaunch), dropMode: dropMode) : nil,
            showsIsland: agentFlow.answerPanelVisible || (active && inputMode == nil),
            wide: false,
            leading: edge.opensRight && !agentFlow.isActive && !isCasePinned,
            fullToolsHeight: tools && hoverPanelMode == .controls && hoverMoreToolsExpanded
                ? Self.hoverPanelHeight(for: .controls, musicActive: hoverNowPlaying != nil, toolCount: hoverStore.slots.count,
                                        moreTools: hoverStore.unpinnedTools.count, edge: true, edgeWorkHeight: edgeWorkHeight)
                    - IslandDropModeControl.detachedPanelGap
                : 0,
            feedback: EdgeFeedback(mode: dropModeStatus, keyboard: layoutSwitchStatus,
                                   elapsed: timer ? IslandMeetingRecordingSlot.formattedElapsed(appState.meetingRecordingDuration) : nil,
                                   paused: timer && appState.meetingRecordingPaused, smartOnly: edgeLaunch == .outputLang)
        )
    }

    private var canShareAnswer: Bool {
        edge != nil && agentFlow.answerPanelVisible && visibleWing == .answerControls
            && agentFlow.responseStoreForViews.actionablePermission == nil
            && agentFlow.responseStoreForViews.approvalFeedback == nil
    }

    /// A launch glyph acknowledges intent, never the result of an external action.
    /// Screenshot capture and Quit must not add another visible surface.
    private func showEdgeLaunch(_ tool: HoverTool?) {
        edgeLaunchGeneration += 1
        edgeLaunch = tool
        guard let tool else { return }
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
            if appState.meetingRecordingActive { actions.stopMeetingRecording() }
            else { actions.toggleMeetingRecord() }
        default:
            showEdgeLaunch(tool == .quit ? nil : tool)
            effect.invoke(on: actions)
        }
    }

    private func openEdgeTarget(_ target: EdgeFanTarget) {
        guard let fan = edgePresentation?.fan, fan.voice == nil else { return }
        if fan.drawerOpen {
            if target == .orb { dismissHoverMenu() }
            return
        }
        if target == .closeAnswer {
            if canShareAnswer { cancelAgentFlow() }
            return
        }
        guard !fan.hasRequest else { return }
        var destination: IslandHoverPanelMode = target == .add ? .edgeShortcuts : .controls
        let mode = actions.currentDropMode()
        hoverHitBridge.edgeWantsSearch = target == .orb
        showEdgeLaunch(nil)
        if case .tool(let tool) = target {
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

    private func dismissHoverMenu() {
        guard !isCasePinned, !appState.screenshotPreparing else { return }
        guard hoverPanelMode != .caseVault || !caseViewModel.isSystemInteractionActive else { return }
        guard hoverPanelMode != .calendar || !appState.calendarHoverConnectionActive else { return }
        closeDrawer()
    }

    private func closeDrawer() {
        // Release an in-flight recorder before deciding whether the drawer
        // can close. Otherwise clicking the ring can leave its input captured.
        if edge != nil && hoverHitBridge.holdsDrawer { hoverHitBridge.setEnabled(false) }
        appState.dropTargetsHoverEditor = false
        hoverPanelMode = .controls
        hoverSearchFocused = false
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
        // Union the mouse-hover signal with programmatic expansion (a Hover-slot
        // ⌥N press — D4), then gate the result on the policy so neither path
        // forces the drawer open during a meeting suggestion / agent flow.
        isCasePinned || Self.hoverDrawerShown(
            eyeHidesHover: displayPreferences.hideIslandHoverWidgets,
            explicitlyOpened: explicitlyOpened,
            programmaticExpansion: appState.programmaticHoverExpansion,
            pointerOrFocusHolds: isHovering || hoverSearchFocused || hoverVocabularyFocused || holdsHoverMenu
                || hoverHitBridge.holdsDrawer,
            policyAllows: IslandHoverPolicy.allowsExpansion(
                meetingSuggestionActive: appState.meetingSuggestionActive,
                meetingRecordingActive: appState.meetingRecordingActive,
                agentFlowActive: agentFlow.blocksHoverDrawer(dropTargetsDrawer: appState.dropTargetsHoverEditor)
                    && !(canShareAnswer && explicitlyOpened),
                caseApprovalActive: appState.caseApprovalActive || appState.layoutSwitchCardAttached
            )
        )
    }

    /// Whether the hover drawer shows. The eye ("Hide Hover and Music") hides
    /// only the drawer appearing under the mouse (and the music strip): an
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

    private var meetingRecordingSnapshot: IslandMeetingRecordingSnapshot? {
        guard appState.meetingRecordingActive, !appState.meetingSuggestionActive else {
            return nil
        }
        return IslandMeetingRecordingSnapshot(
            duration: appState.meetingRecordingDuration,
            levels: appState.meetingRecordingLevels,
            isPaused: appState.meetingRecordingPaused
        )
    }

    /// Total width the island occupies including the left morph slot. The
    /// slot is reserved PERMANENTLY (`+ leftNotificationWidth`), whether or
    /// not a notification is on screen, so the island content never resizes
    /// when the pill appears/disappears — only the pill's own `.transition`
    /// plays. The empty slot is transparent and the reserved width sits to
    /// the LEFT; the island content stays trailing-aligned (pinned to the
    /// notch), so the island visually stays put. Reserving the width here
    /// (and permanently in `IslandPanel`'s window frame) is what kills the
    /// curve-mismatch jitter that used to come from animating two frames on
    /// different curves.
    private var outerWidth: CGFloat {
        compactWidth + IslandHoverPanelHitZone.leftHostReservation(compactWidth: compactWidth)
            + (agentFlow.isActive ? IslandFrameLayout.rightAgentZoneWidth : 0)
    }

    /// Full SwiftUI content height. Matches the host window: the expanded
    /// (hover-panel) height plus, while the agent flow is active, the
    /// downward answer-panel zone (`agentWingGap + agentAnswerZoneHeight`).
    /// Growing in lockstep with the window keeps the content top-pinned —
    /// a shorter content frame would let SwiftUI center it vertically and
    /// drop the island below the menu bar.
    private var outerHeight: CGFloat {
        compactHeight + IslandDropModeControl.hoverPanelHeight
            + (agentFlow.isActive
                ? IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight
                : 0)
            // The player strip is no longer an always-on structural row; it
            // is hover-gated, living at the top of the hover drawer between
            // the island and the hover panel. The drawer's own
            // `activeHoverPanelHeight` (which grows by `musicStripHeight`
            // while a track is active) drives the islandStack frame, so no
            // unconditional growth is needed here. The permanent host window
            // frame reserves ample downward room (agent answer zone), so the
            // taller expanded band never clips.
    }

    /// Coarse identity of the current wing face — ignores the live
    /// transcript string so the body's layout animation fires on face
    /// transitions (hidden ↔ recording ↔ composing ↔ acting ↔ failed) but
    /// NOT on every recording delta.
    private var visibleWing: IslandAgentFlowStore.Wing {
        agentFlow.visibleWing(edge: edge != nil)
    }

    private var wingFaceID: Int {
        switch visibleWing {
        case .hidden: return 0
        case .recording: return 1
        case .composing: return 2
        case .editHint: return 8
        case .acting: return 3
        case .failed: return 4
        case .answerControls: return 5
        case .deliveryFailed: return 6
        case .actionCompleted: return 7
        }
    }

    /// The part that fits in the compact band's width is drawn there; the
    /// remainder extends the right edge of the capsule.
    private var activeWingFaceWidth: CGFloat { isCasePinned ? 0 : agentFlow.visibleWingWidth(edge: edge != nil) }

    /// How far the single island surface stretches RIGHTWARD for the current
    /// face — only the face's overflow past the right band
    /// (`agentWingExtension(faceWidth:)`), `0` when no wing is shown or the
    /// face fits inside the band. Mirrors `IslandPanel`'s wing-extension
    /// mapping (the hit-test side) so the rendered black surface and the hit
    /// zones stay in lockstep. The growth animates via the body's
    /// `wingFaceID` spring.
    private var activeWingExtension: CGFloat {
        IslandFrameLayout.agentWingExtension(faceWidth: activeWingFaceWidth)
    }

    /// `true` while the acting slot is showing. The acting label is the live
    /// progress narration, which changes rapidly; springing the wing width on
    /// every label swap makes the wing shake, so the width snaps instantly
    /// while acting (the label cross-fades in place) instead of springing.
    private var wingIsActing: Bool {
        if case .acting = agentFlow.wing { return true }
        return false
    }

    /// Snap (don't spring) the wing width when content drives rapid width
    /// changes: live narration, the recording ticker's frame-by-frame reveal,
    /// and the composer once text is being typed. The composer's content lives
    /// in a separate, instantly-resized panel (`IslandAgentComposerPanel`), so a
    /// springing black capsule would trail the typed text and briefly leak it
    /// past the capsule edge onto the desktop. An empty composer still springs
    /// OPEN to the placeholder floor — only the per-keystroke grow snaps.
    private var wingSnapsWidth: Bool {
        if wingIsActing { return true }
        if case .recording(let transcript) = agentFlow.wing { return !transcript.isEmpty }
        if case .composing = agentFlow.wing { return !agentFlow.composingText.isEmpty }
        return false
    }

    @Environment(\.accessibilityReduceMotion) private var reduceRecordingWidthMotion

    private var wingWidthAnimation: Animation? {
        if wingSnapsWidth { return nil }
        if case .recording = agentFlow.wing, reduceRecordingWidthMotion { return nil }
        return Self.widthGrowth
    }

    var body: some View {
        // Top-trailing ZStack so the island row stays pinned to the notch
        // while the agent answer column hangs below it. When the agent flow
        // is inactive this is a single child (`islandRow`) at the exact
        // prior size — bit-for-bit the previous trailing-aligned layout.
        ZStack(alignment: .topTrailing) {
            islandRow

            if agentFlow.answerPanelVisible && !isCasePinned {
                agentAnswerLayer
            }
        }
        .frame(width: outerWidth, height: outerHeight, alignment: .topTrailing)
        .environment(\.islandEdgeStyle, edge != nil)
        .environment(\.islandEdgeAnchor, edge ?? EdgeAnchor(side: .right, fraction: 0.5))
        .allowsHitTesting(edgePresentation?.showsIsland != false)
        .accessibilityHidden(edgePresentation?.showsIsland == false)
        .onChange(of: edgePresentation, initial: true) { _, presentation in
            onEdgeChange(presentation)
        }
        .onReceive(hoverHitBridge.edgeActions, perform: openEdgeTarget)
        // The separate Edge composer owns focus even when there is no compact
        // row. Don't mount a second, invisible recording ticker just for this.
        .onChange(of: visibleWing == .composing && !isCasePinned, initial: true) { _, wantsFocus in
            if edge != nil { onAgentKeyboardFocusChange(wantsFocus) }
        }
        // Animate the wing's APPEARANCE and FACE changes (recording ->
        // acting -> …), not every transcript partial. `wingFaceID` collapses
        // `.recording(transcript:)` to a single token so the live ticker
        // doesn't re-trigger the layout spring on each delta.
        .animation(edge == nil ? Self.hoverMotion : nil, value: wingFaceID)
        // The ticker already paces the recording width. A second animation
        // would continuously restart and lag behind the emerging letters.
        .animation(edge == nil ? wingWidthAnimation : nil, value: activeWingFaceWidth)
        .animation(edge == nil ? Self.hoverMotion : (reduceRecordingWidthMotion ? nil : EdgeCommandMotion(.history).animation),
                   value: agentFlow.answerPanelVisible)
        // Strip slides in / out with the same reveal spring as the rest of
        // the island when a track starts / stops (height + transition).
        .animation(edge == nil ? Self.hoverMotion : nil, value: appState.nowPlaying != nil)
        .transaction { transaction in
            if edge != nil && reduceRecordingWidthMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        // Form-then-content sequencing: flag the coarse hidden↔visible edge
        // (NOT transcript partials — wingFaceID collapses those) so the
        // reveal coordinator can hold the face at opacity 0 while the form
        // grows, then fade it in (see `IslandWingRevealCoordinator`).
        .onChange(of: wingFaceID != 0, initial: true) { _, visible in
            wingReveal.wingVisibilityChanged(visible)
        }
        // Pin the (smaller-than-window) content box to the window's
        // top-leading corner. The window is PERMANENTLY agent-sized and owns
        // its frame (`host.sizingOptions = []` — the hosting view no longer
        // shrink-wraps the window to the content). Without an explicit
        // anchor the hosting view would CENTER a fixed-size root in the
        // larger bounds, drifting the island off the notch. Top-leading is
        // the stable corner: the window's left edge is the notification
        // zone's left edge and its top is the screen top, in every state —
        // so the capsule cannot move when `outerWidth`/`outerHeight` grow
        // for the agent (the box grows rightward/downward only).
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        // Critical: without `.ignoresSafeArea()` the NSHostingView
        // applies the screen's safeAreaInsets to its SwiftUI content,
        // pushing the pill BELOW the notch (we want it AT the notch).
        // `NSPrefersDisplaySafeAreaCompatibilityMode = false` in
        // Info.plist enables modern safe-area semantics; this modifier
        // is the per-view opt-out for those semantics.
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
            // Idle auto-hide (spec §1/§5): fade the whole compact pill — orb
            // strip, passive hints, right band AND the black camera surface — to
            // the bare notch after the idle timeout. `.opacity(0)` keeps the
            // layout/frame intact, so the window never moves (§1.2); the pill
            // simply becomes invisible + click-through (the panel drops its
            // compact hit-rect in `.hiddenIdle`). Direction-aware timing: slower
            // settle out, snappier wake in. The engine only reaches `.hiddenIdle`
            // with every blocker clear, so no meeting / update / agent surface is
            // ever mid-fade.
            islandStack
                .opacity(isIdleHidden ? 0 : 1)
                .animation(idleFadeAnimation, value: isIdleHidden)

            if agentFlow.isActive {
                agentWingZone
            }
        }
        .frame(
            width: outerWidth,
            height: compactHeight + IslandDropModeControl.hoverPanelHeight,
            // .topTrailing, NOT .top: when no notification pill is present
            // the left morph slot's `if let` branch is empty, so its
            // `.frame(width: leftNotificationWidth)` never materializes and
            // the HStack does NOT fill `outerWidth`. A plain `.top` then
            // CENTERS the underfilled row and drags the island ~150pt left
            // of the notch; trailing pins the capsule (and the agent wing
            // zone, which the hit zones expect right-anchored) to the
            // window's right edge regardless of slot materialization.
            alignment: .topTrailing
        )
        // ROO-221: dedicated transaction so the notification pill's `.transition`
        // plays deterministically even while the island rebuilds during Drop.
        // Deleted in 5521636 (hover redesign); without it the pill is lost when
        // a notification arrives mid-dictation. Do not remove.
        // Critical: without `.ignoresSafeArea()` the NSHostingView
        // applies the screen's safeAreaInsets to its SwiftUI content,
        // pushing the pill BELOW the notch (we want it AT the notch).
        // `NSPrefersDisplaySafeAreaCompatibilityMode = false` in
        // Info.plist enables modern safe-area semantics; this modifier
        // is the per-view opt-out for those semantics.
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
            panelWidth: edge == nil ? compactWidth : EdgeAnchor.answerWidth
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
        .padding(.top, compactHeight + IslandFrameLayout.agentWingGap)
        // Trailing pad = the full wing zone, so the card's right edge lands on
        // the pill's right edge. With the card sized to the pill width, that
        // centres it under the notch — matching `IslandAgentHitZones.answerRect`.
        .padding(.trailing, IslandFrameLayout.rightAgentZoneWidth)
        .offset(x: isHoverExpanded ? edge?.answerOffset(compactWidth: compactWidth) ?? 0 : 0)
        .frame(
            width: outerWidth,
            height: outerHeight,
            alignment: .topTrailing
        )
        .transition(edge.map {
            EdgeCommandMotion(.history).transition(from: $0.side, reduced: reduceRecordingWidthMotion)
        } ?? .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
        ))
    }

    /// The left morph slot is reserved but empty: keeping the width constant
    /// is what stops the island content from re-laying-out when the window
    /// frame changes (see `outerWidth`).
    @ViewBuilder
    private var notificationSlot: some View {
        EmptyView()
    }

    /// The island proper (camera body + compact row + hover panel). Extracted
    /// from `body` so the left morph slot can sit beside it in an `HStack`.
    private var islandStackContent: some View {
        let narrow = edgePresentation?.wide == false
        let rowWidth = narrow ? compactWidth - notchWidth : compactWidth
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                IslandCompactRow(
                    compactHeight: compactHeight,
                    notchWidth: narrow ? 0 : notchWidth,
                    orbMode: orbMode,
                    orbLevels: orbLevels,
                    agentPhase: appState.agentPhase,
                    showsTriggerOrbs: isHoverExpanded,
                    meetingSuggestionDeadline: appState.meetingSuggestionActive
                        ? appState.meetingSuggestionDeadline
                        : nil,
                    meetingRecording: meetingRecordingSnapshot,
                    meetingImport: appState.meetingImportStatus,
                    updateAvailable: appState.updateAvailable,
                    updateHitBridge: hoverHitBridge,
                    justUpdatedVersion: appState.justUpdatedVersion,
                    onJustUpdatedDismiss: {
                        appState.updateController?.dismissJustInstalledIndicator()
                    },
                    dropModeStatus: edge == nil ? dropModeStatus : nil,
                    layoutSwitchStatus: edge == nil ? layoutSwitchStatus : nil,
                    agentFlowActive: agentFlow.isActive || isCasePinned,
                    caseDecision: appState.caseDecision,
                    nowPlaying: compactNowPlaying,
                    showsHideButton: isHovering && !isCasePinned,
                    islandHoverWidgetsHidden: displayPreferences.hideIslandHoverWidgets,
                    onToggleIslandHoverWidgets: {
                        displayPreferences.hideIslandHoverWidgets.toggle()
                    },
                    actions: actions
                )
                .frame(width: rowWidth, height: compactHeight, alignment: .top)
                // Pill body: a SINGLE flat-black surface, merging with the
                // hardware notch without an extra rim. Top corners are square
                // (flush with the screen edge); the bottom corners round
                // slightly, like a camera cutout. Drawn as a `.background`
                // (not a ZStack child) so it can stretch RIGHTWARD past the
                // compact frame when the agent is active WITHOUT widening the
                // compact row's layout — `alignment: .leading` pins it to the
                // capsule's left edge, so the camera never moves; only the
                // right edge and its rounded bottom-trailing corner travel as
                // the island grows. The agent phase content is laid over the
                // extension below, so there is no separate wing background and
                // no hairline seam: the island reads as one shape growing.
                // (The hover panel remains a separate detached drawer below —
                // see the `isHoverExpanded` block.)
                .background(alignment: .leading) {
                    // Static host frame at the WIDEST form — only the
                    // CAShapeLayer's path inside morphs, so width growth is
                    // pure render-server work (see `IslandCameraSurface`).
                    if edge != nil {
                        Capsule().fill(.black)
                            .frame(width: rowWidth + activeWingExtension, height: compactHeight)
                    } else {
                        IslandCameraSurface(
                            compactWidth: compactWidth,
                            compactHeight: compactHeight,
                            // A card attached below (meeting nudge, harness
                            // prompt or its confirmation) squares the bottom so
                            // both read as one surface.
                            meetingSuggestionActive: !isCasePinned && (appState.meetingSuggestionActive
                                || appState.caseCardAttached
                                || appState.layoutSwitchCardAttached),
                            trailingExtension: activeWingExtension,
                            // Use the same width as the content clip for each
                            // ticker frame or rapidly changing label or input.
                            animatesWidthChange: !wingSnapsWidth
                        )
                        .frame(
                            width: IslandFrameLayout.mergedCapsuleWidth(
                                compactWidth: compactWidth,
                                extension: IslandFrameLayout.agentWingExtension(
                                    faceWidth: IslandFrameLayout.agentWingComposingWidth
                                )
                            ),
                            height: compactHeight,
                            alignment: .leading
                        )
                    }
                }
                .frame(width: rowWidth, alignment: .leading)
                .contentShape(Rectangle())
                .onHover { hovering in
                    let next = hovering && edgePresentation?.showsIsland != false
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
                .frame(width: compactWidth, alignment: edgePresentation?.leading == true ? .leading : .trailing)
                // Agent phase content (waveform / ticker / pulse / text field)
                // drawn INSIDE the stretched surface. It BEGINS in the right
                // band (where the passive hints begin — just past the notch
                // gap) and runs into the rightward extension, so the dead
                // black gap between the notch and the content is gone.
                // Applied AFTER the compact pill's `contentShape`/`onHover` so
                // the wing's own interactivity (composing TextField clicks,
                // routed via the AppKit `IslandAgentHitZones.wingRect`) stays
                // fully independent of the pill's rectangular hover shape —
                // exactly as when the wing was a separate sibling.
                //
                // Right-aligned to the STRETCHED form's right edge: the
                // leading-anchored face (laid out at `activeWingFaceWidth`) is
                // offset by `compactWidth + extension - faceWidth`. For every
                // face ≥ the band width this resolves to `compactWidth -
                // agentWingInCapsuleWidth` = band-left, so the content's left
                // edge sits exactly at the end of the notch gap (never under
                // the notch) and its right edge meets the form's right edge.
                // The short `.opacity` fade reads as the island filling in;
                // the width pop rides the body's `wingFaceID` spring.
                .overlay(alignment: .leading) {
                    // The clip container lives UNCONDITIONALLY (even with no
                    // wing) so its width is always an animatable change on an
                    // EXISTING view — riding the same springs as the black
                    // surface. With the clip inside the `if`, the freshly
                    // inserted face arrived at its FINAL width in frame one
                    // while the surface was still springing wider:
                    // "listening…" floated over the wallpaper past the
                    // island's edge, then the field caught up.
                    ZStack(alignment: .topLeading) {
                        if let pin = appState.casePin {
                            IslandCaseCloseButton(height: compactHeight, close: { appState.closeCasePin(pin.id) },
                                                  pressed: appState.caseClosePressed)
                                .offset(x: compactWidth - IslandFrameLayout.rightSideWidth)
                                .transition(.identity)
                        } else if visibleWing != .hidden && edgePresentation?.showsRow != false {
                            IslandAgentWingView(
                                wing: visibleWing,
                                faceWidth: activeWingFaceWidth,
                                activityLabel: agentFlow.activityLabel,
                                recordingProviderBrand: agentFlow.recordingProviderBrand,
                                height: compactHeight,
                                onComposingFocusChange: onAgentKeyboardFocusChange,
                                feedback: agentFlow.responseStoreForViews.approvalFeedback,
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
                            // The surface LEADS, the content FOLLOWS: the
                            // form grows EMPTY, then the face fades in
                            // (`IslandWingRevealCoordinator`). Explicit state
                            // — not a `.transition` — so no transaction can
                            // re-time it into a half-clipped "listenin|"
                            // frame; the first ~70pt of every face sit inside
                            // the COMPACT capsule where the travelling clip
                            // edge can never hide them anyway.
                            .opacity(wingReveal.revealed ? 1 : 0)
                            .transition(.identity)
                        }
                    }
                    // Clip the face to the SAME shape the black surface
                    // (`IslandCameraSurface`) is drawing this frame — same
                    // width formula, same radii, same transaction — so face
                    // content can never paint past the island's edge, no
                    // matter how the insertion and the width springs
                    // interleave (or stall on a busy main thread).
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
                    .allowsHitTesting(isCasePinned || agentFlow.wing != .hidden)
                }

                .opacity(edgePresentation?.showsRow == false ? 0 : 1)
                .allowsHitTesting(edgePresentation?.showsRow != false)
                .accessibilityHidden(edgePresentation?.showsRow == false)

                if isHoverExpanded {
                    VStack(spacing: 0) {
                        // Transparent gap between the island and the detached
                        // drawer. Kept INSIDE the panel's hover/hit zone so the
                        // cursor can travel island -> gap -> tiles without the
                        // expansion collapsing mid-traverse. When the music
                        // strip is shown it uses a smaller `musicStripTopGap`
                        // so the strip sits tighter under the island; the
                        // hover panel below absorbs the reclaimed pixels (its
                        // frame subtracts the same gap), so the total drawer
                        // height stays `activeHoverPanelHeight`.
                        Color.clear
                            .frame(height: showsHoverMusicStrip
                                ? IslandDropModeControl.musicStripTopGap
                                : IslandDropModeControl.detachedPanelGap)

                        // Hover-gated Now Playing player strip. Lives in the
                        // gap region BETWEEN the compact island and the hover
                        // panel — at the top of the drawer, above the panel.
                        // Present ONLY while hover-expanded AND a track is
                        // active. Its transport buttons are hit-testable
                        // through the existing hover band-height plumbing
                        // (the band grows by `musicStripHeight` while a track
                        // is active — see `hoverPanelHeight(for:musicActive:)`),
                        // so no dedicated always-on hit zone is needed.
                        if let nowPlaying = hoverNowPlaying {
                            IslandMusicStripView(
                                snapshot: nowPlaying,
                                width: compactWidth,
                                hovered: appState.hoveredMusicTransport,
                                onPrevious: actions.musicPrevious,
                                onPlayPause: actions.musicPlayPause,
                                onNext: actions.musicNext
                            )
                            .frame(
                                width: compactWidth,
                                height: IslandDropModeControl.musicStripHeight,
                                alignment: .top
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))

                            // Gap separating the player card from the controls
                            // panel below so they read as two distinct floating
                            // cards (they used to sit flush, rounded corners
                            // colliding). The band height accounts for this gap
                            // (`hoverPanelHeight(for:musicActive:)`), so the panel
                            // keeps its full size — only the drawer grows.
                            Color.clear
                                .frame(height: IslandDropModeControl.musicStripBottomGap)
                        }

                        IslandDropModeHoverPanel(
                            panelWidth: compactWidth,
                            mode: dropMode,
                            selectedLanguage: selectedLanguage,
                            targetLanguage: targetLanguage,
                            meetingRecordingActive: appState.meetingRecordingActive,
                            panelMode: $hoverPanelMode,
                            moreToolsExpanded: $hoverMoreToolsExpanded,
                            hoverHitBridge: hoverHitBridge,
                            onSearchFocusChange: { focused in
                                hoverSearchFocused = focused
                                if focused, edge != nil, explicitlyOpened {
                                    // The search field now holds the drawer until Escape or blur.
                                    appState.programmaticHoverExpansion = false
                                }
                                onKeyboardFocusRequest(
                                    isHoverExpanded && Self.panelWantsKeyboardFocus(
                                        hoverPanelMode, searchFocused: focused, glance: hoverPanelGlance
                                    )
                                )
                                onHoverChange(isHoverExpanded)
                            },
                            onVocabularyFocusChange: { focused in
                                guard hoverPanelMode == .vocabularyEditor else { return }
                                hoverVocabularyFocused = focused
                                if !focused, edge == nil {
                                    hoverPanelMode = .controls
                                    appState.programmaticHoverExpansion = false
                                    onKeyboardFocusRequest(hoverSearchFocused)
                                }
                                onHoverChange(isHoverExpanded)
                            },
                            onSearchWillActivate: { tool in
                                // Preserve keyboard-opened inline tools after search releases key focus.
                                if HoverSlotRouter.effect(for: tool).requiresExpansion {
                                    appState.programmaticHoverExpansion = true
                                }
                            },
                            hoverStore: hoverStore,
                            hotkeys: HotkeyPreferences.shared,
                            vocabularyViewModel: vocabularyViewModel,
                            fillerViewModel: fillerViewModel,
                            caseViewModel: caseViewModel,
                            casePin: $appState.casePin,
                            caseShortcutState: appState,
                            onCaseBusyChange: { appState.caseEditorBusy = $0 },
                            onToggle: {
                                // The tile's write happens first, outside the animation; the
                                // visible switch then animates explicitly.
                                let next = actions.toggleDropMode(.island)
                                switchDropMode(to: next)
                            },
                            onOpenSettings: actions.openSettings,
                            onOpenHotkeys: actions.openHotkeys,
                            onOpenHistory: actions.openHistory,
                            historyCards: actions.historyCards,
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
                            onOpenNotes: actions.openMeetings,
                            onOpenMonitor: actions.openMonitor,
                            onOpenCalendar: actions.openCalendar,
                            onOpenTranslate: actions.openTranslate,
                            onOpenSubtitles: actions.openSubtitles,
                            onOpenHelpCenter: actions.openHelpCenter,
                            onOpenScreenshot: actions.openScreenshot,
                            onOpenHelp: actions.openHelp,
                            onQuit: actions.quitApplication,
                            onToggleMeetingRecord: actions.toggleMeetingRecord,
                            onEdgeAction: edge == nil ? nil : performEdgeAction,
                            edgeSession: edgeDrawerSession,
                            moreRowLimit: edge == nil ? IslandHoverMoreToolsLayout.maxVisibleRows
                                : EdgeCommandLayout.moreRows(pinned: hoverStore.slots.count, music: hoverNowPlaying != nil,
                                                             visibleHeight: edgeWorkHeight),
                            onSelectLanguage: { language in
                                selectedLanguage = language
                                actions.setLanguage(language)
                                hoverPanelMode = .controls
                            },
                            onSelectOutputLanguage: { language in
                                targetLanguage = language
                                actions.setTargetLanguage(language)
                                hoverPanelMode = .controls
                            }
                        )
                        .frame(width: compactWidth, height: hoverDrawerHeight)
                        .onPreferenceChange(EdgeContentHeight.self) { size in
                            guard edge != nil, isHoverExpanded, measuredEdgeContent != size else { return }
                            if let size, size.mode != hoverPanelMode { return }
                            measuredEdgeContent = size
                        }
                        .background(IslandHoverMenuDismissObserver(
                            enabled: !isCasePinned && holdsHoverMenu && !(hoverPanelMode == .caseVault && caseViewModel.isSystemInteractionActive)
                                && !(hoverPanelMode == .calendar && appState.calendarHoverConnectionActive),
                            ignores: { event in
                                guard edge != nil else { return false }
                                if hoverHitBridge.showsToolMenu || hoverHitBridge.escapeBelongsToDrag(event)
                                    || (hoverPanelMode == .history && hoverHitBridge.escapeBelongsToHistory(event))
                                    || (event.type == .keyDown && hoverHitBridge.hotkeyEditor != nil) { return true }
                                if event.type == .keyDown, event.keyCode == 53,
                                   let editor = event.window?.firstResponder as? NSTextView,
                                   editor.hasMarkedText() || (editor.isFieldEditor && !editor.string.isEmpty
                                        && (hoverPanelMode == .controls || hoverPanelMode == .languagePicker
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
                        .modifier(EdgeCommandEntrance(mode: hoverPanelMode, side: edge?.side))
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
                            guard hoverPanelHeightHold != nil,
                                  Self.releasesHeldHoverZone(pointerY: location.y, drawerHeight: hoverDrawerHeight)
                            else { return }
                            hoverPanelHeightHold = nil
                            onHoverPanelBandHeightChange(visibleHoverPanelHeight)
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
                        answerHeight: edge != nil && agentFlow.answerPanelVisible ? appState.agentAnswerCardHeight : 0))
                    // Asymmetric transition so the panel feels natural in
                    // both directions:
                    //   - insertion: rises from below — `move(edge: .bottom)`
                    //     means the panel's bottom edge is anchored, so it
                    //     appears underneath the compact island and slides
                    //     up into its final docked position. Reads like a
                    //     drawer pulling out from beneath the pill.
                    //   - removal: fades + shrinks in place toward the
                    //     compact island silhouette. The previous symmetric
                    //     `.move(edge: .top)` on removal made the panel
                    //     slide upward through / over the island, which
                    //     looked like a visual collision before it
                    //     disappeared.
                    .transition(edge == nil ? .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                    ) : .asymmetric(insertion: .identity, removal: .opacity))
                }
            }
        }
        .frame(
            width: compactWidth,
            height: compactHeight + activeHoverPanelHeight,
            alignment: .top
        )
        .coordinateSpace(name: Self.hoverZoneSpace)
        // The lifted tool while reordering: above the drawer's clip (the
        // macOS 14/15 backdrop clips everything inside the drawer).
        // WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
        .overlay(alignment: .topLeading) {
            IslandHoverFloatingLayer(stage: hoverHitBridge.stage, motion: hoverHitBridge.motion)
        }
        // Preview bubble for the hovered History row. Lives OUTSIDE the
        // clipped drawer (which would cut anything beyond its bounds) and
        // renders leftward into the window's permanently reserved left
        // notification zone (300pt ≥ bubble 280 + 8 gap). Purely visual:
        // hit-testing stays off so the window's mouse routing is untouched.
        .overlay(alignment: .topLeading) {
            if let anchor = historyPreviewAnchor, edge == nil || !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .history {
                HistoryHoverPreviewBubble(
                    card: anchor.card,
                    assetsDirectory: actions.historyAssetsDirectory()
                )
                .modifier(EdgePreviewPlacement(rowTop: anchor.rowFrame.minY, range: previewRange()))
                .offset(x: edge?.opensRight == true ? compactWidth + 8 : -(HistoryHoverPreviewPolicy.bubbleWidth + 8
                    + IslandHoverPanelHitZone.leftOverhang(compactWidth: compactWidth)))
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        // To-do's full-text preview uses the same left zone and placement.
        .overlay(alignment: .topLeading) {
            if let anchor = todoPreview.anchor, edge == nil || !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .tasks,
               let task = PlannerStore.shared.archive.tasks.first(where: { $0.id == anchor.taskID }) {
                TodoHoverPreviewBubble(
                    task: task,
                    parentTitle: task.parentID.flatMap { id in PlannerStore.shared.archive.tasks.first { $0.id == id }?.title },
                    subtasks: PlannerStore.shared.archive.tasks.filter { $0.parentID == task.id && !$0.completed }.count)
                .modifier(EdgePreviewPlacement(rowTop: anchor.rowFrame.minY, range: previewRange()))
                .offset(x: edge?.opensRight == true ? compactWidth + 8 : -(TodoHoverPreviewPolicy.bubbleWidth + 8
                    + IslandHoverPanelHitZone.leftOverhang(compactWidth: compactWidth)))
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        // Calendar's event details, same zone; lifted to stay inside the island area.
        .overlay(alignment: .topLeading) {
            if let anchor = calendarPreview.anchor, edge == nil || !agentFlow.answerPanelVisible,
               isHoverExpanded, hoverPanelMode == .calendar,
               CalendarAvailability.isOpen {
                let area = compactHeight + activeHoverPanelHeight
                let range = previewRange()
                CalendarEventPreviewBubble(content: anchor.content)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { calendarPreviewHeight = $0 }
                    .frame(width: CalendarEventPreviewPolicy.bubbleWidth, height: range == nil ? area : nil, alignment: .top)
                    .modifier(EdgePreviewPlacement(rowTop: range != nil ? anchor.rowFrame.minY
                        : CalendarEventPreviewPolicy.bubbleTop(eventTop: anchor.rowFrame.minY,
                            bubbleHeight: calendarPreviewHeight, areaHeight: area), range: range))
                    .offset(x: edge?.opensRight == true ? compactWidth + 8 : -(CalendarEventPreviewPolicy.bubbleWidth + 8
                        + IslandHoverPanelHitZone.leftOverhang(compactWidth: compactWidth)))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: historyPreviewAnchor)
        .animation(.easeOut(duration: 0.12), value: todoPreview.anchor)
        .animation(.easeOut(duration: 0.12), value: calendarPreview.anchor)
        .animation(edge == nil ? Self.hoverExpansionAnimation(programmatic: appState.programmaticHoverExpansion)
                   : (isHoverExpanded || reduceRecordingWidthMotion ? nil : .easeOut(duration: 0.12)),
                   value: isHoverExpanded)
        .animation(edge == nil ? Self.hoverExpansionAnimation(programmatic: appState.programmaticHoverExpansion) : nil,
                   value: hoverPanelMode)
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
            if edge != nil { onHoverPanelBandHeightChange(height) }
        }
        .onChange(of: hoverMoreToolsExpanded) { _, _ in
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        // WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
        .onChange(of: hoverHitBridge.holdsDrawer) { _, _ in recomputeMouseExpanded() }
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
            } else if !isCasePinned && !hoverSearchFocused && !hoverVocabularyFocused && !holdsHoverMenu {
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
        .onChange(of: hoverStore.slots.count) { _, _ in
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        .onChange(of: hoverPanelMode) { oldValue, newValue in
            // A logical opening ends immediately, independently of exit animation.
            if oldValue == .tasks { TodoHoverModel.shared.end() }
            if newValue == .tasks { TodoHoverModel.shared.begin() }
            if oldValue == .calendar { CalendarHoverModel.shared.end() }
            if newValue == .calendar { CalendarHoverModel.shared.begin() }
            recomputeMouseExpanded()
            if newValue != .vocabularyEditor { hoverVocabularyFocused = false }
            hoverHitBridge.setEnabled(isHoverExpanded)
            let height = { (mode: IslandHoverPanelMode) in
                Self.hoverPanelHeight(
                    for: mode,
                    musicActive: hoverNowPlaying != nil,
                    toolCount: hoverStore.slots.count,
                    moreTools: moreToolsCount(for: mode),
                    pinnedCaseHeight: appState.casePin?.panelHeight,
                    edge: edge != nil, edgeWorkHeight: edgeWorkHeight, measured: measuredEdgeContent
                )
            }
            // WHY: .project-docs/decisions/2026-10-18-brightness-tool.md
            // The strip is far shorter than the tools; a pointer left on a lower
            // tile would otherwise fall outside the drawer and close it.
            let hold = edge == nil && newValue == .brightness && panelHovering
                ? max(height(oldValue), hoverPanelHeightHold ?? 0)
                : nil
            hoverPanelHeightHold = hold
            onHoverPanelBandHeightChange(Self.heldHoverPanelHeight(height(newValue), hold: hold))
            if !isCasePinned {
                onKeyboardFocusRequest(
                    isHoverExpanded && Self.panelWantsKeyboardFocus(
                        newValue, searchFocused: hoverSearchFocused, glance: hoverPanelGlance
                    )
                )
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
        // A track starting / stopping while the island is hover-expanded
        // inserts / removes the player strip at the top of the drawer, so the
        // hover band must grow / shrink by the strip's height — report it the
        // same way History's tall band is reported (`onHoverPanelBandHeightChange`)
        // so the AppKit panel's hit-test band covers the strip's transport
        // buttons.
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
        .onChange(of: appState.nowPlaying != nil) { _, _ in
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        .onChange(of: displayPreferences.hideIslandHoverWidgets) { _, hidden in
            if hidden && !isCasePinned {
                hoverSearchFocused = false
                hoverVocabularyFocused = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
                appState.programmaticHoverExpansion = false
                explicitlyOpened = false
                appState.hoveredMusicTransport = nil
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
                hoverHitBridge.edgeWantsSearch = false
                if edge != nil {
                    edgeDrawerSession += 1
                    measuredEdgeContent = nil
                }
            }
            hoverHitBridge.setEnabled(expanded)
            // The AppKit hit band follows keyboard-held search and inline tools too.
            onHoverChange(expanded)
            if !expanded {
                hoverMoreToolsExpanded = false
                appState.dropTargetsHoverEditor = false
                hoverSearchFocused = false
                hoverPanelGlance = false
                hoverVocabularyFocused = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
            }
            // Re-report the band height on every expand/collapse: a track may
            // already be active when the user first hovers (neither
            // `hoverPanelMode` nor `nowPlaying` changes then), so the strip's
            // band growth would otherwise never be reported and the panel's
            // hit band would be too short to cover the strip + the panel below
            // it.
            onHoverPanelBandHeightChange(activeHoverPanelHeight)
        }
        // A Hover-slot ⌥N for an inline-panel tool lands here (D1). Honour it
        // only while expansion is allowed (D4) and the drawer is open; otherwise
        // the inline-panel action is ignored (`.inlinePanel` tiles need the
        // drawer). Action/navigate tools never set a request — they fire their
        // IslandActions closure directly in `AppDelegate`.
        .onChange(of: appState.programmaticHoverPanelRequest) { _, request in
            guard let request, !isCasePinned else { return }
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
            if edge != nil {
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
            }
            let wasExpanded = isHoverExpanded
            if (edge != nil || displayPreferences.hideIslandHoverWidgets), appState.programmaticHoverExpansion {
                explicitlyOpened = true
            }
            guard isHoverExpanded else {
                explicitlyOpened = false
                return
            }
            if request.isGlance, !Self.brightnessGlanceMayOpen(
                over: hoverPanelMode, hovering: isHovering, searchFocused: hoverSearchFocused,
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
            if request.panel == .calendar { CalendarHoverModel.shared.openToday() }
            hoverPanelGlance = glance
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
                hoverSearchFocused = false
                hoverVocabularyFocused = false
                pillHovering = false
                panelHovering = false
                hoverPanelMode = .controls
                onKeyboardFocusRequest(false)
                appState.programmaticHoverExpansion = false
            }
        }
        // No `.onChange(meetingRecordingActive)` reset here on purpose:
        // the user wants hover / drop / agent to keep working during
        // a meeting. Forcibly collapsing pillHovering + panelHovering
        // on recording start used to cascade into IslandPanel's
        // `acceptsExpandedHitTesting = false` (mouse events ignored
        // outside the compact band) which is exactly the symptom we
        // need to avoid. The meeting recording slot still owns its
        // visible area via `.contentShape(Capsule())` on the slot view,
        // and `meetingSuggestionActive` (the short pre-accept window)
        // keeps the existing reset so the suggestion pill is not
        // visually overrun.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Whytap Dynamic Island — \(accessibilityLabel)")
        // Critical: without `.ignoresSafeArea()` the NSHostingView
        // applies the screen's safeAreaInsets to its SwiftUI content,
        // pushing the pill BELOW the notch (we want it AT the notch).
        // `NSPrefersDisplaySafeAreaCompatibilityMode = false` in
        // Info.plist enables modern safe-area semantics; this modifier
        // is the per-view opt-out for those semantics.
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

    /// The visible Smart/Fast switch. Its motion is scoped to the two views
    /// that change (the tile symbol and the right-band ON Smart/Fast status),
    /// not a transaction over the whole island. Before, the icon only
    /// crossfaded when a click's press spring happened to carry it, a hotkey
    /// switch cut it, and the status popped in.
    // WHY: .project-docs/decisions/2026-11-28-drop-mode-switch-motion.md
    private func switchDropMode(to mode: TranscriptionMode) {
        dropMode = mode
        showDropModeStatus(mode)
    }

    /// The notch has one slot. Edge can acknowledge both changes and must
    /// keep the Backspace hint until its own undo window ends.
    private func showLayoutSwitchStatus(_ status: LayoutSwitchIslandStatus) {
        if edge == nil { dropModeStatus = nil }
        layoutSwitchStatus = status
        layoutStatusGeneration += 1
        let generation = layoutStatusGeneration
        // Without the Backspace sign the code only confirms the layout: a moment is enough.
        DispatchQueue.main.asyncAfter(deadline: .now() + (status.undoable ? SwitchSession.undoWindow : 1.2)) {
            guard layoutStatusGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                layoutSwitchStatus = nil
            }
        }
    }

    private func showDropModeStatus(_ mode: TranscriptionMode) {
        if edge == nil { layoutSwitchStatus = nil }
        else if edgeLaunch == .outputLang { showEdgeLaunch(nil) }
        dropModeStatus = mode
        dropModeStatusGeneration += 1
        let generation = dropModeStatusGeneration

        DispatchQueue.main.asyncAfter(
            deadline: .now() + IslandDropModeControl.statusDisplaySeconds
        ) {
            guard dropModeStatusGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                dropModeStatus = nil
            }
        }
    }

    /// The search and inline tools take keyboard focus; a glance leaves it with the user's app.
    private func requestPanelKeyboardFocus(_ mode: IslandHoverPanelMode, glance: Bool) {
        onKeyboardFocusRequest(
            isHoverExpanded && Self.panelWantsKeyboardFocus(mode, searchFocused: hoverSearchFocused, glance: glance)
        )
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
            if !isHovering && !hoverSearchFocused && !hoverVocabularyFocused && !holdsHoverMenu {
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
        agentFlowActive: Bool = false,
        showsMusic: Bool = false
    ) -> Bool {
        agentFlowActive
            || showsMeetingCountdown
            || showsMeetingRecording
            || showsUpdateAvailable
            || showsDropModeStatus
            || showsMusic
    }

    /// `true` iff the music wing should occupy the right band, replacing
    /// the passive hints. It sits just above the hints and below every
    /// other right-band slot: the agent flow (PA), the meeting countdown /
    /// recording (P0), the update pill (P1), and the transient Drop Mode
    /// status all preempt it. A track stays "active" while paused, so the
    /// wing persists across pause — only `musicActive` gates it, not play
    /// state.
    static func showsMusic(
        musicActive: Bool,
        showsMeetingCountdown: Bool,
        showsMeetingRecording: Bool,
        showsUpdateAvailable: Bool,
        showsDropModeStatus: Bool,
        agentFlowActive: Bool = false
    ) -> Bool {
        musicActive
            && !agentFlowActive
            && !showsMeetingCountdown
            && !showsMeetingRecording
            && !showsUpdateAvailable
            && !showsDropModeStatus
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

    /// `true` iff the update pill should render its two actionable icons.
    /// The reveal follows the island's hover-expanded state, not a tiny
    /// tracking area on the update pill itself, so hovering anywhere on the
    /// Dynamic Island opens the same actionable update surface.
    ///
    /// Actions are gated additionally on `isActionable`: while Sparkle
    /// is still downloading there is nothing to act on, so the pill stays
    /// compact even with the island hover panel open. Actionable stages
    /// are `.available` (download affordance) and `.readyToInstall`
    /// (restart affordance).
    static func showsUpdateActions(
        hoverExpanded: Bool,
        showsUpdateAvailable: Bool,
        isReadyToInstall: Bool,
        isAvailableToDownload: Bool = false
    ) -> Bool {
        hoverExpanded && showsUpdateAvailable && (isReadyToInstall || isAvailableToDownload)
    }
}

// MARK: - Shared top row (orb · notch gap · right band)

/// The "wrap-around-notch" row used as the entire compact pill content.
/// Three sections:
///
/// ```
/// [ orb (leftSideWidth) ][ notch gap (notchWidth) ][ right band (rightSideWidth) ]
/// ```
///
/// The middle gap is a `Spacer` of fixed `notchWidth` — leaves visual
/// room for the physical notch cutout while the surrounding pill
/// background continues across it (pill ZStack fills the full width).
///
/// The right side shows the passive hint at all times, yielding only to
/// genuine priority states (update pill, drop-mode status, meeting).
private struct IslandWrapRow: View {
    let compactHeight: CGFloat
    let notchWidth: CGFloat
    let orbMode: VoiceOrbMode
    let orbLevels: [Float]
    let agentPhase: AgentPhase
    let showsTriggerOrbs: Bool
    let meetingSuggestionDeadline: Date?
    let meetingRecording: IslandMeetingRecordingSnapshot?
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
    let dropModeStatus: TranscriptionMode?
    let layoutSwitchStatus: LayoutSwitchIslandStatus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `true` while the agent flow owns the right band + the rightward
    /// window extension — every right-band slot and the passive hints
    /// yield to it.
    let agentFlowActive: Bool
    let caseDecision: ApprovalFeedback?
    /// Current track (playing or paused), or `nil` when nothing is active.
    /// Drives the music wing, which replaces the passive hints just above
    /// them in priority. Stage 1 publishes this on `AppState.nowPlaying`.
    let nowPlaying: NowPlayingSnapshot?
    /// Shows the eye toggle in the left side while the cursor is over the
    /// island. The button replaces the decorative orb only for hover.
    let showsHideButton: Bool
    /// Current state of the Dynamic Island eye toggle.
    let islandHoverWidgetsHidden: Bool
    /// Toggles the eye. Wired to `DisplayPreferences.hideIslandHoverWidgets`.
    let onToggleIslandHoverWidgets: () -> Void
    let actions: IslandActions

    private var showsMeetingCountdown: Bool {
        meetingSuggestionDeadline != nil && !agentFlowActive
    }

    private var showsMeetingRecording: Bool {
        IslandRightBandPriority.showsMeetingRecording(
            meetingRecordingNonNil: meetingRecording != nil,
            agentFlowActive: agentFlowActive
        )
    }

    /// A dropped audio file's hint, work or result. It yields to the agent flow
    /// and the live meeting layers; the slots below yield to it as they do to
    /// a recording.
    private var showsMeetingImport: Bool {
        IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: meetingImport != nil,
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: showsMeetingRecording,
            agentFlowActive: agentFlowActive
        )
    }

    /// What the lower slots treat as "a meeting owns the band".
    private var meetingOwnsBand: Bool { showsMeetingRecording || showsMeetingImport }

    /// Update pill visibility — the agent flow and P0 meeting layers
    /// preempt P1 update, per `IslandRightBandPriority`. The
    /// `AppState.updateAvailable` value stays set; the pill simply hides
    /// and re-appears once the higher-priority layer clears.
    private var showsUpdateAvailable: Bool {
        IslandRightBandPriority.showsUpdateAvailable(
            updateAvailableNonNil: updateAvailable != nil,
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: meetingOwnsBand,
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
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: meetingOwnsBand,
            agentFlowActive: agentFlowActive
        )
    }

    /// The P1 update slot is occupied by EITHER the in-flight update pill or the
    /// post-relaunch "Updated" pill. Lower-priority slots (music, drop-mode,
    /// free-tier, passive hints) yield to whichever is showing.
    private var updateSlotOccupied: Bool {
        showsUpdateAvailable || showsJustUpdated
    }

    private var showsDropModeStatus: Bool {
        IslandRightBandPriority.showsDropModeStatus(
            dropModeStatusNonNil: dropModeStatus != nil || layoutSwitchStatus != nil,
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: meetingOwnsBand,
            showsUpdateAvailable: updateSlotOccupied,
            agentFlowActive: agentFlowActive
        )
    }

    // A decision can replace passive hints or music, never an actionable
    // slot. It expires on its own clock even when another surface takes over.
    private var hasPriorityOverCase: Bool {
        IslandRightBandPriority.hasPriorityRightState(
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: meetingOwnsBand,
            showsUpdateAvailable: updateSlotOccupied,
            showsDropModeStatus: showsDropModeStatus,
            agentFlowActive: agentFlowActive
        )
    }

    private var showsCaseDecision: Bool { caseDecision != nil && !hasPriorityOverCase }

    /// The music wing replaces the passive hints when a track is active
    /// and no higher-priority slot owns the band. It sits just above the
    /// hints, below every other slot.
    private var showsMusic: Bool {
        IslandRightBandPriority.showsMusic(
            musicActive: nowPlaying != nil && !showsCaseDecision,
            showsMeetingCountdown: showsMeetingCountdown,
            showsMeetingRecording: meetingOwnsBand,
            showsUpdateAvailable: updateSlotOccupied,
            showsDropModeStatus: showsDropModeStatus,
            agentFlowActive: agentFlowActive
        )
    }

    private var hasPriorityRightState: Bool {
        hasPriorityOverCase || caseDecision != nil || showsMusic
    }

    private var showsUpdateActions: Bool {
        IslandRightBandPriority.showsUpdateActions(
            hoverExpanded: showsTriggerOrbs,
            showsUpdateAvailable: showsUpdateAvailable,
            isReadyToInstall: isUpdateReadyToInstall,
            isAvailableToDownload: isUpdateAvailableToDownload
        )
    }

    private var isUpdateReadyToInstall: Bool {
        guard let stage = updateAvailable?.stage else { return false }
        if case .readyToInstall = stage { return true }
        return false
    }

    private var isUpdateAvailableToDownload: Bool {
        guard let stage = updateAvailable?.stage else { return false }
        if case .available = stage { return true }
        return false
    }

    /// Stage tag forwarded to the pill. The full `PendingUpdate.Stage`
    /// carries closures on `.available` and `.readyToInstall`, which is
    /// awkward for view equality; the pill consumes a closure-free enum
    /// instead.
    private var pillStage: IslandUpdateAvailablePillStage {
        guard let stage = updateAvailable?.stage else { return .downloading }
        switch stage {
        case .available: return .available
        case .downloading: return .downloading
        case .readyToInstall: return .readyToInstall
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if showsHideButton {
                    IslandHideButton(
                        compactHeight: compactHeight,
                        isHidden: islandHoverWidgetsHidden,
                        action: onToggleIslandHoverWidgets
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                } else {
                    IslandOrbSlot(
                        compactHeight: compactHeight,
                        orbMode: orbMode,
                        orbLevels: orbLevels
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .frame(width: IslandFrameLayout.leftSideWidth)

            Spacer()
                .frame(width: notchWidth)

            ZStack {
                IslandPassiveHintsRolling(compactHeight: compactHeight)
                    .opacity(hasPriorityRightState ? 0 : 1)
                    .scaleEffect(hasPriorityRightState ? 0.96 : 1)
                    // Pin the gate's own animation so the hide is not driven
                    // by the body's `wingFaceID` spring (see
                    // `passiveHintGateAnimation`).
                    .animation(
                        IslandView.passiveHintGateAnimation(hasPriorityRightState: hasPriorityRightState),
                        value: hasPriorityRightState
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(hasPriorityRightState)

                if showsMeetingCountdown, let meetingSuggestionDeadline {
                    IslandMeetingCountdownView(
                        deadline: meetingSuggestionDeadline,
                        duration: MeetingsConfig.pillDecisionTimeoutSeconds,
                        compactHeight: compactHeight
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if showsMeetingRecording, meetingSuggestionDeadline == nil, let meetingRecording {
                    IslandMeetingRecordingSlotView(
                        snapshot: meetingRecording,
                        onStop: actions.stopMeetingRecording
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    // Clip the slot's hit region to its visible capsule
                    // shape so it owns clicks only on the timer + Stop
                    // button area, not the transparent padding around it
                    // that SwiftUI's default frame-based hit-test would
                    // otherwise claim. Without this, the slot's frame
                    // swallows hover events in the right band and the
                    // parent pill row's `.onHover` never fires — drop /
                    // agent hover-helper and the island's expansion to
                    // the hover panel both go silent for the entire
                    // duration of the meeting. Mirrors the pattern used
                    // by `IslandUpdateAvailablePill` (also right-band).
                    .contentShape(Capsule())
                }

                if showsMeetingImport, let meetingImport {
                    IslandMeetingImportPill(
                        status: meetingImport,
                        onOpen: actions.openImportedMeeting
                    )
                    .onAppear { actions.importedMeetingShown() }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .contentShape(Capsule())
                }

                if showsUpdateAvailable, let updateAvailable {
                    IslandUpdateAvailablePill(
                        displayVersion: updateAvailable.displayVersion,
                        stage: pillStage,
                        hoverExpanded: showsUpdateActions,
                        onDownload: { updateAvailable.startDownload() },
                        onSkip: { updateAvailable.hide() },
                        onInstall: { updateAvailable.install() },
                        onLater: { updateAvailable.dismiss() },
                        restartDeferralReason: updateAvailable.restartDeferralReason,
                        hitBridge: updateHitBridge
                    )
                    .id(updateAvailable.buildVersion)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if showsJustUpdated, let justUpdatedVersion {
                    IslandJustUpdatedPill(
                        displayVersion: justUpdatedVersion,
                        onDismiss: onJustUpdatedDismiss
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if showsDropModeStatus, let layoutSwitchStatus {
                    IslandLayoutSwitchStatusView(status: layoutSwitchStatus)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else if showsDropModeStatus, let dropModeStatus {
                    IslandDropModeStatusView(mode: dropModeStatus)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if showsCaseDecision, let decision = caseDecision {
                    TimelineView(.animation(minimumInterval: 1 / 60, paused: decision.holding)) { _ in
                        ApprovalMark(frame: decision.frame())
                    }
                    .frame(width: IslandFrameLayout.rightSideWidth, height: compactHeight)
                    .allowsHitTesting(false)
                    .transition(.identity)
                }

                if showsMusic, let nowPlaying {
                    IslandMusicWingView(snapshot: nowPlaying)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .contentShape(Capsule())
                }
            }
            .frame(width: IslandFrameLayout.rightSideWidth, alignment: .center)
            // WHY: .project-docs/decisions/2026-11-28-drop-mode-switch-motion.md
            .animation(IslandDropModeControl.switchAnimation(reduceMotion: reduceMotion), value: dropModeStatus)
            .animation(IslandDropModeControl.switchAnimation(reduceMotion: reduceMotion), value: layoutSwitchStatus)
        }
    }
}

// MARK: - Compact row

private struct IslandCompactRow: View {
    let compactHeight: CGFloat
    let notchWidth: CGFloat
    let orbMode: VoiceOrbMode
    let orbLevels: [Float]
    let agentPhase: AgentPhase
    let showsTriggerOrbs: Bool
    let meetingSuggestionDeadline: Date?
    let meetingRecording: IslandMeetingRecordingSnapshot?
    let meetingImport: MeetingImportIslandStatus?
    let updateAvailable: PendingUpdate?
    let updateHitBridge: IslandHoverHitBridge
    let justUpdatedVersion: String?
    let onJustUpdatedDismiss: () -> Void
    let dropModeStatus: TranscriptionMode?
    let layoutSwitchStatus: LayoutSwitchIslandStatus?
    let agentFlowActive: Bool
    let caseDecision: ApprovalFeedback?
    let nowPlaying: NowPlayingSnapshot?
    let showsHideButton: Bool
    let islandHoverWidgetsHidden: Bool
    let onToggleIslandHoverWidgets: () -> Void
    let actions: IslandActions

    var body: some View {
        IslandWrapRow(
            compactHeight: compactHeight,
            notchWidth: notchWidth,
            orbMode: orbMode,
            orbLevels: orbLevels,
            agentPhase: agentPhase,
            showsTriggerOrbs: showsTriggerOrbs,
            meetingSuggestionDeadline: meetingSuggestionDeadline,
            meetingRecording: meetingRecording,
            meetingImport: meetingImport,
            updateAvailable: updateAvailable,
            updateHitBridge: updateHitBridge,
            justUpdatedVersion: justUpdatedVersion,
            onJustUpdatedDismiss: onJustUpdatedDismiss,
            dropModeStatus: dropModeStatus,
            layoutSwitchStatus: layoutSwitchStatus,
            agentFlowActive: agentFlowActive,
            caseDecision: caseDecision,
            nowPlaying: nowPlaying,
            showsHideButton: showsHideButton,
            islandHoverWidgetsHidden: islandHoverWidgetsHidden,
            onToggleIslandHoverWidgets: onToggleIslandHoverWidgets,
            actions: actions
        )
    }
}

// MARK: - Meeting countdown

private struct IslandMeetingCountdownView: View {
    let deadline: Date
    let duration: TimeInterval
    let compactHeight: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 10.0)) { context in
            let size = IslandMeetingCountdown.circleSize(forCompactHeight: compactHeight)
            let remaining = IslandMeetingCountdown.remainingSeconds(
                now: context.date,
                deadline: deadline
            )
            let progress = IslandMeetingCountdown.progress(
                now: context.date,
                deadline: deadline,
                duration: duration
            )

            ZStack {
                Circle()
                    .stroke(
                        Color.white.opacity(IslandMeetingCountdown.backgroundRingOpacity),
                        lineWidth: IslandMeetingCountdown.ringLineWidth
                    )

                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        Color.white.opacity(IslandMeetingCountdown.foregroundRingOpacity),
                        style: StrokeStyle(
                            lineWidth: IslandMeetingCountdown.ringLineWidth,
                            lineCap: .round
                        )
                    )
                    .rotationEffect(.degrees(-90))

                Text("\(remaining)")
                    .font(.system(
                        size: IslandMeetingCountdown.textFontSize,
                        weight: .semibold,
                        design: .rounded
                    ))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(width: size, height: size)
            .offset(y: IslandMeetingCountdown.verticalOffset)
            .accessibilityLabel("Meeting suggestion expires in \(remaining) seconds")
        }
    }
}

// MARK: - Layout switch status

/// "RU" after Switch retyped a word, with a Backspace mark while Backspace
/// still takes it back.
struct IslandLayoutSwitchStatusView: View {
    let status: LayoutSwitchIslandStatus

    var body: some View {
        HStack(spacing: 4) {
            Text(status.label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            if status.undoable {
                Image(systemName: "delete.left")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.undoable
            ? "Layout switched to \(status.label). Backspace takes it back."
            : "Layout switched to \(status.label)")
    }
}

// MARK: - Drop mode status

struct IslandDropModeStatusView: View {
    let mode: TranscriptionMode

    var body: some View {
        HStack(spacing: 4) {
            IslandDropModeStatusActiveBadge()

            Text(IslandDropModeControl.statusModeLabel(for: mode))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Drop mode \(IslandDropModeControl.statusAccessibilityLabel(for: mode))")
    }
}

private struct IslandDropModeStatusActiveBadge: View {
    private var activeColor: Color {
        Color(
            red: IslandDropModeStatusStyle.activeRed,
            green: IslandDropModeStatusStyle.activeGreen,
            blue: IslandDropModeStatusStyle.activeBlue
        )
        .opacity(IslandDropModeStatusStyle.activeOpacity)
    }

    var body: some View {
        Text(IslandDropModeControl.statusActiveLabel)
            .font(.system(size: 7.4, weight: .bold, design: .rounded))
            .foregroundStyle(activeColor)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(
                width: IslandDropModeStatusStyle.activeRingSize,
                height: IslandDropModeStatusStyle.activeRingSize
            )
            .overlay {
                Circle()
                    .stroke(
                        activeColor.opacity(0.68),
                        lineWidth: IslandDropModeStatusStyle.activeRingLineWidth
                    )
            }
    }
}

// MARK: - Meeting recording slot

struct IslandMeetingRecordingSlotView: View {
    let snapshot: IslandMeetingRecordingSnapshot
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: IslandMeetingRecordingSlot.verticalSpacing) {
            HStack(spacing: 0) {
                Text(IslandMeetingRecordingSlot.formattedElapsed(snapshot.duration))
                    .font(.system(
                        size: IslandMeetingRecordingSlot.timerFontSize,
                        weight: .semibold,
                        design: .monospaced
                    ))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(snapshot.isPaused ? 0.56 : 0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)

                Spacer(minLength: 4)

                IslandMeetingRecordingStopButton(action: onStop)
            }
            .frame(
                width: IslandMeetingRecordingSlot.width,
                height: IslandMeetingRecordingSlot.topHeight
            )

            IslandMeetingRecordingWaveform(
                levels: snapshot.levels,
                isPaused: snapshot.isPaused
            )
            .frame(
                width: IslandMeetingRecordingSlot.width,
                height: IslandMeetingRecordingSlot.waveHeight
            )
        }
        .frame(
            width: IslandMeetingRecordingSlot.width,
            height: IslandMeetingRecordingSlot.totalHeight,
            alignment: .leading
        )
        .offset(y: IslandMeetingRecordingSlot.verticalOffset)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            snapshot.isPaused
                ? "Meeting recording paused, \(IslandMeetingRecordingSlot.formattedElapsed(snapshot.duration))"
                : "Meeting recording, \(IslandMeetingRecordingSlot.formattedElapsed(snapshot.duration))"
        )
    }
}

private struct IslandMeetingRecordingStopButton: View {
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        Button {
            // M4: user stopped the meeting recording.
            action()
        } label: {
            RoundedRectangle(
                cornerRadius: IslandMeetingRecordingSlot.stopCornerRadius,
                style: .continuous
            )
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 1.0, green: 0.37, blue: 0.32),
                        Color(red: 1.0, green: 0.27, blue: 0.23),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: IslandMeetingRecordingSlot.stopCornerRadius,
                    style: .continuous
                )
                .stroke(Color.white.opacity(0.2), lineWidth: 0.5)
            )
            .frame(
                width: IslandMeetingRecordingSlot.stopButtonSize,
                height: IslandMeetingRecordingSlot.stopButtonSize
            )
            .shadow(
                color: Color(red: 1.0, green: 0.27, blue: 0.23).opacity(0.45),
                radius: 3,
                x: 0,
                y: 1
            )
            .scaleEffect(pressed ? 0.92 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.65), value: pressed)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in pressed = true }
                .onEnded { _ in pressed = false }
        )
        .help("Stop meeting recording")
        .accessibilityLabel("Stop meeting recording")
    }
}

struct IslandMeetingRecordingWaveform: View {
    let levels: [Double]
    let isPaused: Bool

    var body: some View {
        Canvas { context, size in
            let displayLevels = IslandMeetingRecordingSlot.displayLevels(levels)
            let count = displayLevels.count
            guard count > 0 else { return }
            let barWidth = IslandMeetingRecordingSlot.barWidth
            let gap = count > 1
                ? max(1, (size.width - barWidth * CGFloat(count)) / CGFloat(count - 1))
                : 0

            for index in 0..<count {
                let rawLevel = displayLevels[index]
                let level = IslandMeetingRecordingSlot.normalizedLevel(rawLevel)
                let height = max(barWidth, CGFloat(level) * size.height)
                let x = CGFloat(index) * (barWidth + gap)
                let y = (size.height - height) / 2

                let center = CGFloat(count - 1) / 2
                let distance = center == 0 ? 0 : abs(CGFloat(index) - center) / center
                let alpha = (isPaused ? 0.3 : 0.52) + (1 - distance) * (isPaused ? 0.18 : 0.4)
                let color = level > 0.82
                    ? Color(red: 1.0, green: 0.42, blue: 0.37)
                    : Color.white

                context.fill(
                    Path(roundedRect: CGRect(
                        x: x,
                        y: y,
                        width: barWidth,
                        height: height
                    ), cornerRadius: barWidth / 2),
                    with: .color(color.opacity(alpha))
                )
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Passive hints

private struct IslandPassiveHintsRolling: View {
    let compactHeight: CGFloat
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
            .transition(
                .asymmetric(
                    insertion: .opacity.combined(with: .move(edge: .bottom)),
                    removal: .opacity.combined(with: .move(edge: .top))
                )
            )
            .animation(.easeInOut(duration: 0.24), value: index)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let panelWidth: CGFloat
    let mode: TranscriptionMode
    let selectedLanguage: AppLanguage?
    let targetLanguage: AppLanguage?
    let meetingRecordingActive: Bool
    @Binding var panelMode: IslandHoverPanelMode
    /// The More tools section below the footer (owned by IslandView, whose
    /// drawer height and hover band grow with it).
    @Binding var moreToolsExpanded: Bool
    @ObservedObject var hoverHitBridge: IslandHoverHitBridge
    let onSearchFocusChange: (Bool) -> Void
    let onVocabularyFocusChange: (Bool) -> Void
    let onSearchWillActivate: (HoverTool) -> Void
    @ObservedObject var hoverStore: HoverLayoutStore
    /// Saved shortcuts follow tool IDs across reorders and external changes.
    @ObservedObject var hotkeys: HotkeyPreferences
    @ObservedObject var vocabularyViewModel: IslandVocabularyViewModel
    @ObservedObject var fillerViewModel: IslandFillerViewModel
    @ObservedObject var caseViewModel: CaseViewModel
    var casePin: Binding<IslandCasePin?> = .constant(nil)
    var caseShortcutState: AppState?
    var onCaseBusyChange: (Bool) -> Void = { _ in }
    /// The Brightness capsule shows the current level or Extra.
    @ObservedObject var brightness: ScreenBrightnessController = .shared
    @ObservedObject var notificationHub: LocalNotificationHub = .shared
    let onToggle: () -> Void
    let onOpenSettings: () -> Void
    let onOpenHotkeys: () -> Void
    let onOpenHistory: () -> HistoryStripMode
    let historyCards: (HistoryStripMode) async -> [HistoryStripCard]
    let onSelectHistoryMode: (HistoryStripMode) -> Void
    let onCopyHistoryCards: ([HistoryStripCard]) -> Void
    let onHistoryPreviewAnchorChange: (HistoryStripCard, CGRect?) -> Void
    let onPasteHistoryCards: ([HistoryStripCard]) -> Void
    let historyPasteTargetName: () -> String?
    let onOpenNotes: () -> Void
    var onOpenMonitor: () -> Void = {}
    var onOpenCalendar: () -> Void = {}
    var onOpenTranslate: () -> Void = {}
    var onOpenSubtitles: () -> Void = {}
    var onOpenHelpCenter: () -> Void = {}
    var onOpenScreenshot: () -> Void = {}
    let onOpenHelp: () -> Void
    let onQuit: () -> Void
    /// Manual meeting-record toggle (the "Record" tile). Defaults to a
    /// no-op so previews/tests don't need to wire it.
    var onToggleMeetingRecord: () -> Void = {}
    var onEdgeAction: ((HoverTool) -> Void)? = nil
    var edgeSession = 0
    var moreRowLimit = IslandHoverMoreToolsLayout.maxVisibleRows
    let onSelectLanguage: (AppLanguage?) -> Void
    let onSelectOutputLanguage: (AppLanguage?) -> Void

    /// Controls the staged fade-in of the inner controls so the panel
    /// container reads as "drawer slides up first, then its contents
    /// populate" instead of buttons riding the slide-in motion of the
    /// panel itself. Flipped to `true` from `.onAppear` so it fires on
    /// every fresh hover (the view is recreated each time the outer
    /// `if isHoverExpanded` flips). The delayed opacity animation is
    /// what produces the perceived two-stage entrance.
    @State private var contentsVisible = false
    @State private var outputFastNoticeVisible = false
    @State private var outputFastNoticeGeneration = 0
    /// Island tool reorder: each tile's frame in the grid's space, and the
    /// tool drawn above the grid while it is lifted and while it settles.
    /// Read only at a lift and a landing, so it is a plain box: as @State it
    /// re-rendered the whole drawer on every frame of every tile animation.
    // WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md
    @State private var tileFrameBox = IslandHoverTileFrameBox()
    @State private var searchQuery = ""
    @Environment(\.islandEdgeStyle) private var edgeStyle
    @Environment(\.islandEdgeAnchor) private var edgeAnchor
    @State private var searchFocused = false
    @State private var selectedSearchIndex = 0
    @State private var historyMode: HistoryStripMode = .clipboard
    @State private var historyTargetAppName: String?
    /// Cards for the open History panel. Loaded OFF the main thread (the
    /// fetch is a synchronous SQLite read) and cached here so the SwiftUI
    /// `body` never blocks on disk I/O during the island's per-frame
    /// re-render. WHY: docs/decisions/2026-06-24-island-history-off-main.md
    @State private var historyCardsCache: [HistoryStripCard] = []
    /// The More section is in the view tree (hidden until opened).
    @State private var moreToolsMounted = false
    /// A tool just added from More: the grid scrolls to it when it overflows.
    @State private var revealedTool: HoverTool?

    var body: some View {
        ZStack(alignment: .top) {
            if edgeStyle {
                VStack(spacing: 0) {
                    if let title = panelMode.edgeTitle, let tool = panelMode.edgeTool {
                        EdgeCommandHeader(title: title, tool: tool) { panelMode = .controls }
                    }
                    panelContents
                }
                .id(panelMode)
                .id(edgeSession)
                .transition(.identity)
            } else {
                panelContents
            }
        }

        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.islandHoverNavigation,
            IslandHoverNavigationContext(bridge: hoverHitBridge, context: hitTargetContext))
        .islandHoverHitRegion(bridge: hoverHitBridge, surface: .navigation)
        .overlay(alignment: .bottom) {
            if !edgeStyle && outputFastNoticeVisible && !showsMoreToolsSection && hoverHitBridge.hotkeyEditor == nil {
                Text(IslandOutputLanguageControl.smartOnlyNotice)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.16)))
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .animation(edgeStyle || reduceMotion ? nil : .easeInOut(duration: 0.16), value: panelMode)
        .onChange(of: edgeSession) { _, _ in
            // A second click during fade-out can revive this view before
            // onDisappear. Start with a clean search and a fresh field.
            searchQuery = ""
            selectedSearchIndex = 0
            searchFocused = false
            outputFastNoticeGeneration += 1
            outputFastNoticeVisible = false
        }
        .onChange(of: panelMode) { _, newMode in
            hoverHitBridge.setSurface(hitTargetSurface)
            hoverHitBridge.setContext(hitTargetContext)
            if newMode != .controls {
                setSearchFocus(false)
            }
            if newMode == .outputLanguagePicker || (edgeStyle && newMode != .controls) {
                outputFastNoticeGeneration += 1   // invalidate the pending auto-clear
                outputFastNoticeVisible = false
            }
            // History entry runs from the panelMode transition so BOTH the tile
            // click and the ⌥N Hover-slot hotkey (D1) capture the paste target
            // identically. The hotkey path only flips `panelMode = .history`
            // (via the parent's programmatic request) and never runs the tile's
            // click closure — without this the hotkey would open History with a
            // nil target and Enter-to-paste would silently no-op.
            if newMode == .history {
                historyMode = onOpenHistory()
                historyTargetAppName = historyPasteTargetName()
            }
        }
        // Two-stage hover entrance: the panel container's own
        // .transition(.move(edge: .bottom)) on the parent slides the
        // drawer up first; then the contents fade in over ~0.18s after
        // a small delay so the buttons appear to "fill in" inside the
        // settled drawer. Without the delay buttons rode the slide-in
        // motion of the panel and the eye read it as a single chunky
        // animation — Maxim asked for the staged feel.
        .opacity(edgeStyle || contentsVisible ? 1 : 0)
        .animation(
            edgeStyle || reduceMotion ? nil : .easeOut(duration: 0.18).delay(0.16),
            value: contentsVisible
        )
        .onAppear {
            contentsVisible = true
            if panelMode == .history {
                historyMode = onOpenHistory()
                historyTargetAppName = historyPasteTargetName()
            }
            // After the drawer's entrance, build More while nothing moves.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { moreToolsMounted = true }
            hoverHitBridge.setSurface(hitTargetSurface)
            hoverHitBridge.setContext(hitTargetContext)
            hoverHitBridge.layoutStore = hoverStore
            hoverHitBridge.hotkeys = hotkeys
            hoverHitBridge.setMoreToolsExpanded(showsMoreToolsSection)
            // Brightness keys may have changed the level since the last hover.
            if hoverStore.slots.contains(.brightness) { brightness.refresh() }
        }
        .onDisappear {
            hoverHitBridge.setEnabled(false)
            setSearchFocus(false)
        }
        .onChange(of: hoverStore.slots) { old, new in
            // An external layout edit can move the cell out of the viewport.
            hoverHitBridge.hotkeyEditor?.cancel()
            hoverHitBridge.setContext(hitTargetContext)
            if let added = new.first(where: { !old.contains($0) }) { revealedTool = added }
            // A removed tile or an added row leaves no stale description.
            hoverHitBridge.clearTileHover()
        }
        .onChange(of: moreToolsExpanded) { _, expanded in
            hoverHitBridge.setMoreToolsExpanded(expanded)
            hoverHitBridge.setContext(hitTargetContext)
        }
        .onChange(of: hoverHitBridge.reorderPhase) { _, phase in reorderPhaseChanged(phase) }
        .onChange(of: mode) { _, _ in hoverHitBridge.setContext(hitTargetContext) }
        .onChange(of: searchQuery) { _, _ in
            // In Edge, Escape returns to the same grid and the field keeps
            // its position. The hidden rows must not accept clicks or hotkeys.
            if edgeStyle {
                hoverHitBridge.setMoreToolsExpanded(showsMoreToolsSection)
            } else if IslandHoverToolSearch.isFiltering(searchQuery) {
                moreToolsExpanded = false
            }
            hoverHitBridge.setSurface(hitTargetSurface)
            hoverHitBridge.setContext(hitTargetContext)
            selectedSearchIndex = 0
        }
        // Load History cards off-main whenever the panel enters History or the
        // user switches the History tab. Keyed on the mode (nil when not in
        // History) so `.task` re-runs on every relevant change and cancels the
        // stale load. The body only ever reads `historyCardsCache`, so the
        // per-frame re-render never touches SQLite.
        .task(id: panelMode == .history ? historyMode : nil) {
            guard panelMode == .history else { return }
            let requested = historyMode
            historyCardsCache = []
            let cards = await historyCards(requested)
            guard !Task.isCancelled, panelMode == .history, requested == historyMode else { return }
            historyCardsCache = cards
        }
    }

    @ViewBuilder
    private var panelContents: some View {
        if edgeStyle && panelMode == .edgeShortcuts {
            EdgeShortcutPicker(store: hoverStore, hotkeys: hotkeys, bridge: hoverHitBridge, mode: mode,
                               context: hitTargetContext, width: panelWidth,
                               done: { hoverHitBridge.dismissals.send(()) })
        } else if panelMode == .languagePicker {
            IslandLanguagePickerPanel(
                selectedLanguage: selectedLanguage,
                onSelectLanguage: onSelectLanguage
            )
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .outputLanguagePicker {
            IslandLanguagePickerPanel(
                selectedLanguage: targetLanguage,
                leadingOption: IslandLanguageControl.offOption(),
                onSelectLanguage: onSelectOutputLanguage
            )
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .history {
            HistoryHoverView(
                mode: $historyMode,
                cards: historyCardsCache,
                targetAppName: historyTargetAppName,
                onSelectMode: onSelectHistoryMode,
                onCopy: onCopyHistoryCards,
                onPreviewAnchorChange: onHistoryPreviewAnchorChange,
                onPaste: { cards in
                    onPasteHistoryCards(cards)
                    panelMode = .controls  // release key before synth Cmd+V
                },
                onKeyMonitorReady: { keys in
                    if edgeStyle { hoverHitBridge.edgeHistoryKeys = keys }
                }
            )
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .notifications {
            NotifyHoverPanel(onBack: { panelMode = .controls })
                .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .monitor {
            MonitorHoverPanel(onBack: { panelMode = .controls })
                .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .tasks {
            TodoHoverView(model: .shared, controller: .shared, onBack: {
                guard panelMode == .tasks else { return }
                if TodoHoverModel.shared.detached {
                    hoverHitBridge.dismissForTodoDetach()
                } else {
                    panelMode = .controls
                }
            })
                .transition(edgeStyle ? .identity : .opacity)
        } else if panelMode == .calendar {
            CalendarHoverView(model: .shared, onBack: { panelMode = .controls })
                .transition(edgeStyle ? .identity : .opacity)
        } else if panelMode == .brightness {
            IslandBrightnessStrip(onBack: { panelMode = .controls })
                .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .vocabularyEditor {
            IslandVocabularyEditorPanel(
                viewModel: vocabularyViewModel,
                onFocusChange: onVocabularyFocusChange
            )
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .fillerEditor {
            IslandFillerEditorPanel(
                viewModel: fillerViewModel
            )
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if panelMode == .switchWords {
            IslandSwitchWordsPanel(controller: LayoutSwitchController.shared)
                .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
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
            .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        } else {
            controls
                .transition(edgeStyle ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
        }
    }

    private func showOutputFastNotice() {
        withAnimation(.easeIn(duration: 0.14)) {
            outputFastNoticeVisible = true
        }
        outputFastNoticeGeneration += 1
        let generation = outputFastNoticeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard outputFastNoticeGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                outputFastNoticeVisible = false
            }
        }
    }

    /// Three compact capsules fit within the same width as the island.
    private var toolSearchField: some View {
        IslandHoverSearchField(
            text: $searchQuery,
            onFocusChange: setSearchFocus,
            onCommand: handleSearchCommand,
            takeFocusRequest: { [weak hoverHitBridge] in
                guard let bridge = hoverHitBridge, bridge.edgeWantsSearch else { return false }
                bridge.edgeWantsSearch = false
                return true
            }
        )
        .switchLayoutOnTyping()
        .frame(height: IslandHoverToolSearch.fieldHeight)
        .modifier(IslandToolSearchSurface(focused: searchFocused))
        .disabled(hoverHitBridge.hotkeyEditor != nil)
        .accessibilityHidden(hoverHitBridge.hotkeyEditor != nil)
        .padding(.horizontal, 10)
        .padding(.vertical, IslandHoverToolSearch.fieldVerticalInset)
    }

    private var controls: some View {
        let fieldAtBottom = edgeStyle && edgeAnchor.searchAtBottom
        return VStack(spacing: 0) {
            if !fieldAtBottom { toolSearchField }

            if IslandHoverToolSearch.isFiltering(searchQuery) {
                searchResults
                    .background {
                        if edgeStyle {
                            Color.clear.preference(key: EdgeContentHeight.self, value: .init(mode: .controls,
                                height: IslandHoverToolSearch.searchBandHeight
                                    + (searchMatches.isEmpty ? 86 : CGFloat(min(5, searchMatches.count)) * (IslandHoverSearchResultsList.edgeRowHeight + 2) + 4)))
                        }
                    }
            } else {
                // Every row centers the complete button in the free region
                // between search and description. Hints overlay the top edge;
                // they never consume height or move a row on hover.
                IslandHoverGlassControlsContainer {
                    toolGrid
                }
                .onPreferenceChange(IslandHoverTileFramesKey.self) { tileFrameBox.frames = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            }

            // Divider
            if !edgeStyle || !IslandHoverToolSearch.isFiltering(searchQuery) {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: IslandHoverControlsLayout.dividerHeight)

                // Description strip. With tools to add it is one full-width
                // More tools button (WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md).
                Group {
                    if let editor = hoverHitBridge.hotkeyEditor {
                        IslandHoverHotkeyFooter(editor: editor)
                    } else if let notice = hoverHitBridge.hotkeyNotice {
                        Text(notice)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .task(id: notice) {
                                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                                hoverHitBridge.clearHotkeyNotice()
                            }
                    } else if showsMoreToolsToggle {
                        IslandHoverMoreToolsStrip(
                            expanded: moreToolsExpanded,
                            description: descriptionText,
                            shortcut: hoveredMoreShortcut,
                            bridge: hoverHitBridge,
                            hitContext: hitTargetContext,
                            action: toggleMoreTools
                        )
                    } else {
                        HStack(spacing: 0) {
                            Text(descriptionText ?? "")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .animation(.easeInOut(duration: 0.15), value: descriptionText)
                                .padding(.leading, 16)
                                .padding(.trailing, 8)
                            Spacer()
                        }
                    }
                }
                .frame(height: IslandHoverControlsLayout.descriptionHeight)
                .islandHoverHitRegion(bridge: hoverHitBridge, surface: .moreToggle)
            }

            // Built once the drawer has settled and kept while it is open:
            // opening More then only animates its height and opacity. Built on
            // the click it cost one 30-55 ms frame (2026-11-27 measurement).
            if moreToolsMounted || showsMoreToolsSection {
                IslandHoverMoreToolsSection(
                    tools: hoverStore.unpinnedTools,
                    rowLimit: moreRowLimit,
                    panelWidth: panelWidth,
                    bridge: hoverHitBridge,
                    hitContext: hitTargetContext,
                    mode: mode,
                    hovered: $hoverHitBridge.hoveredMoreControl,
                    shortcut: tileShortcut,
                    onActivate: activateTool
                )
                .frame(height: showsMoreToolsSection
                       ? IslandHoverMoreToolsLayout.sectionHeight(toolCount: hoverStore.unpinnedTools.count, limit: moreRowLimit) : 0,
                       alignment: .top)
                .clipped()
                .opacity(showsMoreToolsSection ? 1 : 0)
                .disabled(!showsMoreToolsSection || hoverHitBridge.hotkeyEditor?.surface == .tile)
                .allowsHitTesting(showsMoreToolsSection && hoverHitBridge.hotkeyEditor?.surface != .tile)
                .accessibilityHidden(!showsMoreToolsSection || hoverHitBridge.hotkeyEditor?.surface == .tile)
            }
            if fieldAtBottom { toolSearchField }
        }
    }


    // MARK: - Tool grid
    // WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md

    /// An added tile is there at once: it fades in within 0.12 s (also a
    /// dissolve under Reduce Motion) while it grows from 0.85 with the
    /// edit's spring. A spring-driven fade from 0.6 left it at about a
    /// quarter of its opacity 50 ms after the click. A removed tile shrinks
    /// and fades with the spring.
    // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
    static let tileTransition = AnyTransition.asymmetric(
        insertion: .scale(scale: 0.85).combined(with: .opacity.animation(.easeOut(duration: 0.12))),
        removal: .scale(scale: 0.6).combined(with: .opacity)
    )

    private var tiles: some View {
        IslandHoverTileGridLayout(rowSpacing: edgeStyle ? 0 : IslandHoverControlsLayout.rowSpacing) {
            // Identity by tool, so a reorder slides tiles instead of redrawing them.
            ForEach(hoverStore.slots, id: \.self) { tool in
                gridTile(tool)
            }
        }
        .padding(.horizontal, IslandHoverControlsLayout.horizontalInset)
        .padding(.vertical, IslandHoverControlsLayout.gridVerticalInset)
    }

    /// The grid scrolls only past four rows; below that it is laid out
    /// directly, with no scroll container to re-measure on every frame.
    @ViewBuilder
    private var toolGrid: some View {
        let count = hoverStore.slots.count
        Group {
            if IslandHoverControlsLayout.requiresScrolling(toolCount: count) {
                ScrollViewReader { gridScroll in
                    ScrollView(.vertical) { tiles }
                        .scrollDisabled(hoverHitBridge.hotkeyEditor != nil)
                        .onChange(of: hoverHitBridge.hotkeyEditor?.tool) { _, tool in
                            if let tool, hoverStore.slots.contains(tool) { gridScroll.scrollTo(tool) }
                        }
                        .onChange(of: revealedTool) { _, tool in
                            guard let tool else { return }
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                gridScroll.scrollTo(tool, anchor: .bottom)
                            }
                            revealedTool = nil
                        }
                }
            } else {
                tiles
            }
        }
        .frame(height: IslandHoverControlsLayout.gridHeight(toolCount: count, edge: edgeStyle), alignment: .top)
        .clipped()
        // Measure the clipped viewport, never the entire scrolling grid.
        .islandHoverHitRegion(bridge: hoverHitBridge, surface: .tile)
    }

    private func gridTile(_ tool: HoverTool) -> some View {
        let editing = hoverHitBridge.hotkeyEditor?.tool == tool
        let width = IslandHoverControlsLayout.tileWidth(panelWidth: panelWidth)
        return ZStack {
            if let editor = hoverHitBridge.hotkeyEditor, editing {
                IslandHoverHotkeyCell(editor: editor, bridge: hoverHitBridge, context: hitTargetContext, width: width)
                    .transition(.opacity)
            } else {
                tileView(for: tool, circleSize: IslandHoverPanelControl.iconSize)
                    .islandHoverHitTarget(
                        bridge: hoverHitBridge,
                        id: IslandHoverHitTargetID(surface: .tile, tool: tool),
                        context: hitTargetContext,
                        action: { activateTool(tool) }
                    )
                    .disabled(tool.isComingSoon || hoverHitBridge.hotkeyEditor != nil)
                    .accessibilityHidden(hoverHitBridge.hotkeyEditor != nil)
                    // Track the actual capsule, excluding row padding and the hint.
                    .onHover { hoverHitBridge.noteTileHover(tool, inside: $0) }
                    .accessibilityActions {
                        Button("Set Hotkey") { hoverHitBridge.editHotkey(for: tool) }
                        if HoverLayoutStore.canUnpin(tool) {
                            Button("Remove from Hover") { hoverHitBridge.unpin(tool) }
                        }
                    }
                    .transition(.opacity)
            }
        }
            .animation(IslandHoverHotkeyCell.transitionAnimation(reduceMotion: reduceMotion), value: editing)
            .overlay(alignment: .top) {
                if hoverHitBridge.hoveredTile == tool, let shortcut = tileShortcut(for: tool) {
                    IslandHoverHotkeyHint(contents: shortcut.contents, width: width, saved: true)
                        .offset(y: -IslandHoverHotkeyHint.savedOffset)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
            .background(IslandHoverTileFrameReporter(tool: tool, space: IslandView.hoverZoneSpace))
            .opacity(hoverHitBridge.reorderingTool == tool || hoverHitBridge.settlingTool == tool ? 0 : 1)
            .frame(height: IslandHoverControlsLayout.rowHeight, alignment: .center)
            // Inserted and removed tiles scale and fade; a reorder moves
            // them (same identity) without a transition.
            .transition(Self.tileTransition)
    }

    // MARK: - More tools
    // WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md

    /// Over the grid only; hidden when every tool is already in the island,
    /// unless the section is open (it then says so and still closes here).
    private var showsMoreToolsToggle: Bool {
        !IslandHoverToolSearch.isFiltering(searchQuery)
            && (moreToolsExpanded || !hoverStore.unpinnedTools.isEmpty)
    }

    private var showsMoreToolsSection: Bool {
        moreToolsExpanded && !IslandHoverToolSearch.isFiltering(searchQuery)
    }

    private func toggleMoreTools() {
        // The strip stays where it is: the section opens and closes below
        // it, so a second click under the same pointer closes it. The drawer
        // grows in the same transaction, so its height and the section's
        // fade move together instead of the drawer jumping first.
        withAnimation(reduceMotion ? nil : IslandHoverHitBridge.reorderAnimation) {
            moreToolsExpanded.toggle()
        }
    }

    private var hoveredMoreShortcut: HotkeyShortcut? {
        guard showsMoreToolsSection, hoverHitBridge.hoveredTile == nil,
              let target = hoverHitBridge.hoveredMoreControl, !target.isPin, let tool = target.tool else { return nil }
        return tileShortcut(for: tool)
    }

    private var descriptionText: String? {
        if let control = hoverHitBridge.hoveredMoreControl, control.isPin, let tool = control.tool, showsMoreToolsSection {
            return "Add \(HoverToolRegistry.info(for: tool).title) to Hover"
        }
        if edgeStyle && outputFastNoticeVisible { return IslandOutputLanguageControl.smartOnlyNotice }
        if showsMoreToolsSection && outputFastNoticeVisible && (descriptionTool == nil || descriptionTool == .outputLang) {
            return IslandOutputLanguageControl.smartOnlyNotice
        }
        return descriptionTool.map { tool in
            HoverToolRegistry.description(for: tool, mode: mode, inputLanguage: selectedLanguage,
                                          outputLanguage: targetLanguage)
        }
    }

    private var hitTargetContext: String {
        "\(panelMode)|\(searchQuery)|\(mode)|\(moreToolsExpanded)|" + hoverStore.slots.map(\.rawValue).joined(separator: ",")
    }

    private var hitTargetSurface: IslandHoverHitTargetID.Surface {
        if panelMode == .edgeShortcuts { return .edgeShortcuts }
        return panelMode == .controls ? (IslandHoverToolSearch.isFiltering(searchQuery) ? .result : .tile) : .navigation
    }

    private var searchMatches: [HoverTool] { IslandHoverToolSearch.results(for: searchQuery) }

    /// While searching, the footer reads the same index as the row highlight,
    /// so the two can never disagree; hovering a row moves that index.
    private var descriptionTool: HoverTool? {
        if IslandHoverToolSearch.isFiltering(searchQuery) {
            return IslandHoverToolSearch.selectedTool(in: searchMatches, at: selectedSearchIndex)
        }
        return hoverHitBridge.hoveredTile ?? (showsMoreToolsSection ? hoverHitBridge.hoveredMoreControl?.tool : nil)
    }

    private func setSearchFocus(_ focused: Bool) {
        guard searchFocused != focused else { return }
        searchFocused = focused
        onSearchFocusChange(focused)
    }

    private func handleSearchCommand(_ command: IslandHoverSearchCommand) {
        let matches = searchMatches
        switch command {
        case .previous, .next:
            if let next = IslandHoverToolSearch.nextSelection(
                current: selectedSearchIndex, direction: command == .next ? 1 : -1, count: matches.count
            ) {
                // The latest input wins: the arrow moves the one highlight
                // away from a row the pointer still rests on.
                selectedSearchIndex = next
            }
        case .activate:
            guard matches.indices.contains(selectedSearchIndex) else { return }
            activateSearchTool(matches[selectedSearchIndex])
        case .cancel:
            if !searchQuery.isEmpty {
                searchQuery = ""
            } else {
                setSearchFocus(false)
            }
        }
    }

    private func activateSearchTool(_ tool: HoverTool) {
        // A "Soon" result stays listed and inert: the search keeps its query and focus.
        if tool.isComingSoon { return }
        if tool == .screenshot { onOpenScreenshot(); return }
        // Capture the tool before changing query/focus; mouse clicks can resign
        // the field editor before the Button fires. Searching never pins it.
        onSearchWillActivate(tool)
        searchQuery = ""
        setSearchFocus(false)
        activateTool(tool)
    }

    private func activateTool(_ tool: HoverTool) {
        // A tool listed with a "Soon" badge does nothing, tile or search row alike.
        if tool.isComingSoon { return }
        if tool == .screenshot { onOpenScreenshot(); return }
        // A tile can be clicked while an empty search field owns the key window.
        // End text entry only after the activation has captured its tool.
        if searchFocused {
            onSearchWillActivate(tool)
            setSearchFocus(false)
        }
        let effect = HoverSlotRouter.effect(for: tool)
        if edgeStyle, let onEdgeAction, !effect.requiresExpansion {
            onEdgeAction(tool)
            return
        }
        switch effect {
        case .toggleDropMode: onToggle()
        case .openSettings: onOpenSettings()
        case .openHotkeys: onOpenHotkeys()
        case .openNotes: onOpenNotes()
        case .toggleMeetingRecord: onToggleMeetingRecord()
        case .openMonitor: onOpenMonitor()
        case .openCalendar: onOpenCalendar()
        case .openTranslate: onOpenTranslate()
        case .openSubtitles: onOpenSubtitles()
        case .openHelpCenter: onOpenHelpCenter()
        case .openScreenshot: onOpenScreenshot()
        case .quit: onQuit()
        case .comingSoon: break
        case .openPanel(let panel):
            switch panel {
            case .calendar: panelMode = .calendar
            case .tasks:
                if !TodoFloatingController.shared.reveal() { panelMode = .tasks }
            case .history: panelMode = .history
            case .notifications: panelMode = .notifications
            case .monitor: panelMode = .monitor
            case .brightness: panelMode = .brightness
            case .vocabularyEditor: panelMode = .vocabularyEditor
            case .caseVault: panelMode = .caseVault
            case .fillerEditor: panelMode = .fillerEditor
            case .switchWords: panelMode = .switchWords
            case .inputLanguagePicker: panelMode = .languagePicker
            case .outputLanguagePicker:
                switch IslandOutputLanguageControl.tap(for: mode) {
                case .openPicker: panelMode = .outputLanguagePicker
                case .showSmartOnlyNotice: showOutputFastNotice()
                }
            }
        }
    }

    private var searchResults: some View {
        // WHY: .project-docs/decisions/2026-11-25-hover-search-row-identity.md
        IslandHoverSearchResultsList(
            query: searchQuery,
            matches: searchMatches,
            selectedIndex: selectedSearchIndex,
            bridge: hoverHitBridge,
            hitContext: hitTargetContext,
            unreadNotifications: notificationHub.unreadCount,
            mode: mode,
            onActivate: activateSearchTool,
            onHover: { tool, index, inside in
                if inside, !tool.isComingSoon { selectedSearchIndex = index }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .islandHoverHitRegion(bridge: hoverHitBridge, surface: .result)
    }

    /// Record keeps its primary shortcut unless an additional one is assigned.
    private func tileShortcut(for tool: HoverTool) -> HotkeyShortcut? {
        hotkeys.toolShortcuts[tool] ?? (tool == .meetingRecord ? hotkeys.meetingRecordShortcut : nil)
    }

    // MARK: - Island tool reorder motion
    // WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md

    /// Lift: hand the floating layer (drawn above the drawer's clip) this
    /// tile's picture and its place. Release or cancel: once the grid laid out
    /// the final order, land the tile on its cell, then tell the bridge. The
    /// phase carries the lift's generation, so a release and a new lift of the
    /// same tile in one display pass still start a new picture.
    private func reorderPhaseChanged(_ phase: IslandHoverHitBridge.ReorderPhase) {
        let stage = hoverHitBridge.stage
        let generation = phase.generation
        /// This lift's picture over its cell (replacing any older lift's).
        func stagePicture(_ tool: HoverTool) -> Bool {
            guard let frame = tileFrameBox.frames[tool] else { return false }
            let picture = tileView(for: tool, circleSize: IslandHoverPanelControl.iconSize)
                .environment(\.islandEdgeStyle, edgeStyle)
                .frame(height: IslandHoverControlsLayout.rowHeight, alignment: .center)
            stage.begin(tool, content: AnyView(picture), origin: CGPoint(x: frame.midX, y: frame.midY),
                        generation: generation)
            return true
        }
        switch phase.state {
        case .idle:
            return
        case .lifted:
            guard let tool = phase.tool, stage.generation != generation || stage.tool == nil,
                  stagePicture(tool) else { return }
            withAnimation(reduceMotion ? nil : IslandHoverReorderMotionCurve.lift) { stage.lifted = true }
        case .removed:
            // Thrown out of the hover: the picture puffs away where it was let
            // go; its cell is already gone and the neighbours close the gap.
            // WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md
            guard let tool = phase.tool, stage.tool == tool, stage.generation == generation else {
                hoverHitBridge.didSettle(generation: generation)
                return
            }
            let motion = hoverHitBridge.motion.translation
            stage.settle = CGPoint(x: stage.origin.x + motion.width, y: stage.origin.y + motion.height)
            withAnimation(reduceMotion ? nil : IslandHoverReorderMotionCurve.vanish) {
                stage.vanished = true
            } completion: {
                hoverHitBridge.didSettle(generation: generation)
            }
        case .settling:
            guard let tool = phase.tool else {
                hoverHitBridge.didSettle(generation: generation)
                return
            }
            if stage.tool != tool || stage.generation != generation {
                // This lift and its release reached the view in one display
                // pass: give this lift its picture (it replaces an older
                // one) and land it like any other.
                guard stagePicture(tool) else {
                    stage.clear(generation: stage.generation)
                    hoverHitBridge.didSettle(generation: generation)
                    return
                }
                stage.lifted = true
            }
            // A cancel restores the order in the same pass; land on the final cell.
            DispatchQueue.main.async {
                guard hoverHitBridge.reorderPhase == phase, stage.generation == generation else { return }
                let motion = hoverHitBridge.motion.translation
                let target = tileFrameBox.frames[tool].map { CGPoint(x: $0.midX, y: $0.midY) }
                    ?? CGPoint(x: stage.origin.x + motion.width, y: stage.origin.y + motion.height)
                withAnimation(reduceMotion ? nil : IslandHoverReorderMotionCurve.land) {
                    stage.settle = target
                    stage.lifted = false
                } completion: {
                    // A newer lift owns the layer now; its own landing ends it.
                    hoverHitBridge.didSettle(generation: generation)
                }
            }
        }
    }

    private func tileView(for tool: HoverTool, circleSize: CGFloat) -> some View {
        let presentation = HoverToolPresentation.resolve(
            tool: tool, mode: mode,
            inputLanguage: selectedLanguage, outputLanguage: targetLanguage,
            meetingRecordingActive: meetingRecordingActive,
            brightness: brightnessStatus
        )
        let info = HoverToolRegistry.info(for: tool)
        // VoiceOver can discover the binding without moving the pointer.
        let shortcut = tileShortcut(for: tool).map { " Hotkey \(HotkeySettingRow.spokenKeys($0.contents))" } ?? ""
        let title = edgeStyle && (tool == .dropMode || tool == .screenshot)
            ? tool.edgeTitle(mode: mode) : presentation.title
        return IslandHoverPanelControl(
            title: title,
            systemImage: tool == .dropMode ? IslandDropModeControl.systemImage(for: mode) : info.sfSymbol,
            pdfResource: nil,
            iconPresentation: languageIconPresentation(for: tool),
            label: presentation.status,
            circleSize: circleSize,
            accessibilityLabel: title,
            isDimmed: (tool == .outputLang && mode == .fast) || tool.isComingSoon,
            isRecording: tool == .meetingRecord && meetingRecordingActive,
            showsDot: tool == .notifs && notificationHub.unreadCount > 0,
            badge: tool.comingSoonBadge,
            width: IslandHoverControlsLayout.tileWidth(panelWidth: panelWidth),
            action: { activateTool(tool) }
        )
        .accessibilityHint(info.description + shortcut)
    }

    private var brightnessStatus: HoverBrightnessStatus? {
        guard brightness.isAvailable else { return nil }
        return brightness.isExtraOn ? .extra : .level(brightness.level)
    }

    private func languageIconPresentation(for tool: HoverTool) -> IslandHoverIconPresentation? {
        switch tool {
        case .inputLang: return IslandLanguageControl.hoverIconPresentation(for: selectedLanguage)
        case .outputLang:
            if edgeStyle && targetLanguage == nil { return .systemImage(tool.edgeSymbol(mode: mode)) }
            return IslandLanguageControl.hoverIconPresentation(for: targetLanguage)
        default: return nil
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
    @State private var searchFocused = false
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
                        text: $query,
                        isFocused: searchFocused
                    )
                    .switchLayoutOnTyping()
                }
                .padding(.horizontal, 8)
                .frame(width: inputFrame.width, height: inputFrame.height)
                .background(
                    Capsule()
                        .fill(IslandInk.color.opacity(0.14))
                )
                .overlay(
                    Capsule()
                        .stroke(IslandInk.color.opacity(0.18), lineWidth: 0.8)
                )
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
            .animation(.easeOut(duration: 0.10), value: hoveredChip?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            placeholderStartDate = Date()
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
        .onChange(of: query) { _, newValue in
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                expandedLanguageGroup = nil
            }
            hoveredChip = nil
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
    }
}

@MainActor
private struct IslandLanguageSearchField: NSViewRepresentable {
    @Binding var text: String
    let isFocused: Bool

    func makeNSView(context: Context) -> IslandLanguageSearchTextView {
        let textView = IslandLanguageSearchTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.string = text
        textView.shouldAutoFocusOnWindowAttach = isFocused
        Self.configure(textView)
        return textView
    }

    func updateNSView(_ textView: IslandLanguageSearchTextView, context: Context) {
        context.coordinator.parent = self
        textView.delegate = context.coordinator
        textView.shouldAutoFocusOnWindowAttach = isFocused
        Self.configure(textView)

        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            let location = min(selectedRange.location, text.utf16.count)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }

        if isFocused, textView.window?.firstResponder !== textView {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
            }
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
            commandSelector == #selector(NSResponder.insertNewline(_:))
        }
    }
}

@MainActor
private final class IslandLanguageSearchTextView: NSTextView {
    var shouldAutoFocusOnWindowAttach = false

    var languageCursorColor: NSColor {
        NSColor(
            white: IslandLanguageInputStyle.cursorWhiteComponent,
            alpha: IslandLanguageInputStyle.cursorAlpha
        )
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard shouldAutoFocusOnWindowAttach, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if window.firstResponder !== self {
                window.makeFirstResponder(self)
            }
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

    var body: some View {
        TimelineView(
            .periodic(
                from: startDate,
                by: IslandLanguageControl.placeholderIntervalSeconds / 10
            )
        ) { context in
            Text(
                IslandLanguageControl.placeholder(
                    at: context.date.timeIntervalSince(startDate)
                )
            )
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(IslandInk.color.opacity(0.42))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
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
                chip(option, frame: grid.pinnedFrames[index])
            }

            // Flags never draw outside the drawer: rows beyond its height
            // scroll inside this clipped viewport, which also bounds hit-testing.
            // WHY: .project-docs/decisions/2026-11-28-language-picker-scrolls-inside-panel.md
            ScrollView(.vertical) {
                ZStack {
                    ForEach(Array(scrolling.enumerated()), id: \.element.id) { index, option in
                        chip(option, frame: grid.contentFrame(grid.flagFrames[index]))
                    }
                }
                .frame(width: viewport.width, height: grid.contentHeight)
            }
            .scrollDisabled(!grid.requiresScrolling)
            .scrollIndicators(grid.requiresScrolling ? .automatic : .hidden)
            // A new result set starts at its first row.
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
        .position(x: frame.midX, y: frame.midY)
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
    let action: () -> Void
    /// Hover state with the chip's frame in the picker panel's space; sent
    /// again when the frame moves (scrolling) while hovered.
    let onHoverChange: (Bool, CGRect) -> Void

    @State private var hovering = false
    @State private var panelFrame: CGRect = .zero

    var body: some View {
        let usesCapsuleChrome = showsLanguageLabel
            || IslandLanguageFlagChipStyle.usesCapsuleChrome(for: option)

        chipContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                Group {
                    if usesCapsuleChrome {
                        Capsule()
                            .fill(backgroundOpacity)
                    }
                }
            )
            .overlay(
                Group {
                    if usesCapsuleChrome {
                        Capsule()
                            .stroke(IslandInk.color.opacity(selected ? 0.34 : 0.08), lineWidth: 0.7)
                    }
                }
            )
            .scaleEffect(hovering ? IslandLanguageFlagChipStyle.hoverScale(for: option) : 1)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(IslandLanguagePickerPanel.coordinateSpaceName))
            } action: { frame in
                panelFrame = frame
                if hovering { onHoverChange(true, frame) }
            }
            .onHover { isHovering in
                hovering = isHovering
                onHoverChange(isHovering, panelFrame)
            }
            .onTapGesture { action() }
            .animation(.easeOut(duration: 0.10), value: hovering)
            .accessibilityLabel(IslandLanguageControl.nameHint(for: option))
            .accessibilityAddTraits(.isButton)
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

    private var backgroundOpacity: Color {
        if selected {
            return IslandInk.color.opacity(0.22)
        }
        return IslandInk.color.opacity(hovering ? 0.16 : 0.08)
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


// MARK: - Orb slot

private struct IslandOrbSlot: View {
    let compactHeight: CGFloat
    let orbMode: VoiceOrbMode
    let orbLevels: [Float]
    /// To-do tasks marked for the next Agent request show as a count on the orb.
    @ObservedObject private var todoContext = TodoAgentContext.shared

    /// Visual canvas size for the orb inside the compact pill. Sized so
    /// the orb almost touches the top and bottom of the pill — `compactHeight
    /// - 4` leaves ~2pt breathing room on each side at the default 38pt
    /// notch height (≈ 34pt orb). Scales naturally with the pill height
    /// so the "slightly inside the edge" feel holds on any screen.
    private var orbCanvas: CGFloat { max(0, compactHeight - 4) }

    private var orbScale: CGFloat {
        guard VoiceOrbView.canvasSize > 0 else { return 1 }
        return orbCanvas / VoiceOrbView.canvasSize
    }

    var body: some View {
        VoiceOrbView(
            mode: orbMode,
            levels: orbLevels,
            isDarkBackground: true
        )
        .frame(
            width: VoiceOrbView.canvasSize,
            height: VoiceOrbView.canvasSize
        )
        .scaleEffect(orbScale)
        .frame(width: orbCanvas, height: orbCanvas)
        // Smooth the mode swap. VoiceOrbView already animates its
        // internal composition transitions, but the parent-level
        // spring keeps surrounding layout coherent with the orb's
        // own crossfade.
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: orbMode)
        .overlay(alignment: .bottomTrailing) {
            if !todoContext.attached.isEmpty {
                Text("\(todoContext.attached.count)")
                    .font(.system(size: 9, weight: .bold)).monospacedDigit()
                    .foregroundStyle(.black)
                    .frame(minWidth: 13, minHeight: 13)
                    .background(.white, in: Circle())
                    .offset(x: 3, y: 1)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
                    .accessibilityLabel("\(todoContext.attached.count) To-do tasks go with the next Agent request")
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: todoContext.attached.count)
    }
}

private struct IslandHideButton: View {
    let compactHeight: CGFloat
    let isHidden: Bool
    let action: () -> Void

    private var orbCanvas: CGFloat { max(0, compactHeight - 4) }
    private var iconSize: CGFloat { max(12, orbCanvas * 0.5) }

    var body: some View {
        Button(action: action) {
            Image(systemName: isHidden ? "eye.slash.fill" : "eye.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white.opacity(isHidden ? 0.62 : 0.92))
                .frame(width: orbCanvas, height: orbCanvas)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isHidden ? "Show Hover and Music" : "Hide Hover and Music")
        .accessibilityLabel(isHidden ? "Show Hover and Music" : "Hide Hover and Music")
    }
}

// MARK: - Trigger orbs (right side of the pill)
