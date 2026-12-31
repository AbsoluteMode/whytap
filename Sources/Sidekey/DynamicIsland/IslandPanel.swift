import AppKit
import Combine
import SwiftUI

/// Pure geometry for agent-surface hit zones inside the (already
/// enlarged) host window bounds. Top-right anchored like the rest of the
/// island stack.
struct IslandAgentHitZones {
    let boundsSize: CGSize
    let compactSize: CGSize
    let rightAgentZoneWidth: CGFloat
    let wingWidth: CGFloat
    let wingGap: CGFloat
    let answerSize: CGSize
    var rowOffset: CGSize = .zero

    /// The extension beyond the compact row moves with its visible face.
    var wingRect: CGRect {
        CGRect(
            x: boundsSize.width - rightAgentZoneWidth + rowOffset.width,
            y: boundsSize.height - compactSize.height - rowOffset.height,
            width: wingWidth,
            height: compactSize.height
        )
    }

    /// The card keeps its trailing anchor when the review control moves.
    var answerRect: CGRect {
        return CGRect(
            x: boundsSize.width - rightAgentZoneWidth - answerSize.width,
            y: boundsSize.height - (rowOffset.height > 0 ? 0 : compactSize.height + wingGap) - answerSize.height,
            width: answerSize.width,
            height: answerSize.height
        )
    }

    /// The non-activating window handles the first click on the ✕ above
    /// the card. Measure from the rendered wing, including its review offset.
    var answerCloseHotspot: CGRect {
        // The close controls ([✕] [Esc]) now live in the WING (the
        // `.answerControls` face), not over the card — so the whole cluster is
        // the dismiss target: a click anywhere on it cancels the flow. The
        // cluster sits in the compact-row band; its right edge is the controls
        // face's right edge (pill right `wingRect.minX` + the face's small
        // extension), and it is `agentWingAnswerControlsWidth` wide.
        let slop: CGFloat = 4
        let controlsWidth = IslandFrameLayout.agentWingAnswerControlsWidth
        let ext = IslandFrameLayout.agentWingExtension(faceWidth: controlsWidth)
        let right = wingRect.minX + ext
        return CGRect(
            x: right - controlsWidth - slop,
            y: boundsSize.height - compactSize.height - slop,
            width: controlsWidth + slop * 2,
            height: compactSize.height + slop * 2
        )
    }
}

/// Matching screen/bounds-space geometry for a drawer centered under the pill.
/// The drawer and its transition corridor share the compact island width.
struct IslandHoverPanelHitZone {
    let compactFrame: CGRect
    let bandHeight: CGFloat
    var panelWidth: CGFloat { compactFrame.width }

    static func compact(in host: CGRect, size: CGSize) -> CGRect {
        CGRect(x: host.maxX - IslandFrameLayout.rightAgentZoneWidth - size.width,
               y: host.maxY - size.height, width: size.width, height: size.height)
    }

    /// The Edge host can move after placement. Keep pointer routing and Notify
    /// on the same surface AppKit hit-tests, including the last row of Case.
    @MainActor
    static func onScreen(compactFrame: CGRect, bandHeight: CGFloat, commandInset: CGFloat,
                         edgeWindow: NSWindow?) -> Self {
        var anchor = compactFrame
        if let edgeWindow, let host = edgeWindow.contentView {
            let frame = host.convert(host.bounds, to: nil)
            anchor = edgeWindow.convertToScreen(compact(in: frame, size: compactFrame.size))
        }
        return Self(compactFrame: anchor.offsetBy(dx: 0, dy: -commandInset), bandHeight: bandHeight)
    }

    /// Equal-width surfaces need no extra space beyond the island edges.
    static func leftOverhang(compactWidth: CGFloat) -> CGFloat { 0 }

    /// The original notification slot also fits the 280pt preview and 8pt gap.
    /// An answer moved left by the tools fills it, with its × beyond the card.
    static func leftHostReservation(compactWidth: CGFloat) -> CGFloat {
        IslandFrameLayout.leftNotificationWidth + IslandFrameLayout.answerCloseReach
    }

    /// The row with both transparent margins, while the Agent can use them.
    static func hostWidth(compactWidth: CGFloat) -> CGFloat {
        leftHostReservation(compactWidth: compactWidth) + compactWidth + IslandFrameLayout.rightAgentZoneWidth
    }

    private var transitionHeight: CGFloat {
        min(max(0, bandHeight), IslandDropModeControl.detachedPanelGap)
    }

    var transitionFrame: CGRect {
        CGRect(x: compactFrame.minX, y: compactFrame.minY - transitionHeight,
               width: compactFrame.width, height: transitionHeight)
    }

    var drawerFrame: CGRect {
        CGRect(x: compactFrame.midX - panelWidth / 2,
               y: compactFrame.minY - max(0, bandHeight),
               width: panelWidth, height: max(0, bandHeight - transitionHeight))
    }

    var activeFrames: [CGRect] {
        [transitionFrame, drawerFrame].filter { !$0.isEmpty }
    }

    var expandedFrame: CGRect {
        activeFrames.reduce(compactFrame) { $0.union($1) }
    }
}

/// `NSHostingView` subclass that forwards mouse events only inside the
/// rendered island bounds.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    /// Compact-pill rendered size. Set by `IslandPanel` when the frame
    /// is computed.
    var compactSize: CGSize = CGSize(
        width: IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth,
        height: IslandFrameLayout.defaultCompactHeight
    )
    var expandedSize: CGSize = CGSize(
        width: IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth,
        height: IslandFrameLayout.defaultCompactHeight + IslandDropModeControl.hoverPanelHeight
    )
    var acceptsExpandedHitTesting = false

    /// Width of the active left morph zone (the notification pill). `0` when
    /// no notification is on screen. When non-zero the window has grown
    /// leftward by this amount and the island content is trailing-aligned, so
    /// the hittable region spans the full bounds width (pill + island) instead
    /// of the usual centered compact/expanded rect.
    var leftZoneWidth: CGFloat = 0

    /// Agent surfaces: zero/nil when the agent flow is idle. The window is
    /// PERMANENTLY grown RIGHTWARD by `rightAgentZoneWidth` (and downward),
    /// so the compact/expanded right anchor below ALWAYS shifts left by that
    /// amount (see `acceptsEvent`). `agentActive` gates only whether these
    /// wing/answer rects are hittable — when idle the reserved zone is empty
    /// and transparent.
    var agentWingWidth: CGFloat = 0
    var rowOffset: CGSize = .zero
    var agentAnswerSize: CGSize = .zero
    var edge: EdgeAnchor = .defaultPosition
    var commandInset: CGFloat {
        guard acceptsExpandedHitTesting else { return 0 }
        return EdgeCommandLayout.drawerInset(anchor: edge, bandHeight: expandedSize.height - compactSize.height,
                                             answerHeight: agentAnswerSize.height)
    }
    var answerOffset: CGFloat {
        acceptsExpandedHitTesting ? edge.answerOffset(compactWidth: compactSize.width) : 0
    }
    var agentActive: Bool = false
    var updatePresentation: EdgePresentation?

    /// Keeps measured Retry/Close targets available while the failure is
    /// visible, including when the hover drawer is closed.
    var agentRetryActive: Bool = false

    /// `true` while the compact host is inactive after the
    /// idle timeout (`AppState.idleVisibility == .hiddenIdle`). Collapses the
    /// compact hit-rect to nothing so the invisible pill is click-through — the
    /// window keeps its geometry (never `orderOut`) but claims no compact clicks.
    /// The blocker set (spec §3) guarantees this is only ever `true` when no
    /// agent / notification / hover surface is present, so gating the
    /// compact rect alone is sufficient.
    var idleHidden: Bool = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard acceptsEvent(at: point) else { return nil }
        return super.hitTest(point)
    }

    private func acceptsEvent(at point: NSPoint) -> Bool {
        if agentActive {
            let zones = IslandAgentHitZones(
                boundsSize: bounds.size,
                compactSize: compactSize,
                rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth,
                wingWidth: agentWingWidth,
                wingGap: IslandFrameLayout.agentWingGap,
                answerSize: agentAnswerSize, rowOffset: rowOffset
            )
            if agentWingWidth > 0, zones.wingRect.contains(point) { return true }
            if agentAnswerSize != .zero, zones.answerRect.offsetBy(dx: answerOffset, dy: 0).contains(point) { return true }
        }

        // Idle-hidden: the compact host is inactive, so it must
        // not eat clicks — the window stays put but the compact content is
        // click-through. The agent / notification surfaces are checked
        // ABOVE and still claim their clicks if present (defense-in-depth; the
        // blocker set means they aren't while idle). Only the compact/expanded
        // island rect below is suppressed.
        if idleHidden {
            return false
        }

        // The compact pill keeps its own right anchor. A wider drawer is
        // centered below it; never expand the compact menu-bar hit rectangle.
        let compactRect = IslandHoverPanelHitZone.compact(in: bounds, size: compactSize)
        if let presentation = updatePresentation, let update = presentation.update {
            if update.action(at: point, in: presentation.row(in: compactRect)) != nil { return true }
        } else if compactRect.offsetBy(dx: rowOffset.width, dy: -rowOffset.height).contains(point) { return true }
        if leftZoneWidth > 0 {
            let notificationRect = CGRect(x: compactRect.minX - leftZoneWidth, y: compactRect.minY,
                                          width: compactSize.width + leftZoneWidth, height: compactSize.height)
            if notificationRect.contains(point) { return true }
        }
        guard acceptsExpandedHitTesting else { return false }
        let hover = IslandHoverPanelHitZone(compactFrame: compactRect.offsetBy(dx: 0, dy: -commandInset),
            bandHeight: expandedSize.height - compactSize.height)
        return hover.activeFrames.contains { $0.contains(point) }
    }
}

enum IslandPanelFramePolicy {
    static func windowFrame(
        compactFrame: NSRect,
        expandedFrame: NSRect,
        acceptsExpandedHitTesting: Bool
    ) -> NSRect {
        // Keep the top-level window stable; mouse routing below decides
        // whether only the compact island or the full hover panel is active.
        expandedFrame
    }

    /// Grow only the host's left edge, leaving all right/top-anchored pill,
    /// and agent coordinates unchanged. IslandView reserves the same
    /// extra width inside its top-leading root; the empty area stays visual
    /// capacity, not an additional mouse-active region.
    static func reservingHoverPreview(in hostFrame: NSRect, compactFrame: NSRect) -> NSRect {
        let minX = min(hostFrame.minX, compactFrame.minX
            - IslandHoverPanelHitZone.leftHostReservation(compactWidth: compactFrame.width))
        return NSRect(x: minX, y: hostFrame.minY, width: hostFrame.maxX - minX,
                      height: hostFrame.height)
    }

    /// Hosting-view frame for the window AppKit actually created.
    ///
    /// AppKit snaps a window frame outward to whole points (a requested
    /// 660.5 pt height becomes 661 pt with the top kept at the screen edge).
    /// The island content is pinned to the host's TOP, while a host frame
    /// starts at the window's BOTTOM-left: sizing the host to the requested
    /// height left `actual - requested` (0.5 pt = one Retina pixel) of
    /// wallpaper above the island whenever the camera band
    /// (`safeAreaInsets.top`) is fractional, e.g. 27.5 pt. The height
    /// therefore follows the actual window; the width stays the requested
    /// width so the right-anchored hit zones keep their current x.
    /// WHY: .project-docs/decisions/2026-11-26-island-host-fills-window-height.md
    static func hostFrame(requestedWindowFrame: NSRect, actualWindowFrame: NSRect) -> NSRect {
        NSRect(
            x: 0,
            y: 0,
            width: requestedWindowFrame.width,
            height: max(requestedWindowFrame.height, actualWindowFrame.height)
        )
    }

    static func hitTestSize(
        compactSize: CGSize,
        expandedSize: CGSize,
        acceptsExpandedHitTesting: Bool
    ) -> CGSize {
        acceptsExpandedHitTesting ? expandedSize : compactSize
    }
}

enum IslandPanelMouseEventPolicy {
    /// The idle WAKE zone (founder feedback 2026-07-06): the compact pill's
    /// SCREEN rect (`IslandFrameLayout.islandFrame` — centered under the
    /// notch) inflated by `padding`. The window itself is permanently
    /// agent-wide, so gating the wake on `windowFrame.contains` made ANY
    /// mouse sweep across the top of the screen reveal the island; and the
    /// pill is NOT window-edge-aligned, so deriving its rect from the window
    /// frame put the zone off the pill entirely (second founder report:
    /// hover didn't wake at all). Take the authoritative screen-space rect.
    static func idleWakeZone(compactFrame: NSRect, padding: CGFloat) -> NSRect {
        compactFrame.insetBy(dx: -padding, dy: -padding)
    }

    /// `true` when the window should ignore the mouse at `cursor` — i.e. the
    /// cursor is over NONE of the rendered island surfaces. The window is a
    /// transparent, permanently agent-sized overlay; it must claim events over
    /// each rendered rect individually and pass everything else through.
    static func shouldIgnoreMouseEvents(cursor: NSPoint, activeFrames: [NSRect]) -> Bool {
        // Membership in ANY rendered rect — NOT their bounding union. A union
        // would re-open the dead-zone: the empty gap between the pill, wing and
        // answer card falls inside the bbox but over no content, so AppKit would
        // eat the event (ignoresMouseEvents == false + hitTest nil) instead of
        // passing it to the app below.
        !activeFrames.contains { $0.contains(cursor) }
    }

    /// The screen-space rects the window claims mouse events over — one per
    /// RENDERED island surface, never a bounding union (see
    /// `shouldIgnoreMouseEvents`). Pure so the per-surface gating stays
    /// unit-testable: every rect listed here MUST have visible content behind
    /// it, because a claimed rect over nothing eats the event (`hitTest` nil)
    /// instead of passing it to the app below.
    static func activeFrames(
        compactFrame: NSRect,
        expandedFrame: NSRect,
        leftNotificationFrame: NSRect,
        agentSurfaceFrames: [NSRect],
        idleHidden: Bool,
        expanded: Bool,
        notificationActive: Bool,
        hoverFrames: [NSRect]? = nil,
        showsCompact: Bool = true
    ) -> [NSRect] {
        var frames: [NSRect] = []
        // Idle-hidden: the compact host is inactive, so its rect
        // must NOT claim mouse events (the invisible pill would eat clicks). The
        // blocker set guarantees no agent / notification surface is up
        // while idle, so this simply drops the compact/expanded content frame.
        if !idleHidden {
            if expanded, let hoverFrames {
                if showsCompact { frames.append(compactFrame) }
                frames.append(contentsOf: hoverFrames)
            } else if expanded || showsCompact {
                frames.append(expanded ? expandedFrame : compactFrame)
            }
        }
        if notificationActive {
            frames.append(leftNotificationFrame)
        }
        frames.append(contentsOf: agentSurfaceFrames)
        return frames
    }

    /// Hit-zone size for the agent answer card. Tracks the ACTUAL rendered card
    /// height so the claimed rect ends with the visible card — a fixed
    /// reservation left a tall empty band below short answers that ate clicks
    /// for windows underneath the screenSaver-level island. `.zero` until the
    /// card is measured (and when hidden) so no premature dead zone opens.
    static func agentAnswerHitSize(visible: Bool, contentHeight: CGFloat, width: CGFloat,
                                   showingDecision: Bool = false) -> CGSize {
        // Release the card area as soon as the choice moves into the wing.
        guard visible, !showingDecision, contentHeight > 0 else { return .zero }
        return CGSize(width: width, height: contentHeight)
    }
}

/// Borderless host for Edge tools and answers. The separate fan owns
/// the ring, search, command list and input strip.
///
/// **Lifecycle**: `IslandPanel.shared` lazily constructs a single
/// panel on first access. `show()` / `hide()` / `toggle()` are
/// idempotent.
///
/// The hosted `IslandView` derives its live visual state from
/// `AppState.phase` and `AppState.agentPhase`.
@MainActor
final class IslandPanel: NSPanel {

    static let shared = IslandPanel()

    /// Apply the Settings -> Other "Screenshot protection" toggle to the live
    /// island window. `.none` hides the panel from screenshots / screen
    /// shares; `.readOnly` is AppKit's default (visible, not remotely
    /// controllable).
    static func setScreenshotProtectionEnabled(_ enabled: Bool) {
        shared.sharingType = enabled ? .none : .readOnly
        shared.edgeFan?.sharingType = shared.sharingType
        TodoFloatingController.shared.panel?.sharingType = enabled ? .none : .readOnly
        if MonitorWindowController.shared.isWindowLoaded {
            MonitorWindowController.shared.window?.sharingType = enabled ? .none : .readOnly
        }
        shared.caseAlert?.matchScreenshotProtection(of: shared)
    }

    private var isShown: Bool = false

    /// Strong-typed reference to the hosting view so we can update its
    /// compact/expanded hit-test sizes on screen changes.
    private var host: ClickThroughHostingView<IslandView>!
    private var acceptsKeyboardFocus = false
    private var historyKeyboardObservation: AnyCancellable?
    var historyFocus: () -> AutoPasteEngine.ReturnedField? = { nil }
    private var historyHandoff = HistoryKeyboardHandoff()
    private var caseHistoryObservation: AnyCancellable?
    private var pendingCaseAlert: Task<Void, Never>?
    private var caseAlert: CaseHistoryAlertPanel?
    private var tasksPointerPanel: EdgeTasksPointerPanel?
    private var casePinObservation: AnyCancellable?
    private var casePinID: UUID?
    private var caseClosePress: UUID?
    private let caseEscape = EscapeCloseEventMonitor(priority: true)

    private var permissionObservation: AnyCancellable?
    private var approvalKeys: AgentApprovalKeys { agentFlow.responseStoreForViews.approvalKeys }
    private let approvalHotkeys = AgentApprovalHotkeys()
    private var approvalFocusObservation: AnyCancellable?
    private var approvalFallbackFocus: AnyCancellable?
    private let hoverHitBridge = IslandHoverHitBridge()
    private var edgeFan: EdgeFanPanel?
    private var edgePresentation: EdgePresentation?
    private let agentPanelChanges = PassthroughSubject<Void, Never>()
    // Route real pointer events against the layout applied to the host.
    // A screen, drawer or companion change computes and installs a new one.
    private var appliedLayout: Layout?

    func openEdgeFromShortcut() {
        guard isShown, edgePresentation?.fan != nil else { return }
        edgeFan?.openFromShortcut()
    }

    /// Wait for the composer to release Edge, then for the actual drawer
    /// and its AppKit hit area. Posting a SwiftUI request alone proves neither.
    func showForAgent(_ target: AgentPanelTarget, canOpen: () -> Bool,
                      present: (HoverInlinePanel) -> Void) async throws -> AgentPanelRequest.Outcome {
        let (updates, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observation = agentPanelChanges.sink { signal.yield(()) }
        let deadline = Task {
            try await Task.sleep(for: .seconds(1))
            signal.finish()
        }
        let state = AppState.shared
        var pending: HoverPanelRequest?
        defer {
            observation.cancel()
            deadline.cancel()
            signal.finish()
            if let pending, state.programmaticHoverPanelRequest == pending {
                state.programmaticHoverPanelRequest = nil
                if host?.acceptsExpandedHitTesting != true { state.programmaticHoverExpansion = false }
            }
        }
        signal.yield(())
        for await _ in updates {
            try Task.checkCancellation()
            guard isShown, isVisible, let edgeFan else { return .unavailable }
            guard let fan = edgePresentation?.fan, !fan.hasRequest else { return .busy }
            guard canOpen() else { return .busy }
            if let pending, pending != state.programmaticHoverPanelRequest { return .unconfirmed }
            if case .drawer(let panel) = target, fan.drawerOpen {
                guard fan.command == IslandView.panelMode(for: panel, mode: fan.dropMode).edgeTool else { return .busy }
                if host?.acceptsExpandedHitTesting == true && !idleHidden { return .shown }
                continue
            }
            guard pending == nil else { continue }
            guard !fan.drawerOpen, !hoverHitBridge.holdsDrawer else { return .busy }
            guard fan.acceptsTools, !agentComposerPanel.isVisible else { continue }
            switch target {
            case .edge:
                return edgeFan.showSearchForAgent() ? .shown : .busy
            case .drawer(let panel):
                present(panel)
                guard let request = state.programmaticHoverPanelRequest,
                      request.panel == panel else { return .unconfirmed }
                pending = request
            case .settings:
                return .unavailable
            }
        }
        try Task.checkCancellation()
        return .unconfirmed
    }

    // The composer can keep keyboard focus while Drop owns the ring.
    // Reserve its actual windows before placing the transcript and popups.
    private var dropObstacles: [CGRect] {
        agentComposerPanel.occupiedFrames + EdgePopupCoordinator.shared.hostObstacles
    }

    private func syncDropObstacles() {
        edgeFan?.dropObstacles = dropObstacles
    }

    private func syncEdgeFan() {
        let screen = IslandScreenResolver.currentDescriptor()
        defer { syncCompanions() }
        guard isShown, let status = edgePresentation?.displayedFan else {
            if edgeFan?.isVisible == true { edgeFan?.hideFan() }
            return
        }
        let fan = edgeFan ?? EdgeFanPanel(flow: agentFlow)
        edgeFan = fan
        fan.sharingType = sharingType
        fan.onLayoutChange = { [weak self] in
            guard let self, self.isShown else { return }
            if self.edgePresentation?.showsIsland == true {
                self.apply(layout: self.currentLayout(), display: true,
                           expanded: self.host?.acceptsExpandedHitTesting == true)
            }
            self.syncCompanions()
        }
        syncDropObstacles()
        EdgePopupCoordinator.shared.onTranslationChange = { [weak self] in
            self?.syncDropObstacles()
            self?.edgeFan?.onLayoutChange()
        }
        fan.onAction = { [weak self] target in
            guard let self, self.isShown, self.edgePresentation?.fan != nil else { return }
            self.onIslandMouseActivity()
            self.hoverHitBridge.edgeActions.send(target)
        }
        fan.present(anchor: screen.edge, visible: screen.visibleFrame, status: status)
    }

    private func syncCompanions() {
        guard isShown else { return }
        syncTasksPointerPanel()
        guard let presentation = edgePresentation else {
            EdgePopupCoordinator.shared.follow(nil)
            return
        }
        let fan = edgeFan?.isVisible == true ? edgeFan : nil
        let anchor = fan?.currentAnchor ?? EdgeFanPreferences.shared.edge
        let composer = agentComposerPanel.occupiedFrames
        let slot = presentation.fan?.popupSlot(at: anchor, in: IslandScreenResolver.currentDescriptor().visibleFrame,
                                               editor: composer.first, dropSlot: fan?.currentLayout.dropSlot)
        var cluster = EdgePopupLayout(anchor: anchor,
                                      expanded: fan?.isExpanded == true,
                                      voice: presentation.fan?.voice != nil,
                                      answerRing: presentation.displayedFan?.showsFullRing == true,
                                      indicatorVoice: presentation.indicator?.voice != nil,
                                      answerClose: presentation.fan?.closesAnswer == true,
                                      expandedBounds: fan?.isExpanded == true ? fan?.surfaceBounds : nil,
                                      dropSlot: slot)
        if presentation.showsIsland {
            let layout = currentLayout()
            let row = presentation.row(in: layout.compactFrame)
            cluster.occupied = agentSurfaceScreenFrames()
            if let card = agentAnswerScreenFrame() {
                // Keep Notify and requests off the × beside the card.
                cluster.occupied.append(presentation.answerFootprint(card, at: cluster.anchor))
            }
            if presentation.showsRow {
                cluster.occupied.append(presentation.update?.footprint(in: row) ?? row)
            }
            if host?.acceptsExpandedHitTesting == true {
                cluster.occupied.append(hoverPanelHitZone(layout: layout).drawerFrame)
            }
        }
        cluster.occupied += composer
        if let hint = fan?.onboardingHintBounds { cluster.occupied.append(hint) }
        if let hint = fan?.editHintBounds { cluster.occupied.append(hint) }
        EdgePopupCoordinator.shared.follow(cluster, feedback: presentation.feedback)
    }

    private func syncTasksPointerPanel() {
        guard isShown, isVisible, !idleHidden, host?.acceptsExpandedHitTesting == true,
              EdgeTasksPointerPanel.covers(edgePresentation) else {
            tasksPointerPanel?.dismiss()
            tasksPointerPanel = nil
            return
        }
        let drawer = hoverPanelHitZone(layout: appliedLayout ?? currentLayout()).drawerFrame
        let panel = tasksPointerPanel ?? EdgeTasksPointerPanel(frame: drawer)
        tasksPointerPanel = panel
        panel.follow(self, drawer: drawer)
    }

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    /// Height of the hover band below the compact island. Defaults to the
    /// tile-grid band; `IslandView` reports a taller band while the History
    /// inline panel is on screen (`onHoverPanelBandHeightChange`) so the
    /// hit-test rect and mouse routing cover the full panel — without this
    /// the lower half of a tall panel ignores hover/clicks.
    private var hoverBandHeight: CGFloat = IslandDropModeControl.hoverPanelHeight

    /// Always `false` since the notification pill moved to
    /// the removed notification overlay; the left-zone geometry it used to drive is
    /// retired with it (Approach B).
    private var notificationActive = false

    /// Local mirror of `AppState.idleVisibility == .hiddenIdle`. Threaded onto
    /// the host to gate the compact hit-rect (click-through while idle) and
    /// mirrored via `AppState` into `IslandView` for the fade-out.
    private var idleHidden = false
    private var idleVisibilityCancellable: AnyCancellable?

    /// Fired when a mouse event lands inside the island's window frame — the
    /// broad wake-zone (spec §4.1). Wired by `AppDelegate` to the idle
    /// controller's `registerActivity()`, which wakes `.hiddenIdle → .active`
    /// instantly and resets the idle timer. Carries NO event payload
    /// (invariant #2). Default no-op so the panel works before wiring.
    var onIslandMouseActivity: () -> Void = {}

    /// Fired when the cursor enters/leaves the island's rendered content
    /// (blocker B10, spec §3). Wired by `AppDelegate` to the controller's
    /// `setHovered(_:)` so a stationary hover holds `.active`. Default no-op.
    var onIslandHoverChange: (Bool) -> Void = { _ in }

    /// Recompute idle blockers on the current flow, including the initial
    /// state of a replacement installed at launch or on full wake.
    var onAgentFlowChange: () -> Void = {}

    /// A keyboard-opened drawer stays up independently of the pointer.
    var onIslandDrawerChange: (Bool) -> Void = { _ in }

    /// Whether the cursor was over island content on the last routing pass —
    /// so `onIslandHoverChange` fires only on the edge, not every mouse move.
    private var islandHovered = false

    /// Presentation state for the island agent surfaces. Created with a
    /// standalone `AskResponseStore` so the view mounts before the routing
    /// task connects the real one; `installAgentFlow(store:)` swaps in the
    /// store backed by `AgentController.responseStore` (same instance the
    /// agent streams into) once the controller exists.
    private(set) var agentFlow = IslandAgentFlowStore(responseStore: AskResponseStore())
    private let agentComposerPanel = IslandAgentComposerPanel()

    /// Selection chip state for the answer panel's useful-links block.
    let agentLinksSelection = UsefulLinksSelectionState()

    /// Agent-flow action closures wired by the routing task (Task 10) from
    /// where `AgentController` is created. The composing wing's submit /
    /// cancel and the answer panel's dismiss funnel through these. Default
    /// to no-op so the panel renders before the controller exists; setting
    /// them rebuilds the rootView so the captured closures are live.
    private var agentSubmitText: (String, [AgentAttachment]) -> Void = { _, _ in }
    private var agentCancelFlow: () -> Void = {}

    private var agentFlowCancellable: AnyCancellable?

    /// Local editing shortcuts belong to the reply the user clicked.
    private var agentAnswerEditingMonitor: Any?
    private var answerSelection: AgentAnswerSelection?
    private var agentAnswerVisibleCancellable: AnyCancellable?

    /// Measured height of the rendered answer card, reported by `IslandView`.
    /// Drives the answer hit-zone so it ends with the visible card instead of a
    /// fixed reservation (see `agentAnswerHitSize`). `0` until first measured.
    private var agentAnswerContentHeight: CGFloat = 0

    /// `true` while the agent surfaces (wing capsule + answer panel) are
    /// presented. Drives the rightward + downward window-frame growth via
    /// `IslandFrameLayout.hostPanelFrame(agentActive:)` and the agent
    /// hit-zone routing. Mirrors `host?.agentActive`; defaults off so the
    /// no-agent layout is bit-for-bit the previous behavior.
    private var agentActive: Bool { host?.agentActive ?? false }

    /// Production-wired action closures fired by the trigger orbs.
    /// Setting this rebuilds the rootView with the new closures captured.
    /// Defaults to `.noOp` so the panel
    /// renders before `AppDelegate` wires real handlers; the production
    /// call site overwrites this before `show()`.
    var actions: IslandActions = .noOp {
        didSet {
            // Rebuild rootView so the new closures are captured by the
            // SwiftUI view's `actions` constant. The layout-only fields
            // (compactHeight / compactWidth / edge) come from the
            // last computed layout — re-read via `applyCurrentLayout`
            // so this setter works even if the screen changed between
            // `show()` and `actions = ...`.
            applyCurrentLayout(display: false)
        }
    }

    private init() {
        let layout = Self.computeLayout()
        let initialFrame = layout.windowFrame(
            expandedHitTesting: false,
            notificationActive: false
        )
        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.collectionBehavior = [
            // macOS 13+: lets a high-level (`.screenSaver`) overlay appear
            // inside ANOTHER app's full-screen Space. Without it these
            // surfaces vanish over a foreign fullscreen window (e.g. Dia /
            // Chromium); the history strip avoids this only by sitting at the
            // lower `.statusBar` level, where `.canJoinAllSpaces` alone suffices.
            // WHY: docs/decisions/2026-06-24-overlay-foreign-fullscreen.md
            .canJoinAllApplications,
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.isFloatingPanel = true
        // Screenshot protection (Settings -> Other): when the user opts in,
        // the island (transcripts, agent answers, history cards) is excluded
        // from screenshots and screen shares. Applied live by
        // `setScreenshotProtectionEnabled`.
        self.sharingType = PrivacyPreferences.shared.screenshotProtectionEnabled ? .none : .readOnly
        self.ignoresMouseEvents = true // Global mouse monitor enables only the active island rect.
        // Track the pointer even though this panel does not activate the app.
        self.acceptsMouseMovedEvents = true
        // The product is dark-only; pin the whole island window so every
        // material in it (hover glass, notification pill, SwiftUI
        // `.glassEffect`) renders dark regardless of the user's system
        // theme. In light mode the unpinned materials rendered near-white —
        // the "looks completely different on my Mac" bug. Window-level pin
        // covers layers that ignore per-view appearance or SwiftUI
        // `colorScheme` pins.
        self.appearance = NSAppearance(named: .darkAqua)

        // `isFloatingPanel = true` silently resets `level` to `.floating`
        // (rawValue 3). Setting our intended level AFTER `isFloatingPanel`
        // is the only way to keep the panel above the macOS menu bar
        // (which sits at `.mainMenu` = 24). Verified empirically via
        // CGWindowListCopyWindowInfo — before this reorder our level
        // was reported as 3 regardless of what we assigned earlier.
        self.level = .screenSaver

        hoverHitBridge.requestHotkeyFocus = { [weak self] acquire in
            guard let self else { return false }
            if acquire {
                guard self.allowsHoverPointerDispatch, self.makeFirstResponder(nil) else { return false }
                self.setKeyboardFocusRequested(true)
                if self.isKeyWindow { return true }
            }
            // The Edge picker is keyboard navigable before and after recording.
            // Keep its key window until Done, Escape or an outside click.
            if !acquire && self.hoverHitBridge.edgePickerOwnsFocus { return false }
            if self.acceptsKeyboardFocus { self.setKeyboardFocusRequested(false) }
            return false
        }
        let rootView = self.makeRootView(layout: layout)
        let host = ClickThroughHostingView(rootView: rootView)
        // CRITICAL: without this, `NSHostingView`'s default `.standardBounds`
        // sizing options install auto-layout constraints from the SwiftUI
        // content's intrinsic size, and a hosting view that is the window's
        // `contentView` then DRIVES THE WINDOW FRAME — silently overriding
        // `apply()`'s `setFrame` and shrink-wrapping the window back to the
        // idle content size. That is exactly the agent-invocation jolt: the
        // window snapped (content-sized resize) while SwiftUI animated, so
        // the island visually jumped and slid back. Empty options keep the
        // window the sole owner of its frame (the permanently agent-sized
        // allocate-and-hit-test-gate pattern); the SwiftUI content is then
        // top-leading-pinned inside it by `IslandView`'s outer flexible frame.
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: initialFrame.size)
        host.autoresizingMask = [.width, .height]
        // wantsLayer intentionally NOT set: an explicit backing CALayer created
        // an intermediate compositing buffer that blocked NSVisualEffectView
        // (behindWindow blending) from sampling outside the window.
        host.edge = layout.edge
        host.compactSize = layout.compactSize
        // `expandedSize` is the compact/expanded island hit-test region only;
        // the agent surfaces are hit-tested via separate zones, and the agent
        // grow-out is folded into `acceptsEvent`'s `rightInset` shift, so this
        // stays the (notification-only) island size. The window itself is
        // permanently agent-sized; only the hit-test rect is inset.
        host.expandedSize = expandedHitTestSize(layout: layout)
        self.host = host
        self.contentView = host
        host.frame = IslandPanelFramePolicy.hostFrame(
            requestedWindowFrame: initialFrame,
            actualWindowFrame: frame
        )

        // `notificationActive` stays false: the left morph zone is never made
        // hittable. The left-morph machinery is left dormant; a later
        // follow-up may remove it entirely.

        casePinObservation = AppState.shared.$casePin
            .map { $0?.id }
            .removeDuplicates()
            .sink { [weak self] id in self?.setCasePin(id) }

        // Mirror the agent flow store so the window grows for the wing /
        // answer panel and the hit zones become active as the agent
        // surfaces appear and change size.
        subscribeToAgentFlow()

        // A fast final transcript can be inserted before the next view update.
        historyKeyboardObservation = AppState.shared.$phase.sink { [weak self] phase in
            guard let self else { return }
            if self.isKeyWindow, HistoryHotkeyRouting.isKey, HistoryHotkeyRouting.yieldsKeyboard(phase) {
                self.historyHandoff.yield(keys: self.hoverHitBridge.edgeHistoryKeys, field: self.historyFocus())
                self.setKeyboardFocusRequested(false)
            } else if !phase.dropInFlight {
                let keys = self.hoverHitBridge.edgeHistoryKeys
                if self.historyHandoff.resume(
                    keys: keys, field: self.historyFocus(),
                    drawerActive: self.isVisible && self.hoverHitBridge.dispatchEnabled && keys?.isMonitoring == true,
                    keyboardAvailable: NSApp.keyWindow == nil && NSApp.modalWindow == nil
                ) {
                    self.setKeyboardFocusRequested(true, history: true)
                }
            }
        }

        // Mirror the idle-hide visibility so the compact hit-rect collapses to
        // click-through while the Edge light is dimmed. `dropFirst()`
        // skips the initial `.active` (the host defaults to visible).
        // SYNCHRONOUS on purpose (no RunLoop.main hop): AppState publishes on
        // the main actor already, and each deferred hop added a runloop turn
        // to the hover-wake — see the AppDelegate visibility sink note.
        idleVisibilityCancellable = AppState.shared.$idleVisibility
            .combineLatest(AppState.shared.$casePin)
            .map { visibility, pin in visibility == .hiddenIdle && pin == nil }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] hidden in
                self?.applyIdleHidden(hidden)
            }

        // Publish the new Agent hit zones before Notify handles the same
        // display or placement change, even if Notify registered first.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: IslandScreenResolver.repositionHostNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(edgeHostMoved),
            name: NSWindow.didMoveNotification, object: self
        )
    }

    /// Connect the island agent surfaces to the store backed by the live
    /// `AgentController.responseStore`. Replaces the standalone bootstrap
    /// store created at init so the answer panel renders the same content
    /// the agent streams into. Rebuilds the rootView (the new store is an
    /// `@ObservedObject` constant captured at view-construction time) and
    /// re-subscribes the surface-sizing pipeline.
    ///
    /// Temporary connection point: the routing task (Task 10) calls this
    /// from where `AgentController` is created. Once a richer wiring exists
    /// it can be folded in.
    func installAgentFlow(_ store: IslandAgentFlowStore) {
        edgeFan?.hideFan()
        edgeFan = nil
        agentFlow = store
        subscribeToAgentFlow()
        subscribeToAgentAnswerEditingMonitor()
        applyCurrentLayout(display: isShown)
    }

    /// Wire the composing wing's submit / cancel and the answer panel's
    /// dismiss to `AgentController`. Called by the routing task (Task 10)
    /// from where the controller is created. Rebuilds the rootView so the
    /// `IslandView` closures capture the new handlers.
    func installAgentActions(
        submitText: @escaping (String, [AgentAttachment]) -> Void,
        cancelFlow: @escaping () -> Void
    ) {
        agentSubmitText = submitText
        agentCancelFlow = cancelFlow
        applyCurrentLayout(display: isShown)
    }

    /// (Re)wire the Combine subscription that mirrors the agent flow store's
    /// `wing` / `answerPanelVisible` into the window-frame growth + hit
    /// zones via `setAgentSurfaces`. Pushes the current value immediately so
    /// the surfaces reflect any state already present on the store.
    private func subscribeToAgentFlow() {
        agentFlowCancellable = Self.observeAgentFlow(agentFlow) { [weak self] in
            self?.syncAgentSurfaces()
            self?.onAgentFlowChange()
        }
    }

    static func observeAgentFlow(_ flow: IslandAgentFlowStore,
                                 changed: @escaping @MainActor () -> Void) -> AnyCancellable {
        let observation = flow.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in
                // Read the settled state after @Published has mutated.
                DispatchQueue.main.async { changed() }
            }
        changed()
        return observation
    }

    /// A held transcript can replace the controls while the answer remains visible.
    private func subscribeToAgentAnswerEditingMonitor() {
        permissionObservation = agentFlow.responseStoreForViews.$pendingPermission
            .combineLatest(agentFlow.responseStoreForViews.$approvalFeedback, agentFlow.$answerPanelVisible)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncApproval() }
        agentAnswerVisibleCancellable = agentFlow.$answerPanelVisible
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in
                if visible {
                    self?.installAgentAnswerEditingMonitor()
                } else {
                    self?.endAnswerSelection()
                    self?.removeAgentAnswerEditingMonitor()
                }
            }
    }

    private func syncApproval() {
        let store = agentFlow.responseStoreForViews
        let prompt = isShown && casePinID == nil && agentFlow.answerPanelVisible ? store.actionablePermission : nil
        guard approvalKeys.prompt != prompt || (prompt == nil && approvalFocusObservation != nil) else { return }
        if approvalFocusObservation != nil { stopApproval() }
        guard let prompt else { return }
        endAnswerSelection()
        AppState.shared.agentApprovalActive = true
        approvalKeys.present(prompt, flags: {
            AppState.shared.caseKeyApprovalActive ? [] : NSEvent.modifierFlags
        }) { [weak self] allow in
            guard let self else { return }
            guard self.allowsAnswerPointerDispatch, self.agentFlow.answerPanelVisible else {
                self.stopApproval()
                return
            }
            self.stopApproval()
            self.agentFlow.responseStoreForViews.respond(to: prompt, allow: allow)
            self.syncAgentSurfaces()
        }
        let ticket = approvalKeys.presentation
        let registered = approvalHotkeys.start(includeAccept: !approvalKeys.requiresSpeech) { [weak self] allow in
            guard let self, self.allowsAnswerPointerDispatch, self.agentFlow.answerPanelVisible else { return }
            // Recheck after Carbon's asynchronous hop. The key-use prompt
            // owns shortcuts even before arming and while editing its minutes.
            guard !AppState.shared.caseKeyApprovalActive else { return }
            self.approvalKeys.choose(allow, for: ticket)
        }
        // Live keeps listening through the microphone and the card's
        // buttons even if Carbon refuses a shortcut. Keep the editor key.
        let listening = registered || store.liveReviewID == prompt.id
        // The global shortcut needs no focus. Clear stale modifier feedback
        // when switching apps, including when the panel was never key.
        approvalFocusObservation = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: self))
            .sink { [weak self] _ in self?.approvalKeys.clearModifier() }
        if !listening {
            // Carbon refused a key. The fallback must not take the keyboard
            // from a live recording when the prompt arrives after it.
            approvalFallbackFocus = AppState.shared.$hotkeyRecordingActive
                .first(where: { !$0 })
                .sink { [weak self] _ in self?.setKeyboardFocusRequested(true) }
        }
    }

    private func stopApproval() {
        approvalFocusObservation = nil
        approvalFallbackFocus = nil
        approvalHotkeys.stop()
        AppState.shared.agentApprovalActive = false
        approvalKeys.dismiss()
        setKeyboardFocusRequested(false)
    }

    private func installAgentAnswerEditingMonitor() {
        guard agentAnswerEditingMonitor == nil else { return }
        agentAnswerEditingMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown]
        ) { [weak self] event in
            guard let self, self.isKeyWindow, !HotkeyRecordingCapture.isActive,
                  self.agentFlow.responseStoreForViews.displayedPermission == nil,
                  self.answerSelection?.handle(event, in: self) == true else { return event }
            return nil
        }
    }

    private func endAnswerSelection() {
        guard let selection = answerSelection else { return }
        answerSelection = nil
        if selection.editor(in: self) != nil { makeFirstResponder(nil) }
        if isKeyWindow && !acceptsKeyboardFocus { resignKey() }
    }

    private func removeAgentAnswerEditingMonitor() {
        if let monitor = agentAnswerEditingMonitor {
            NSEvent.removeMonitor(monitor)
            agentAnswerEditingMonitor = nil
        }
    }

    /// Push the current agent flow state into the host window: the wing
    /// hit-zone width is the active face's EXTENSION — the part that
    /// overflows the right band, i.e. the zone BEHIND the capsule
    /// (`IslandAgentHitZones.wingRect` covers only this overflow; the in-band
    /// part of the face is already hit-tested by the compact island's rect).
    /// Answer-panel zone size when the panel is visible. No-op-equivalent
    /// (`active: false`, zero sizes) when the flow is idle, so the no-agent
    /// layout stays untouched.
    private func syncAgentSurfaces() {
        if casePinID != nil {
            setAgentSurfaces(active: false, wingWidth: 0, answerSize: .zero)
            return
        }
        let wingWidth = IslandFrameLayout.agentWingExtension(faceWidth: agentFlow.visibleWingWidth)
        setAgentSurfaces(
            active: agentFlow.showsAgentSurface,
            wingWidth: wingWidth,
            // Hit-zone tracks the MEASURED card height, not the fixed
            // `agentAnswerZoneHeight` reservation — an over-tall zone below a
            // short answer ate clicks for windows under the island (e.g. a
            // system "OK"/permission dialog the agent triggered).
            answerSize: IslandPanelMouseEventPolicy.agentAnswerHitSize(
                visible: agentFlow.answerPanelVisible,
                contentHeight: agentAnswerContentHeight,
                width: EdgeAnchor.answerWidth,
                showingDecision: agentFlow.responseStoreForViews.approvalFeedback != nil
            ),
            retryActive: {
                if case .deliveryFailed = agentFlow.visibleWing { return true }
                return false
            }()
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = agentAnswerEditingMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private var allowsHoverPointerDispatch: Bool {
        isShown && isVisible && !idleHidden
            && ((host?.acceptsExpandedHitTesting ?? false) || (host?.agentRetryActive ?? false))
    }

    // Update actions remain available even when hover is disabled.
    private var compactPointerSurface: IslandHoverHitTargetID.Surface? {
        guard isShown, isVisible, !idleHidden, edgePresentation?.showsRow != false,
              casePinID == nil else { return nil }
        let state = AppState.shared
        guard !state.meetingSuggestionActive else { return nil }
        guard host?.agentActive != true, state.meetingImportStatus == nil,
              state.updateAvailable != nil else { return nil }
        return .update
    }

    private var allowsAnswerPointerDispatch: Bool {
        isShown && isVisible && !idleHidden && host?.agentActive == true
            && host?.agentAnswerSize != .zero
    }

    // A non-activating panel can miss SwiftUI's first mouse. Route this wing
    // before the Agent hit zone and keep the press tied to this opening.
    private func handleCasePin(_ event: NSEvent) -> Bool {
        guard casePinID != nil || caseClosePress != nil else { return false }
        let state = AppState.shared
        if let id = casePinID, event.type == .keyDown,
           EscapeCloseEventMonitor.isBareEscape(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            if !event.isARepeat { state.closeCasePin(id) }
            return true
        }
        let compact = convertFromScreen(currentLayout().compactFrame)
        let inside = edgePresentation.map {
            $0.showsRow && $0.row(in: compact).contains(event.locationInWindow)
        } ?? false
        switch event.type {
        case .leftMouseDown where inside:
            caseClosePress = casePinID
            state.caseClosePressed = true
            return true
        case .leftMouseDragged where caseClosePress != nil:
            if !inside { state.caseClosePressed = false }
            return true
        case .leftMouseUp where caseClosePress != nil:
            let id = caseClosePress
            caseClosePress = nil
            let click = inside && state.caseClosePressed
            state.caseClosePressed = false
            if click, let id { state.closeCasePin(id) }
            refreshMouseEventRouting()
            return true
        case .leftMouseDown where event.locationInWindow.y < compact.minY && !isKeyWindow:
            makeKey()
        default: break
        }
        return false
    }

    private func setCasePin(_ id: UUID?) {
        guard casePinID != id else { return }
        hoverHitBridge.cancelPress(for: .navigation)
        casePinID = id
        if let id {
            caseEscape.setOnHotkey { AppState.shared.closeCasePin(id) }
            try? caseEscape.start()
            acceptsKeyboardFocus = true
        } else {
            caseEscape.stop()
            if AppState.shared.caseClosePressed { AppState.shared.caseClosePressed = false }
        }
        syncAgentSurfaces()
        syncApproval()
        syncAgentComposerPanel()
    }

    override func sendEvent(_ event: NSEvent) {
        if handleCasePin(event) { return }
        if isKeyWindow, allowsAnswerPointerDispatch, agentFlow.answerPanelVisible,
           approvalKeys.prompt != nil, event.type == .keyDown,
           approvalKeys.handle(keyCode: UInt32(event.keyCode), flags: event.modifierFlags,
                               repeating: event.isARepeat, caseKeyActive: AppState.shared.caseKeyApprovalActive) { return }
        // Use measured control frames instead of the inactive SwiftUI first-
        // mouse bridge. One owned down/drag/up sequence invokes at most once.
        // A click beside the review buttons dismisses the draft without
        // opening an underlying tool, starting a drag or focusing search.
        if let editor = hoverHitBridge.hotkeyEditor {
            switch event.type {
            case .leftMouseDown:
                if !hoverHitBridge.mouseDown(at: event.locationInWindow, in: self, allowed: allowsHoverPointerDispatch),
                   hoverHitBridge.regionFrame(.hotkeyEditor, in: self)?.contains(event.locationInWindow) != true {
                    editor.cancel()
                }
                return
            case .rightMouseDown, .otherMouseDown:
                editor.cancel()
                return
            case .scrollWheel: return
            default: break
            }
        }
        // Some first clicks go straight to the native control bridge.
        // Observe only this panel's existing pointer events and let normal
        // dispatch continue. A scroll in one answer says nothing about the other.
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .scrollWheel,
           allowsAnswerPointerDispatch, agentFlow.answerPanelVisible {
            for card in agentFlow.responseStoreForViews.liveCards {
                card.noteInteraction(at: event.locationInWindow, in: self)
            }
        }
        switch event.type {
        // Right-click or Control-click on a tool: Remove from Hover / Add to Hover.
        // WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md
        case .rightMouseDown:
            if showHoverToolMenu(for: event) { return }
        case .leftMouseDown where event.modifierFlags.contains(.control):
            if showHoverToolMenu(for: event) { return }
            if hoverHitBridge.mouseDown(at: event.locationInWindow, in: self, allowed: allowsHoverPointerDispatch,
                                        allowsAnswer: allowsAnswerPointerDispatch, compact: compactPointerSurface) {
                return
            }
        case .leftMouseDown:
            if hoverHitBridge.mouseDown(at: event.locationInWindow, in: self, allowed: allowsHoverPointerDispatch,
                                        allowsAnswer: allowsAnswerPointerDispatch, compact: compactPointerSurface) {
                endAnswerSelection()
                return
            }
        case .leftMouseDragged where hoverHitBridge.consumesPointerSequence:
            hoverHitBridge.mouseDragged(at: event.locationInWindow, in: self, allowed: allowsHoverPointerDispatch,
                                        allowsAnswer: allowsAnswerPointerDispatch, compact: compactPointerSurface)
            return
        case .leftMouseUp where hoverHitBridge.consumesPointerSequence:
            hoverHitBridge.mouseUp(at: event.locationInWindow, in: self, allowed: allowsHoverPointerDispatch,
                                   allowsAnswer: allowsAnswerPointerDispatch, compact: compactPointerSurface)
            refreshMouseEventRouting()
            return
        case .keyDown where event.keyCode == 53:
            hoverHitBridge.cancelReorder()
            hoverHitBridge.cancelPress()
        default:
            break
        }
        // The answer panel's ✕ is dismissed HERE, at the window level. The
        // island is a non-activating panel that is never key while an answer
        // is on screen, and Whytap is an inactive app (the user is in another
        // app), so the AppKit→SwiftUI event bridge drops the first-mouse
        // click before any SwiftUI gesture — or even an `acceptsFirstMouse`
        // NSView overlay — sees it. `sendEvent` is the one layer that always
        // runs (live-traced), so the window intercepts the click
        // geometrically against the ✕ hotspot and dismisses directly.
        // See docs/bugs/2026-09-04-island-answer-close-first-mouse.md.
        if event.type == .leftMouseDown,
           let host, host.agentActive, agentFlow.answerPanelVisible, !host.agentRetryActive,
           edgePresentation?.showsRow != false,
           agentFlow.visibleWing == .answerControls,
           agentFlow.responseStoreForViews.approvalFeedback == nil {
            let zones = IslandAgentHitZones(
                boundsSize: frame.size,
                compactSize: host.compactSize,
                rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth,
                wingWidth: host.agentWingWidth,
                wingGap: IslandFrameLayout.agentWingGap,
                answerSize: host.agentAnswerSize, rowOffset: host.rowOffset
            )
            if agentFlow.answerControlsActive, zones.answerCloseHotspot.contains(event.locationInWindow) {
                agentCancelFlow()
                return
            }
        }

        // Leave focus in the user's app until they click selectable reply text.
        // Live can keep displaying that text while the microphone owns the row.
        if event.type == .leftMouseDown {
            if allowsAnswerPointerDispatch, agentFlow.answerPanelVisible,
               agentFlow.responseStoreForViews.displayedPermission == nil,
               let selection = AgentAnswerSelection(at: event.locationInWindow, in: self,
                   region: hoverHitBridge.regionFrame(.agentAnswer, in: self)) {
                answerSelection = selection
                if !isKeyWindow { makeKey() }
            } else {
                endAnswerSelection()
            }
        }
        super.sendEvent(event)
        if event.type == .leftMouseDown && event.clickCount == 2 {
            answerSelection?.selectInlineValue(in: self)
        }
    }

    /// The tool's context menu, popped up at the pointer. Like every other
    /// click in this non-key panel, the target is found geometrically (the
    /// SwiftUI context-menu bridge never sees a first click here). The menu
    /// holds the drawer open while it tracks and after it closes.
    private func showHoverToolMenu(for event: NSEvent) -> Bool {
        guard let store = hoverHitBridge.layoutStore,
              let target = hoverHitBridge.contextMenuTarget(at: event.locationInWindow, in: self,
                                                            allowed: allowsHoverPointerDispatch),
              let view = host ?? contentView else { return false }
        let items = IslandHoverToolMenu.items(for: target, slots: store.slots)
        guard !items.isEmpty else { return false }
        let menu = IslandHoverToolMenu.menu(for: items, bridge: hoverHitBridge)
        hoverHitBridge.toolMenuWillOpen()
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        hoverHitBridge.toolMenuDidClose()
        return true
    }

    // Borderless / nonactivating panels must opt out of becoming key / main
    // for normal island interactions; otherwise clicking SwiftUI buttons steals
    // focus from the app the user was typing in. Inline editors and an explicitly
    // clicked hover search field request key focus only while entering text.
    // Agent text entry uses the separate `IslandAgentComposerPanel`.
    override func resignKey() {
        HistoryHotkeyRouting.setKey(false)
        answerSelection = nil
        if hoverHitBridge.hotkeyEditor != nil { acceptsKeyboardFocus = false }
        super.resignKey()
        hoverHitBridge.hotkeyEditor?.cancel()
    }

    override var canBecomeKey: Bool { acceptsKeyboardFocus || answerSelection != nil }
    override var canBecomeMain: Bool { false }

    /// Toggled by the composing wing. The island panel stays a non-activating
    /// overlay; a separate key-capable composer panel owns the NSTextView and
    /// keyboard focus for text entry.
    var agentKeyboardEnabled = false {
        didSet {
            guard agentKeyboardEnabled != oldValue else { return }
            syncAgentComposerPanel()
        }
    }

    private func syncAgentComposerPanel() {
        guard casePinID == nil, agentKeyboardEnabled,
              case .composing = agentFlow.wing, host != nil
        else {
            agentComposerPanel.hide()
            return
        }

        let screen = IslandScreenResolver.currentDescriptor()
        let layout = screen.edge.inputLayout(in: screen.visibleFrame)
        let allowsFiles = !agentFlow.activeSourceIsGoogle
        if agentComposerPanel.isVisible, agentComposerPanel.acceptsAttachments != allowsFiles {
            agentComposerPanel.hide()
        }
        if agentComposerPanel.isVisible {
            agentComposerPanel.reposition(to: layout.composer, ring: layout.ring, visibleArea: screen.visibleFrame)
        } else {
            let placeholder = agentFlow.activeSourceIsGoogle
                ? IslandAgentWingView.googleComposerPlaceholder
                : (TodoAgentContext.shared.composerPlaceholder ?? IslandAgentWingView.composerPlaceholder)
            agentComposerPanel.onLayoutChange = { [weak self] in
                guard let self, self.edgeFan?.isVisible == true else { return }
                self.syncDropObstacles()
                self.edgeFan?.onLayoutChange()
            }
            let submitFiles: (String, [AgentAttachment]) -> Void = { [weak self] text, files in
                self?.agentSubmitText(text, files)
            }
            agentComposerPanel.show(
                frame: layout.composer, ring: layout.ring, visibleArea: screen.visibleFrame,
                submitFiles: allowsFiles ? submitFiles : nil,
                placeholder: placeholder,
                submit: { [weak self] text in
                    self?.agentSubmitText(text, [])
                },
                cancel: { [weak self] in
                    self?.agentCancelFlow()
                },
                textChanged: { [weak self] text in
                    self?.agentFlow.composingTextChanged(text)
                }
            )
        }
    }

    // Only visible surfaces are clamped to the work area. AppKit must not
    // move the larger transparent host independently of their hit regions.
    override func constrainFrameRect(
        _ frameRect: NSRect,
        to screen: NSScreen?
    ) -> NSRect {
        return frameRect
    }

    // MARK: - Public API

    /// Make the panel visible. Idempotent — repeated calls keep it on
    /// screen at the current frame, re-anchored to the selected display
    /// snapshot resolved by `IslandScreenResolver`.
    func show() {
        startMouseEventRouting()
        applyCurrentLayout(display: false)
        refreshMouseEventRouting()
        orderFrontRegardless()
        isShown = true
        if caseHistoryObservation == nil {
            let check = CaseVaultService.shared.historyCheck
            caseHistoryObservation = check.$notice.sink { [weak self] notice in
                self?.updateCaseAlert(notice)
            }
        }
        CaseKeyDraftPresenter.shared.onPresent = { [weak self] request in
            guard let self, self.isShown, !self.agentComposerPanel.isVisible,
                  !self.hoverHitBridge.holdsDrawer else { return false }
            return AppState.shared.acceptCaseDraft(request)
        }
        syncEdgeFan()
        syncApproval()
    }

    // Keep alerts below the island and out of keyboard / pointer dispatch.
    // Wait for occupied space, without changing the existing panel's geometry.
    private func updateCaseAlert(_ notice: CaseHistoryNotice?) {
        pendingCaseAlert?.cancel()
        caseAlert?.hide()
        guard let notice, isShown else { return }
        let id = notice.id
        pendingCaseAlert = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.spaceBelowIslandBusy == true {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled, let self, self.isShown else { return }
            let check = CaseVaultService.shared.historyCheck
            guard let item = check.notice, item.id == id else { return }
            guard let logo = item.source.icon else {
                check.finishedPresenting(id)
                return
            }
            let screen = IslandScreenResolver.currentDescriptor()
            let card = CaseHistoryCard(notice: item, logo: logo, maxWidth: screen.frame.width - 32)
            let panel = self.caseAlert ?? CaseHistoryAlertPanel()
            self.caseAlert = panel
            panel.show(card, matching: self) {
                check.finishedPresenting(id)
            }
        }
    }

    var spaceBelowIslandBusy: Bool {
        let state = AppState.shared
        return host?.acceptsExpandedHitTesting == true || state.casePin != nil || state.caseApprovalActive
            || state.caseCardAttached || state.layoutSwitchCardAttached || state.meetingSuggestionActive
            || state.agentAnswerCardHeight > 0 || agentComposerPanel.isVisible || state.screenshotActive
    }

    func hide() {
        endAnswerSelection()
        caseHistoryObservation = nil
        updateCaseAlert(nil)
        if let id = CaseVaultService.shared.historyCheck.notice?.id {
            CaseVaultService.shared.historyCheck.finishedPresenting(id)
        }
        CaseKeyDraftPresenter.shared.onPresent = nil
        if casePinID != nil { AppState.shared.casePin = nil }
        if approvalFocusObservation != nil { stopApproval() }
        // Eligibility belongs to the live view; orderOut does not guarantee an
        // onDisappear/onAppear pair when this same panel is shown again.
        hoverHitBridge.hotkeyEditor?.cancel()
        hoverHitBridge.discardSequence()
        edgeFan?.hideFan()
        EdgePopupCoordinator.shared.follow(nil)
        stopMouseEventRouting()
        agentComposerPanel.hide()
        ignoresMouseEvents = true
        orderOut(nil)
        isShown = false
        syncTasksPointerPanel()
    }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    /// `true` between `show()` and `hide()`. Used by `AppDelegate` to
    /// label the menu item (Show vs Hide). Distinct from
    /// `NSWindow.isVisible` (which would return `true` only while the
    /// window is actually on screen — we want the intended state).
    var isShownOnScreen: Bool { isShown }

    // MARK: - Layout

    /// Bundle of values that vary together when re-laying out the
    /// compact panel.
    private struct Layout {
        let edge: EdgeAnchor
        let compactFrame: NSRect
        let expandedHostFrame: NSRect
        /// Expanded host frame grown for the agent surfaces (rightward by
        /// `rightAgentZoneWidth`, downward by `agentWingGap +
        /// agentAnswerZoneHeight`, top pinned, `minX` fixed). Used as the
        /// window frame while `agentActive`.
        let agentExpandedHostFrame: NSRect
        /// Frame the island occupies when morphed leftward for a notification
        /// (`expanded: true`). Unioned into the window frame so the pill,
        /// which renders OUTSIDE the compact/expanded frame, is not clipped.
        let leftNotificationFrame: NSRect
        let compactHeight: CGFloat
        let compactSize: CGSize

        /// Window frame for the current hover state. The base is the
        /// (stable) expanded host frame; the leftward notification morph
        /// frame is ALWAYS unioned in so the window's left edge is
        /// permanently reserved for the pill zone. This is deliberate:
        /// keeping the window a fixed width means it never resizes when a
        /// notification shows/hides, so the AppKit frame and the SwiftUI
        /// content width can no longer animate on mismatched curves and
        /// jitter. The pill's appearance is carried entirely by its own
        /// SwiftUI `.transition`; the empty reserved area is transparent
        /// and gated click-through via `host.leftZoneWidth`.
        ///
        /// `notificationActive` is retained in the signature for call-site
        /// clarity but no longer changes the WIDTH — the union is
        /// unconditional. (It still has no effect on height; height is
        /// driven by `expandedHitTesting`.)
        ///
        /// The window ALWAYS lives on the agent-grown host frame (wider +
        /// taller), whether or not the agent flow is active — the island's
        /// native allocate-and-hit-test-gate pattern. Keeping the AppKit
        /// frame static across the agent toggle is what kills the
        /// invocation jolt: the SwiftUI content expands inside an already
        /// large window (SwiftUI animates it), instead of the window
        /// resizing one async hop after the store flips. The
        /// left-notification union is still applied so the pill zone stays
        /// reserved.
        func windowFrame(
            expandedHitTesting: Bool,
            notificationActive: Bool
        ) -> NSRect {
            let base = IslandPanelFramePolicy.windowFrame(
                compactFrame: compactFrame,
                expandedFrame: agentExpandedHostFrame,
                acceptsExpandedHitTesting: expandedHitTesting
            )
            return IslandPanelFramePolicy.reservingHoverPreview(
                in: base.union(leftNotificationFrame), compactFrame: compactFrame)
        }

        /// Island hit-test region size (the compact/expanded island content +
        /// the left-notification reservation), independent of the agent
        /// grow-out. The window is permanently agent-sized, but the
        /// compact/expanded island content stays the NON-agent width; the
        /// agent grow-out is folded into `acceptsEvent`'s `rightInset` shift,
        /// not into this size. Height follows the hover state.
        func islandHitTestSize(expandedHitTesting: Bool) -> CGSize {
            let base = IslandPanelFramePolicy.windowFrame(
                compactFrame: compactFrame,
                expandedFrame: expandedHostFrame,
                acceptsExpandedHitTesting: expandedHitTesting
            )
            return base.union(leftNotificationFrame).size
        }
    }

    /// Reads a stable screen descriptor once and forwards its frame,
    /// visibleFrame, safe area, and aux areas to `IslandFrameLayout`.
    private static func computeLayout() -> Layout {
        let screen = IslandScreenResolver.currentDescriptor()
        let compactFrame = IslandFrameLayout.islandFrame(on: screen)
        let expandedHostFrame = IslandFrameLayout.hostPanelFrame(on: screen, expanded: true)
        let agentExpandedHostFrame = IslandFrameLayout.hostPanelFrame(
            on: screen,
            expanded: true,
            agentActive: true
        )
        let leftNotificationFrame = IslandFrameLayout.leftNotificationFrame(on: screen, expanded: true)
        return Layout(
            edge: screen.edge,
            compactFrame: compactFrame,
            expandedHostFrame: expandedHostFrame,
            agentExpandedHostFrame: agentExpandedHostFrame,
            leftNotificationFrame: leftNotificationFrame,
            compactHeight: compactFrame.height,
            compactSize: compactFrame.size
        )
    }

    /// Re-applies the current screen's layout to the panel and host.
    /// Rebuilds the SwiftUI rootView with the new dimensions so the
    /// pill renders with the correct geometry after a display change.
    private func applyCurrentLayout(display: Bool) {
        let layout = currentLayout()
        if let caseAlert, caseAlert.isVisible {
            caseAlert.position()
        }
        let expanded = host?.acceptsExpandedHitTesting ?? false
        apply(layout: layout, display: display, expanded: expanded)
        host?.compactSize = layout.compactSize
        host?.expandedSize = expandedHitTestSize(layout: layout)
        host?.leftZoneWidth = notificationActive ? IslandFrameLayout.leftNotificationWidth : 0
        // The SwiftUI view captures its sizing constants once via init,
        // so we rebuild its rootView with the new values on display
        // change. Existing animations are not preserved across this
        // swap — acceptable for a PoC since display changes are rare.
        host?.rootView = makeRootView(layout: layout)
        host?.edge = layout.edge
        syncAgentSurfaces()
        syncAgentComposerPanel()
        syncEdgeFan()
        refreshMouseEventRouting(layout: layout)
    }

    /// Builds the hosted `IslandView` with the current sizing + the panel's
    /// agent surfaces wired in. Both the initial mount and the rebuild on
    /// display change / actions swap go through here so the wiring stays in
    /// one place. The closures capture `[weak self]` and read the LIVE
    /// `actions` (not the `.noOp` present at init time) so `AppDelegate`'s
    /// later install is honored without re-creating the view.
    @MainActor
    private func makeRootView(layout: Layout) -> IslandView {
        IslandView(
            compactHeight: layout.compactHeight,
            compactWidth: layout.compactSize.width,
            edge: layout.edge,
            onEdgeChange: { [weak self] presentation in
                guard let self, self.edgePresentation != presentation else { return }
                let moved = self.edgePresentation?.separateAnswer != presentation.separateAnswer
                    || self.edgePresentation?.showsRow != presentation.showsRow
                    || self.edgePresentation?.boundaryInset != presentation.boundaryInset
                    || self.edgePresentation?.update != presentation.update
                    || (presentation.update?.isIcon == true
                        && self.edgePresentation?.displayedFan?.showsFullRing != presentation.displayedFan?.showsFullRing)
                    || self.edgePresentation?.fan?.command != presentation.fan?.command
                    || self.edgePresentation?.displayedFan?.showsDropStrip != presentation.displayedFan?.showsDropStrip
                    || (self.edgePresentation?.fan?.voice != nil) != (presentation.fan?.voice != nil)
                    || self.edgePresentation?.leading != presentation.leading
                    || self.edgePresentation?.rowOffset != presentation.rowOffset
                    || self.edgePresentation?.reservesCardClose != presentation.reservesCardClose
                    || self.edgePresentation?.showsIsland != presentation.showsIsland
                self.edgePresentation = presentation
                self.host?.rowOffset = presentation.rowOffset
                defer { self.agentPanelChanges.send() }
                self.host?.updatePresentation = presentation.update == nil ? nil : presentation
                if moved {
                    self.apply(layout: self.currentLayout(), display: true,
                               expanded: self.host?.acceptsExpandedHitTesting == true)
                }
                self.syncEdgeFan()
                self.refreshMouseEventRouting()
            },
            previewContext: { [weak self] in
                guard let self else { return nil }
                let zone = self.hoverPanelHitZone(layout: self.appliedLayout ?? self.currentLayout())
                return EdgePreviewContext(compact: zone.compactFrame, area: IslandScreenResolver.currentVisibleFrame())
            },
            onHoverChange: { [weak self] isHovering in
                self?.setHoverExpanded(isHovering)
            },
            onKeyboardFocusRequest: { [weak self] wantsFocus in
                self?.historyHandoff = HistoryKeyboardHandoff()
                // Opening a tool during an external Drop shouldn't steal
                // the keyboard. Its controls can still become key on click.
                let state = AppState.shared
                if wantsFocus && state.phase.dropInFlight && !state.dropTargetsHoverEditor {
                    if HistoryHotkeyRouting.isKey { self?.setKeyboardFocusRequested(false) }
                    self?.acceptsKeyboardFocus = true
                } else {
                    self?.setKeyboardFocusRequested(wantsFocus)
                }
            },
            onHistoryFocusRequest: { [weak self] in
                guard let self else { return }
                self.setKeyboardFocusRequested(!HistoryHotkeyRouting.yieldsKeyboard(AppState.shared.phase),
                                               history: true)
            },
            hoverHitBridge: hoverHitBridge,
            onHoverPanelBandHeightChange: { [weak self] height in
                self?.setHoverBandHeight(height)
            },
            onAgentAnswerHeightChange: { [weak self] height in
                self?.setAgentAnswerContentHeight(height)
            },
            actions: self.actions,
            agentFlow: agentFlow,
            agentLinksSelection: agentLinksSelection,
            cancelAgentFlow: { [weak self] in
                self?.agentCancelFlow()
            },
            onAgentKeyboardFocusChange: { [weak self] wantsFocus in
                self?.agentKeyboardEnabled = wantsFocus
            },
            vocabulary: { [weak self] in
                (self?.actions ?? .noOp).vocabulary()
            }
        )
    }

    private func setHoverExpanded(_ expanded: Bool) {
        guard host?.acceptsExpandedHitTesting != expanded else { return }
        onIslandDrawerChange(expanded)
        host?.acceptsExpandedHitTesting = expanded
        defer { agentPanelChanges.send() }

        let layout = currentLayout()
        apply(layout: layout, display: true, expanded: expanded)
        host?.compactSize = layout.compactSize
        host?.expandedSize = expandedHitTestSize(layout: layout)
        syncCompanions()
        refreshMouseEventRouting(layout: layout)
    }

    /// React to the idle-hide visibility flipping. Mirrors the flag onto the
    /// host (so `acceptsEvent` makes the faded compact pill click-through) and
    /// refreshes mouse routing so the window stops claiming compact clicks.
    /// No window resize — the window never moves in idle (spec §1.2). The
    /// SwiftUI fade itself is driven separately via `AppState.idleVisibility`
    /// (Stage 5). Idempotent.
    private func applyIdleHidden(_ hidden: Bool) {
        guard idleHidden != hidden else { return }
        idleHidden = hidden
        host?.idleHidden = hidden
        syncTasksPointerPanel()
        refreshMouseEventRouting()
    }

    /// Track whether the cursor is over rendered island content and fire the
    /// hover blocker (B10) on the edge only. Called from every routing pass —
    /// including state-change refreshes — which is safe because it only reflects
    /// the current cursor-over-content fact. Carries only a bool (invariant #2).
    private func updateIslandHover(cursorOverContent: Bool) {
        guard islandHovered != cursorOverContent else { return }
        islandHovered = cursorOverContent
        onIslandHoverChange(cursorOverContent)
    }

    /// Fire the idle wake from a REAL mouse event (not a state-change refresh).
    /// The wake zone is the compact pill's own rect (+ small padding), NOT the
    /// whole window frame — the window is permanently agent-wide, so the broad
    /// gate woke the island on any mouse sweep across the top of the screen
    /// (founder feedback 2026-07-06; spec §4.1 updated). The same narrow zone
    /// gates plain activity ticks, so mousing far from the pill doesn't keep
    /// resetting the idle timer either. Wired only into the mouse monitors so
    /// a collapse-triggered `refreshMouseEventRouting` can never self-wake.
    /// No payload (invariant #2).
    private func handleIslandMouseActivity() {
        let layout = appliedLayout ?? currentLayout()
        let cursor = NSEvent.mouseLocation
        refreshMouseEventRouting(layout: layout, cursor: cursor)
        if edgeFan?.isVisible == true {
            if islandHovered { onIslandMouseActivity() }
            return
        }
        let zone = IslandPanelMouseEventPolicy.idleWakeZone(
            compactFrame: layout.compactFrame,
            padding: IslandIdleConfig.wakeZonePadding
        )
        guard zone.contains(cursor) else { return }
        onIslandMouseActivity()
    }

    /// Toggle the agent surfaces (wing capsule + answer panel). Updates only
    /// the host's agent hit-test fields and refreshes mouse routing so the
    /// cursor over the wing/answer keeps events enabled. All flags are off by
    /// default, so callers that never invoke this keep the prior no-agent
    /// behavior.
    ///
    /// Critically, this NEVER resizes the window: the island window is
    /// permanently sized for the widest wing + the full answer zone
    /// (`agentExpandedHostFrame`, see `Layout.windowFrame`). Toggling the
    /// agent only flips hit-test gating — `agentActive` shifts the
    /// island's compact/expanded hit rect left by `rightAgentZoneWidth`
    /// (`acceptsEvent`) and the wing/answer rects become hittable. Keeping
    /// the AppKit frame static across the toggle is what removes the
    /// invocation jolt: the SwiftUI content expands inside the already-large
    /// window (SwiftUI animates it) rather than the window resizing one async
    /// hop after the store flips. Idempotent: a call that changes nothing
    /// returns early.
    func setAgentSurfaces(
        active: Bool,
        wingWidth: CGFloat,
        answerSize: CGSize,
        retryActive: Bool = false
    ) {
        let activeChanged = host?.agentActive != active
        let hitZonesChanged = host?.agentWingWidth != wingWidth
            || host?.agentAnswerSize != answerSize
        let retryChanged = host?.agentRetryActive != retryActive
        guard activeChanged || hitZonesChanged || retryChanged else { return }

        host?.agentActive = active
        host?.agentWingWidth = wingWidth
        host?.agentAnswerSize = answerSize
        host?.agentRetryActive = retryActive
        if hitZonesChanged {
            apply(layout: currentLayout(), display: true, expanded: host?.acceptsExpandedHitTesting ?? false)
        }
        let cardHeight = active ? answerSize.height : 0
        if AppState.shared.agentAnswerCardHeight != cardHeight {
            AppState.shared.agentAnswerCardHeight = cardHeight
        }

        refreshMouseEventRouting()
        syncAgentComposerPanel()
        syncCompanions()
    }

    private func setKeyboardFocusRequested(_ wantsFocus: Bool, history: Bool = false) {
        // A pin permits a click to return to the field. Merely hovering,
        // receiving a harness request or updating the vault never takes focus.
        guard casePinID == nil else { return }
        acceptsKeyboardFocus = wantsFocus
        if wantsFocus {
            makeKey()
        } else if isKeyWindow {
            resignKey()
        }
        HistoryHotkeyRouting.setKey(history && wantsFocus && isKeyWindow)
    }

    /// `IslandView` reports the hover band height for the current panel mode
    /// (tall for History, default for everything else). Re-derives the
    /// hit-test size and mouse routing so the grown band actually receives
    /// hover/click events.
    private func setHoverBandHeight(_ height: CGFloat) {
        guard hoverBandHeight != height else { return }
        hoverBandHeight = height
        let layout = currentLayout()
        host?.expandedSize = expandedHitTestSize(layout: layout)
        if host?.acceptsExpandedHitTesting == true {
            apply(layout: layout, display: true, expanded: true)
            syncCompanions()
        }
        refreshMouseEventRouting(layout: layout)
    }

    /// `IslandView` reports the rendered answer card height so the answer
    /// hit-zone matches the visible card (not the fixed `agentAnswerZoneHeight`
    /// reservation, which left a tall click-eating band below short answers).
    /// Re-syncs the agent surfaces so the new height reaches the hit-zone.
    private func setAgentAnswerContentHeight(_ height: CGFloat) {
        let rounded = height.rounded()
        guard agentAnswerContentHeight != rounded else { return }
        agentAnswerContentHeight = rounded
        syncAgentSurfaces()
    }

    /// Native routing matches the drawer and compact island on every display.
    private func expandedHitTestSize(layout: Layout) -> CGSize {
        CGSize(width: layout.compactSize.width,
               height: layout.compactSize.height + hoverBandHeight)
    }

    private func hoverPanelHitZone(layout: Layout) -> IslandHoverPanelHitZone {
        .onScreen(compactFrame: layout.compactFrame, bandHeight: hoverBandHeight,
                  commandInset: host?.commandInset ?? 0, edgeWindow: host?.acceptsExpandedHitTesting == true ? self : nil)
    }

    @objc private func edgeHostMoved() {
        guard isShown, host?.acceptsExpandedHitTesting == true else { return }
        syncCompanions()
        refreshMouseEventRouting()
    }

    private func apply(layout: Layout, display: Bool, expanded: Bool) {
        appliedLayout = layout
        // A dismissing SwiftUI view still draws for 90 ms. Leave its transparent
        // host at the last visible origin until the next surface is ready.
        if edgePresentation?.showsIsland == false, host != nil {
            syncAgentComposerPanel()
            return
        }
        // The window is PERMANENTLY sized for the agent surfaces (the
        // allocate-and-hit-test-gate pattern), so the frame is identical
        // whether or not the agent flow is active — toggling the agent never
        // resizes the window. Only the hover state (expanded height) and the
        // notification reservation move the frame.
        var targetFrame = layout.windowFrame(
            expandedHitTesting: expanded,
            notificationActive: notificationActive
        )
        if !expanded, edgePresentation?.separateAnswer == true,
           let size = host?.agentAnswerSize, size != .zero {
            // Move the existing host so text selection, links, event routing
            // and the measured card all use one window-to-screen transform.
            let screen = IslandScreenResolver.currentDescriptor()
            // apply() can precede fan.present(). Resolve the slot for this
            // presentation so the reply never sees the preceding take's strip.
            let edge = edgeFan?.dragAnchor ?? layout.edge
            let fan = edgePresentation?.displayedFan
            let drop = fan?.dropSlot(at: edge, in: screen.visibleFrame, avoiding: dropObstacles)
            let slot = fan?.popupSlot(at: edge, in: screen.visibleFrame,
                                      editor: agentComposerPanel.occupiedFrames.first, dropSlot: drop)
            let answer = edge.answerFrame(size, in: screen.visibleFrame, expanded: edgeFan?.isExpanded == true,
                                          voice: edgePresentation?.fan?.voice != nil,
                                          expandedBounds: edgeFan?.surfaceBounds,
                                          occupied: dropObstacles,
                                          dropSlot: slot)
            targetFrame.origin.x = answer.maxX + IslandFrameLayout.rightAgentZoneWidth - targetFrame.width
            targetFrame.origin.y = answer.maxY + layout.compactHeight + IslandFrameLayout.agentWingGap - targetFrame.height
        }
        setFrame(targetFrame, display: display)
        // WHY: .project-docs/decisions/2026-11-26-island-host-fills-window-height.md
        host?.frame = IslandPanelFramePolicy.hostFrame(
            requestedWindowFrame: targetFrame,
            actualWindowFrame: frame
        )
        syncAgentComposerPanel()
    }

    /// Events that re-evaluate `ignoresMouseEvents`. `.mouseMoved` is the main
    /// driver, but clicks / scrolls / drags must refresh too: the island sits at
    /// `.screenSaver` level ABOVE everything, so a popup or system dialog (e.g.
    /// a TCC "Allow" prompt the local agent triggers, or a selection that lands
    /// the cursor over another window) can appear under it — and a stale flag
    /// would let the island eat the click. `.leftMouseDragged` keeps the flag
    /// fresh through a text-selection drag, which emits drags, not moves.
    private static let mouseRoutingEvents: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDragged, .scrollWheel,
        .leftMouseDown, .rightMouseDown, .otherMouseDown
    ]

    /// An unpaired wake can leave a live-looking global monitor that no
    /// longer receives events. Keep the local monitor and any active drag.
    func rearmMouseRoutingAfterWake() {
        guard isShown else { return }
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        globalMouseMonitor = nil
        startMouseEventRouting()
        refreshMouseEventRouting()
    }

    private func startMouseEventRouting() {
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: Self.mouseRoutingEvents
            ) { [weak self] _ in
                // Synchronous: global-monitor callbacks already arrive on the
                // main thread, and the old `DispatchQueue.main.async` hop left
                // the flag one frame stale — a click in that frame hit the
                // still-opaque window and was eaten. `assumeIsolated` calls the
                // @MainActor method inline without re-introducing that lag.
                MainActor.assumeIsolated {
                    self?.handleIslandMouseActivity()
                }
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: Self.mouseRoutingEvents
            ) { [weak self] event in
                self?.handleIslandMouseActivity()
                return event
            }
        }
    }

    private func stopMouseEventRouting() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    /// One resolved layout for the SwiftUI host, native pointer routing,
    /// composer, pinned Case close button and non-activating companions.
    private func currentLayout() -> Layout {
        let base = Self.computeLayout()
        guard let presentation = edgePresentation, presentation.showsIsland,
              !presentation.separateAnswer else { return base }
        let placement = EdgeCommandLayout(
            anchor: edgeFan?.dragAnchor ?? base.edge, in: IslandScreenResolver.currentVisibleFrame(),
            compact: base.compactFrame, presentation: presentation,
            bandHeight: host?.acceptsExpandedHitTesting == true ? hoverBandHeight : 0,
            wingWidth: host?.agentWingWidth ?? 0, answerSize: host?.agentAnswerSize ?? .zero,
            occupied: EdgePopupCoordinator.shared.hostObstacles)
        let dx = placement.compact.minX - base.compactFrame.minX
        let dy = placement.compact.minY - base.compactFrame.minY
        return Layout(edge: base.edge, compactFrame: placement.compact,
                      expandedHostFrame: base.expandedHostFrame.offsetBy(dx: dx, dy: dy),
                      agentExpandedHostFrame: base.agentExpandedHostFrame.offsetBy(dx: dx, dy: dy),
                      leftNotificationFrame: base.leftNotificationFrame.offsetBy(dx: dx, dy: dy),
                      compactHeight: base.compactHeight, compactSize: base.compactSize)
    }

    // WHY: docs/decisions/2026-06-16-island-mouse-dead-zone.md
    private func refreshMouseEventRouting(layout: Layout? = nil, cursor: NSPoint = NSEvent.mouseLocation) {
        let layout = layout ?? currentLayout()
        if let fan = edgeFan, fan.isVisible {
            let overFan = fan.route(cursor)
            if edgePresentation?.showsIsland == false || (overFan && !fan.ignoresMouseEvents) {
                if !ignoresMouseEvents { ignoresMouseEvents = true }
                hoverHitBridge.setUpdateHover(nil)
                hoverHitBridge.clearAnswerClose()
                updateIslandHover(cursorOverContent: overFan)
                return
            }
        }
        // The window is permanently agent-sized. It must claim mouse events over
        // EACH rendered surface individually — never a bounding union of them.
        // The empty gap between the pill, wing and answer card must stay
        // click-through: with `ignoresMouseEvents == false` over a gap, `hitTest`
        // returns nil and AppKit EATS the event instead of passing it to the app
        // below — that was the system-wide "parts of the screen don't click /
        // scroll" bug that lasted the whole drop/agent cycle. The precise per-rect
        // gating mirrors `acceptsEvent` / `hitTest`, so routing claims exactly
        // what hit-testing accepts.
        let expanded = host?.acceptsExpandedHitTesting ?? false
        let row = edgePresentation?.row(in: layout.compactFrame) ?? layout.compactFrame
        let hover = hoverPanelHitZone(layout: layout)
        var activeFrames = IslandPanelMouseEventPolicy.activeFrames(
            compactFrame: row,
            expandedFrame: hover.expandedFrame,
            leftNotificationFrame: layout.leftNotificationFrame,
            agentSurfaceFrames: agentSurfaceScreenFrames(),
            idleHidden: idleHidden,
            expanded: expanded,
            notificationActive: notificationActive,
            hoverFrames: [hover.drawerFrame],
            showsCompact: edgePresentation?.showsRow != false && edgePresentation?.update == nil
        )
        var updateHover: IslandUpdateHover?
        if !idleHidden, let presentation = edgePresentation, presentation.showsRow,
           let update = presentation.update {
            // Keep the close button across the gap without capturing the gap.
            // Keyboard focus can also have revealed it before the pointer arrives.
            let compact = IslandHoverPanelHitZone.onScreen(compactFrame: layout.compactFrame,
                bandHeight: 0, commandInset: 0, edgeWindow: self).compactFrame
            let face = presentation.row(in: compact)
            if update.footprint(in: face).contains(cursor) {
                let revealed = hoverHitBridge.updateHover.value != nil
                    || hoverHitBridge.targetFrame(.init(update: .skip), in: self) != nil
                updateHover = update.hover(at: cursor, in: face, revealed: revealed)
                if case .button = updateHover { activeFrames.append(update.footprint(in: face)) }
            }
        }
        hoverHitBridge.setUpdateHover(updateHover)

        // The × stands outside the card. Claim only the button itself, the
        // space around it still belongs to the app underneath.
        if allowsAnswerPointerDispatch {
            if let close = hoverHitBridge.routeAnswerClose(at: convertPoint(fromScreen: cursor), in: self) {
                activeFrames.append(convertToScreen(close))
            }
        } else {
            hoverHitBridge.clearAnswerClose()
        }

        if hoverHitBridge.blocksPillAfterTodoDrag {
            hoverHitBridge.updateTodoDragExit(insidePill: layout.compactFrame.contains(cursor))
        }

        // Keep delivery of the mouse-up we own even after a drag leaves the
        // control. The bridge cancels activation on that first exit.
        let shouldIgnore = caseClosePress == nil && !hoverHitBridge.consumesPointerSequence
            && IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: cursor,
                activeFrames: activeFrames
            )

        // Hover blocker (spec §3 B10): cursor over actually-rendered island
        // content holds `.active` even when stationary. Fired only on the edge
        // so a hover doesn't spam the callback. Safe to compute on every routing
        // pass (including state-change refreshes) — it just tracks whether the
        // cursor is currently over content. The mouse-MOVE wake is fed
        // separately, from the real mouse monitors only (see
        // `startMouseEventRouting`), so a collapse-triggered refresh can never
        // self-wake the island.
        updateIslandHover(cursorOverContent: !shouldIgnore)
        if ignoresMouseEvents != shouldIgnore {
            ignoresMouseEvents = shouldIgnore
        }
    }

    /// The agent wing + answer rects in SCREEN space (empty while the agent flow
    /// is idle). Built from the SAME `IslandAgentHitZones` that `hitTest`'s
    /// `acceptsEvent` and `sendEvent`'s ✕ hotspot use, so mouse-routing claims
    /// exactly what hit-testing accepts — neither can drift into a dead zone.
    /// `wingRect`/`answerRect` are in the window's bottom-left bounds space, so a
    /// translate by the window origin lifts them to screen space.
    private func agentSurfaceScreenFrames() -> [NSRect] {
        guard let host, host.agentActive else { return [] }
        let zones = IslandAgentHitZones(
            boundsSize: frame.size,
            compactSize: host.compactSize,
            rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth,
            wingWidth: host.agentWingWidth,
            wingGap: IslandFrameLayout.agentWingGap,
            answerSize: host.agentAnswerSize, rowOffset: host.rowOffset
        )
        var rects: [NSRect] = []
        if host.agentWingWidth > 0 && edgePresentation?.showsRow != false {
            rects.append(zones.wingRect.offsetBy(dx: frame.minX, dy: frame.minY))
        }
        if let answer = agentAnswerScreenFrame() { rects.append(answer) }
        return rects
    }

    private func agentAnswerScreenFrame() -> NSRect? {
        guard let host, host.agentActive, host.agentAnswerSize != .zero else { return nil }
        let zones = IslandAgentHitZones(
            boundsSize: frame.size,
            compactSize: host.compactSize,
            rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth,
            wingWidth: host.agentWingWidth,
            wingGap: IslandFrameLayout.agentWingGap,
            answerSize: host.agentAnswerSize, rowOffset: host.rowOffset
        )
        return zones.answerRect.offsetBy(dx: frame.minX + host.answerOffset, dy: frame.minY)
    }

    @objc private func handleScreenChange() {
        guard isShown else { return }
        applyCurrentLayout(display: true)
    }
}
