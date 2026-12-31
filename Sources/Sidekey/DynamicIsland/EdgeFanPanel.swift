import AppKit
import Combine
import SwiftUI

struct EdgeFanStatus: Equatable {
    let permitsHover: Bool
    let recording: Bool
    let dimmed: Bool
    var voice: VoiceOrbMode? = nil
    var drawerActivity: VoiceOrbMode? = nil
    /// The Agent has a task and the voice key is up. It needs no ring.
    var agentWorking = false
    var computerUse = false
    var composing = false
    var closesAnswer = false
    var showsAnswerEscape = false
    var hasRequest = false
    var indicatorOnly = false
    var recordingPaused = false
    var drawerOpen = false
    var command: HoverTool?
    var dropMode: TranscriptionMode = .fast
    var editHint: EdgeEditHint?

    // The text composer owns the ring and its keyboard. A live readout
    // can yield the same space to tools without changing the underlying turn.
    var acceptsTools: Bool {
        // Drop may own the ring while the text editor still owns focus.
        !composing && voice != .agentTextInputActive && voice != .googleTextInputActive
    }
    var working: Bool { agentWorking || drawerActivity != nil || (voice != nil && acceptsTools) }

    // WHY: .project-docs/decisions/2026-12-30-edge-light-priorities.md
    // A question needs the user before the Agent's work can go on.
    private var task: EdgeLightState? {
        if hasRequest { return .waiting }
        guard agentWorking, voice == nil else { return nil }
        return computerUse ? .computerUse : .working
    }

    /// A meeting never leaves the light. Whatever else is going on takes
    /// the second half beside it, and the whole light without a meeting.
    var light: EdgeLightState {
        recording ? (recordingPaused ? .paused : .recording) : task ?? .idle
    }
    var secondLight: EdgeLightState? { recording ? task : nil }

    /// What the open ring shows. The resting light has its own colors.
    var activity: VoiceOrbMode? { voice ?? drawerActivity ?? (agentWorking ? .agentProcessing : nil) }

    var showsFullRing: Bool { drawerOpen || command != nil || voice != nil }
    var showsDropStrip: Bool { !indicatorOnly && (voice == .dropVoice || voice == .dropProcessing) }

    /// An editor has a fixed width. Only live speech needs space to grow.
    /// A Drop into that editor owns a second, possibly displaced, slot.
    func popupSlot(at edge: EdgeAnchor, in area: CGRect, editor: CGRect?, dropSlot: CGRect?) -> CGRect? {
        guard voice == .agentTextInputActive || voice == .googleTextInputActive else { return dropSlot }
        return editor ?? edge.inputLayout(in: area).composer
    }

    /// The answer host can move before the fan receives this presentation.
    /// Resolve the same displaced strip from the incoming status on that pass.
    func dropSlot(at edge: EdgeAnchor, in area: CGRect, avoiding obstacles: [CGRect]) -> CGRect? {
        guard showsDropStrip else { return nil }
        return edge.inputLayout(in: area).displacedDropSlot(avoiding: obstacles)
    }

    var unfoldsOrb: Bool { voice?.isActive ?? agentWorking }

    var restingLabel: String {
        ["Open Settings", recording ? "meeting recording" : nil, agentWorking ? (computerUse ? "Computer Use" : "Agent working") : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var closesTranslation: Bool { command == .translate || command == .subtitles }

    func symbol(highlighted: Bool) -> String? {
        guard voice == nil else { return nil }
        if (drawerOpen || closesTranslation) && highlighted { return "xmark" }
        return command?.edgeSymbol(mode: dropMode)
    }
}

enum EdgeLightState: Equatable {
    case idle, waiting, working, computerUse, recording, paused

    var travels: Bool { self == .working || self == .computerUse }
}

@MainActor
final class EdgeFanModel: ObservableObject {
    @Published var layout = EdgeFanLayout(anchor: EdgeAnchor(side: .right, fraction: 0.47), slots: [])
    @Published var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
    @Published var expanded = false
    @Published var hovered: EdgeFanTarget?
    @Published var dragging = false
    @Published var pressed: EdgeFanTarget?
    @Published var search: EdgeFanSearch?
    var editQuery: (String) -> Void = { _ in }
    var searchCommand: (IslandHoverSearchCommand) -> Void = { _ in }
    var takeSearchFocus: (UUID) -> Bool = { _ in false }
    // Prepare an empty, unattached field during hover dwell. A cancelled
    // hover can keep it. Each editor session still gets a pristine field.
    private var preparedField: IslandHoverSearchNativeField?

    func prepareSearchField() {
        if preparedField == nil { preparedField = IslandHoverSearchNativeField(frame: .zero) }
    }

    func makeSearchField() -> IslandHoverSearchNativeField {
        defer { preparedField = nil }
        return preparedField ?? IslandHoverSearchNativeField(frame: .zero)
    }

    var scrollDirection: CGFloat = 0
    // The true layout stays fixed under a drag. Hit testing against the
    // animated neighbours would send them back as they crossed the cursor.
    var preview: EdgeFanLayout?
    var displayed: EdgeFanLayout { preview ?? layout }
    @Published var lift: EdgeToolDrag?
    var activate: (EdgeFanTarget) -> Void = { _ in }
    var customize: (EdgeToolAction) -> Void = { _ in }
    var scroll: (Int) -> Void = { _ in }
    var moveTool: (HoverTool, HoverTool) -> Void = { _, _ in }
    var dismiss: () -> Void = {}

    var hasQuery: Bool { search?.query.isEmpty == false }

    var visibleButtons: [EdgeFanTarget] {
        guard let lift, !displayed.tools.contains(lift.source) else { return displayed.buttons }
        return displayed.buttons + [.tool(lift.source)]
    }

    func displayLayout(for target: EdgeFanTarget) -> EdgeFanLayout {
        if let lift, target == .tool(lift.source) { return lift.pickup }
        return displayed
    }

    /// The light keeps its place. Tools, the voice ring and a drag need the
    /// room beside it, so the × returns once they are done.
    var showsAnswerClose: Bool {
        status.closesAnswer && !expanded && !dragging && !status.showsFullRing && !status.indicatorOnly
    }

    var allowsOnboardingHint: Bool {
        !expanded && !dragging && !status.showsFullRing && !status.closesAnswer &&
            !status.agentWorking && !status.indicatorOnly && editLegend == nil
    }

    var editLegend: (hint: EdgeEditHint, frame: CGRect)? {
        guard !expanded, !status.showsFullRing, !status.closesAnswer, !status.hasRequest, !status.recording,
              let hint = status.editHint else { return nil }
        return (hint, layout.editFrame(for: hint.size))
    }
}

/// Kept independent of the much larger island window so the orb can live
/// flush against the selected display without drawing on the next display.
@MainActor
final class EdgeFanPanel: NSPanel {
    private let model = EdgeFanModel()
    private var slots: AnyCancellable?
    private var shotObservation: AnyCancellable?
    private var hintObservation: AnyCancellable?
    private var preparingShot = false
    private var deferredPresentation: (anchor: EdgeAnchor, visible: CGRect, status: EdgeFanStatus)?
    private let store: HoverLayoutStore
    private let appState: AppState
    private var wheel = EdgeFanScroll()
    private var pendingLift: Task<Void, Never>?
    private var dragScroll: Task<Void, Never>?
    private var liftDeadline: TimeInterval = 0
    private var trackingMenu = false
    private var anchor: EdgeAnchor?
    var showMenu: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }
    var companionFrames: () -> (notification: CGRect?, meeting: CGRect?) = {
        let panel = IslandNotificationPanel.shared
        return (panel.adjacentFrame, panel.meetingFrame)
    }
    private var workArea = CGRect.zero
    private var start: CGPoint?
    private var grabOffset = CGSize.zero
    private var dragging: Bool {
        get { model.dragging }
        set { if newValue != model.dragging { model.dragging = newValue } }
    }
    private let placement: EdgeFanPreferences
    private var suppressUntilExit = false
    private var pendingOpen: Task<Void, Never>?
    private var focusPending = false
    // A passing hover releases focus on exit. Explicit keyboard or field
    // interaction keeps the menu available away from the screen edge.
    private var keepsSearchOpen = false
    private var openedByShortcut = false
    private var lastSearchPointer: CGPoint?
    var onAction: (EdgeFanTarget) -> Void = { _ in }
    var onLayoutChange: () -> Void = {}
    var dropObstacles: [CGRect] = [] {
        didSet {
            guard dropObstacles != oldValue, model.status.showsDropStrip else { return }
            updateLayout(for: currentAnchor, status: model.status)
        }
    }
    var currentAnchor: EdgeAnchor { model.layout.anchor }
    var isExpanded: Bool { model.expanded }
    var currentLayout: EdgeFanLayout { model.layout }
    var currentSearch: EdgeFanSearch? { model.search }
    var menuBounds: CGRect { convertToScreen(model.layout.menuBounds) }
    var surfaceBounds: CGRect { convertToScreen(model.layout.surfaceBounds) }
    var editHintBounds: CGRect? { model.editLegend.map { convertToScreen($0.frame) } }
    var onboardingHintBounds: CGRect? {
        guard placement.showsOnboardingHint, model.allowsOnboardingHint else { return nil }
        return convertToScreen(OnboardingEdgeHint.frame(in: model.layout))
    }
    var dragAnchor: EdgeAnchor? { dragging ? currentAnchor : nil }

    init(flow: IslandAgentFlowStore, store: HoverLayoutStore? = nil, appState: AppState? = nil,
         placement: EdgeFanPreferences? = nil) {
        self.placement = placement ?? .shared
        self.store = store ?? .shared
        self.appState = appState ?? .shared
        let rect = CGRect(origin: .zero, size: model.layout.size)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        isFloatingPanel = true
        level = .screenSaver
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary,
                              .ignoresCycle, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: EdgeFanView(model: model, flow: flow, meeting: self.appState, placement: self.placement))
        view.sizingOptions = []
        view.frame = rect
        contentView = view
        model.activate = { [weak self] in self?.activate($0) }
        model.dismiss = { [weak self] in
            guard let self, !self.preparingShot else { return }
            self.collapse()
        }
        model.customize = { [weak self] in self?.customize($0) }
        model.scroll = { [weak self] in self?.scroll(by: $0) }
        model.moveTool = { [weak self] in self?.moveTool($0, $1) }
        model.editQuery = { [weak self] in self?.editQuery($0) }
        model.searchCommand = { [weak self] in self?.handleSearchCommand($0) }
        model.takeSearchFocus = { [weak self] id in
            guard let self, !self.preparingShot, self.focusPending, self.model.search?.id == id else { return false }
            self.focusPending = false
            self.makeKey()
            return true
        }
        // Both the global shortcut and the fan go through this same capture
        // interval. @Published sends its new value before the setter returns.
        shotObservation = self.appState.$screenshotPreparing.removeDuplicates().sink { [weak self] preparing in
            guard let self else { return }
            self.preparingShot = preparing
            if preparing {
                self.pendingOpen?.cancel()
                self.pendingOpen = nil
                self.pendingLift?.cancel()
                self.pendingLift = nil
                return
            }
            if self.model.expanded || self.start != nil { self.collapse() }
            if let pending = self.deferredPresentation {
                self.present(anchor: pending.anchor, visible: pending.visible, status: pending.status)
            }
        }
        hintObservation = self.placement.$showsOnboardingHint.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.onLayoutChange() }
        slots = self.store.objectWillChange
            .merge(with: HotkeyPreferences.shared.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.anchor != nil else { return }
                self.updateLayout(for: self.currentAnchor, status: self.model.status)
            }
    }

    override var canBecomeKey: Bool { model.search != nil }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func resignKey() {
        super.resignKey()
        if model.search != nil && !trackingMenu && !preparingShot { collapse() }
    }

    private func makeLayout(for anchor: EdgeAnchor, status: EdgeFanStatus, offset: Int,
                            selection: [HoverTool]) -> EdgeFanLayout {
        let keys = HotkeyPreferences.shared
        return EdgeFanLayout(anchor: anchor, slots: selection, recording: status.recording,
                             in: workArea, mode: status.dropMode,
                             bindings: keys.configuration.edgeBindings(unavailable: keys.unavailableToolShortcuts),
                             offset: offset, search: model.search,
                             dropAvoiding: status.showsDropStrip ? dropObstacles : [])
    }

    private func updateLayout(for anchor: EdgeAnchor, status: EdgeFanStatus, offset: Int? = nil) {
        let layout = makeLayout(for: anchor, status: status,
                                offset: offset ?? (model.expanded ? model.layout.window.offset : 0),
                                selection: store.edgeTools)
        guard model.layout != layout || frame != layout.frame else { return }
        if model.expanded, model.layout.window.selection != layout.window.selection {
            cancelToolPress()
            model.hovered = nil
        }
        model.layout = layout
        if let lift = model.lift { updateLift(at: lift.cursor, layoutChanged: true) }
        if frame != layout.frame { setFrame(layout.frame, display: dragging) }
        if model.expanded { onLayoutChange() }
    }

    func present(anchor: EdgeAnchor, visible: CGRect, status: EdgeFanStatus) {
        if preparingShot {
            deferredPresentation = (anchor, visible, status)
            return
        }
        deferredPresentation = nil
        if status.indicatorOnly != model.status.indicatorOnly { collapse() }
        if self.anchor != anchor || workArea != visible || model.status.recording != status.recording {
            collapse()
            self.anchor = anchor
            workArea = visible
            updateLayout(for: anchor, status: status)
            suppressUntilExit = false
        } else if model.status.dropMode != status.dropMode || status.showsDropStrip != model.status.showsDropStrip {
            updateLayout(for: anchor, status: status)
        }
        // A press on Translate must never become a click on Subtitles if
        // the user closes the editor with Escape before releasing the mouse.
        if model.pressed == .orb, !dragging, model.status.command != status.command,
           model.status.closesTranslation || status.closesTranslation {
            cancelToolPress()
        }
        if status.voice != model.status.voice || status.composing != model.status.composing
            || status.closesAnswer != model.status.closesAnswer
            || status.drawerOpen != model.status.drawerOpen || status.hasRequest != model.status.hasRequest
            || (!status.permitsHover && model.expanded && !openedByShortcut) {
            // Keep a query and selection across listening → processing →
            // reply. A press on an old ring must not reach the new one.
            if model.expanded && status.acceptsTools && !status.hasRequest && !status.drawerOpen
                && (status.permitsHover || openedByShortcut) {
                if model.pressed == .orb || model.pressed == .closeAnswer { cancelToolPress() }
            } else {
                collapse()
            }
        }
        if model.status != status { model.status = status }
        if !isVisible { orderFrontRegardless() }
        _ = route(NSEvent.mouseLocation)
    }

    func hideFan() {
        deferredPresentation = nil
        collapse()
        if isVisible { orderOut(nil) }
    }

    private func collapse() {
        pendingOpen?.cancel()
        pendingOpen = nil
        if dragging, let anchor { move(to: anchor) }
        cancelToolPress()
        wheel = EdgeFanScroll()
        dragging = false
        if model.hovered != nil { model.hovered = nil }
        let changed = model.expanded
        if changed { model.expanded = false }
        openedByShortcut = false
        endSearch()
        suppressUntilExit = true
        ignoresMouseEvents = true
        if changed { onLayoutChange() }
    }

    private func activate(_ target: EdgeFanTarget) {
        guard isVisible, model.status.acceptsTools, !model.status.hasRequest || target == .closeAnswer else { return }
        guard target == .closeAnswer ? model.status.closesAnswer : model.layout.targets.contains(target) else { return }
        guard !model.status.indicatorOnly else { return }
        // A meeting can start between mouse-down and the next presentation
        // update. The separate Stop control owns the recording now.
        if target == .tool(.meetingRecord), appState.meetingRecordingActive || model.status.working { return }
        if target == .search {
            guard model.expanded else { return }
            beginSearch(keepOpen: true)
            return
        }
        guard !preparingShot else { return }
        if target == .tool(.screenshot) {
            guard model.expanded else { return }
            // The action starts capture synchronously. A permission prompt or
            // an ignored request has no capture and no completion to wait for.
            onAction(target)
            if !preparingShot { collapse() }
            return
        }
        if model.hasQuery && target == .orb {
            closeSearch()
            return
        }
        if target == .closeAnswer, !model.showsAnswerClose { return }
        if target == .orb, model.status.voice != nil, !model.status.drawerOpen {
            if model.expanded { collapse() }
            else {
                let ring = model.layout.input.ring
                openFan(at: convertPoint(toScreen: CGPoint(x: ring.midX, y: ring.midY)))
            }
            return
        }
        if target == .add && !model.expanded { return }
        if case .tool(let tool) = target, (!model.expanded || tool.isComingSoon) { return }
        if target == .tool(.translate) {
            // The fan sits above the editor. Retire the search field and
            // buttons now so they cannot fade out over the first keystroke.
            withTransaction(\.disablesAnimations, true) { collapse() }
        } else {
            collapse()
        }
        onAction(target)
    }

    private func beginSearch(keepOpen: Bool) {
        keepsSearchOpen = keepOpen
        guard model.search == nil else { return }
        focusPending = true
        model.scrollDirection = 0
        model.search = EdgeFanSearch(savedOffset: model.layout.window.offset)
        appState.edgeSearchActive = true
        updateLayout(for: currentAnchor, status: model.status)
    }

    private func closeSearch() {
        if openedByShortcut { collapse() }
        else { endSearch() }
    }

    private func endSearch() {
        guard let search = model.search else { return }
        focusPending = false
        keepsSearchOpen = false
        lastSearchPointer = nil
        model.search = nil
        appState.edgeSearchActive = false
        if model.hovered != nil { model.hovered = nil }
        model.scrollDirection = 0
        wheel = EdgeFanScroll()
        if !dragging { cancelToolPress() }
        makeFirstResponder(nil)
        if isKeyWindow { resignKey() }
        updateLayout(for: currentAnchor, status: model.status, offset: model.expanded ? search.savedOffset : 0)
    }

    private func editQuery(_ value: String) {
        guard var search = model.search, search.query != value else { return }
        cancelToolPress()
        wheel = EdgeFanScroll()
        if model.hovered != nil { model.hovered = nil }
        model.scrollDirection = 0
        keepsSearchOpen = true
        search.setQuery(value, recording: model.status.recording || model.status.working)
        model.search = search
        updateLayout(for: currentAnchor, status: model.status,
                     offset: search.matches == nil ? search.savedOffset : 0)
    }

    private func handleSearchCommand(_ command: IslandHoverSearchCommand) {
        guard var search = model.search, model.expanded else { return }
        switch command {
        case .cancel:
            if model.lift != nil { finishLift(at: nil) }
            else if !search.query.isEmpty { editQuery("") }
            else { closeSearch() }
        case .activate:
            if let tool = search.selected, start == nil, model.layout.tools.contains(tool) {
                activate(.tool(tool))
            }
        case .previous, .next:
            guard start == nil else { return }
            let step = command == .next ? 1 : -1
            model.hovered = nil
            keepsSearchOpen = true
            let offset = search.step(step, in: model.layout.window)
            model.search = search
            if offset != model.layout.window.offset {
                updateLayout(for: currentAnchor, status: model.status, offset: offset)
            }
        }
    }

    private func hit(_ cursor: NSPoint) -> EdgeFanTarget? {
        let hovered = model.expanded && model.hovered != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? model.hovered : nil
        let point = convertPoint(fromScreen: cursor)
        if model.status.voice != nil && !model.expanded && !model.status.drawerOpen {
            let ring = model.layout.input.ring
            return !model.status.hasRequest && hypot(point.x - ring.midX, point.y - ring.midY) <= ring.width / 2
                ? .orb : nil
        }
        let target = model.layout.target(at: point, open: model.expanded,
                            closesAnswer: model.status.closesAnswer, drawerOpen: model.status.drawerOpen,
                            fullRing: model.status.showsFullRing,
                            magnified: hovered)
        // A waiting question leaves the light passive. The answer can still close.
        return model.status.hasRequest && target != .closeAnswer ? nil : target
    }

    // A hover ring folds back into a narrow light when the drag starts.
    // Keep the grab point on the visible control, independent of menu width.
    private func placement(at cursor: CGPoint) -> EdgeAnchor {
        let center = CGPoint(x: cursor.x - grabOffset.width, y: cursor.y - grabOffset.height)
        return .nearest(to: center, in: workArea, preferring: currentAnchor.side)
    }

    private func move(to next: EdgeAnchor) {
        updateLayout(for: next, status: model.status)
        if !model.expanded { onLayoutChange() }
    }

    /// The island's two existing mouse monitors drive this too. Hold the
    /// fan across gaps, but let the underlying app receive every gap click.
    func route(_ cursor: NSPoint) -> Bool {
        guard isVisible, model.status.acceptsTools,
              !model.status.hasRequest || model.status.closesAnswer else {
            if !ignoresMouseEvents { ignoresMouseEvents = true }
            return false
        }
        if model.status.indicatorOnly {
            if !ignoresMouseEvents { ignoresMouseEvents = true }
            return false
        }
        if start != nil || trackingMenu { return true }
        if preparingShot { return model.expanded || model.hovered != nil }
        if model.expanded && !keepsSearchOpen {
            let cards = companionFrames()
            if !EdgeFanLayout.retainsFan(at: cursor, frame: menuBounds, notification: cards.notification,
                                         meeting: cards.meeting) { collapse() }
        }
        let target = hit(cursor)
        if target == nil { suppressUntilExit = false }
        // A layout update can bring a different result under a stationary
        // mouse. Only real pointer movement takes over from the keyboard.
        if model.search == nil || lastSearchPointer != cursor {
            lastSearchPointer = model.search == nil ? nil : cursor
            if target != model.hovered {
                model.hovered = target
                if case .tool(let tool) = target, model.layout.window.filtering,
                   model.search?.selected != tool, !tool.isComingSoon {
                    model.search?.select(tool)
                }
            }
        }
        let ignore = target == nil
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
        if target == .orb && !model.expanded && model.status.permitsHover && !suppressUntilExit
            && NSEvent.pressedMouseButtons == 0 {
            if pendingOpen == nil {
                pendingOpen = Task { @MainActor [weak self] in
                    let deadline = ContinuousClock.now.advanced(by: .milliseconds(110))
                    if !Task.isCancelled, self?.model.status.working == false { self?.model.prepareSearchField() }
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard let self else { return }
                    self.pendingOpen = nil
                    guard self.isVisible, self.start == nil, self.model.status.permitsHover,
                          self.hit(NSEvent.mouseLocation) == target, NSEvent.pressedMouseButtons == 0 else { return }
                    self.openFan(at: NSEvent.mouseLocation)
                }
            }
        } else {
            pendingOpen?.cancel()
            pendingOpen = nil
        }
        return model.expanded || target != nil
    }

    func openFromShortcut() {
        openFan(at: NSEvent.mouseLocation, fromShortcut: true)
    }

    /// An explicit show has the same focus and busy rules as the shortcut,
    /// but a second request keeps the search and its query intact.
    func showSearchForAgent() -> Bool {
        openFan(at: NSEvent.mouseLocation, fromShortcut: true, togglesIfOpen: false)
        return isVisible && model.expanded && model.search != nil && openedByShortcut
    }

    func openFan(at point: NSPoint, fromShortcut: Bool = false, togglesIfOpen: Bool = true) {
        guard !model.status.indicatorOnly else { return }
        // "Show tools on hover" only controls the pointer trigger. A
        // shortcut must still respect the ring's current owner.
        guard isVisible, start == nil, !trackingMenu, !appState.hotkeyRecordingActive,
              model.status.acceptsTools,
              !model.status.hasRequest, !model.status.drawerOpen,
              fromShortcut || (model.status.permitsHover && !model.expanded) else { return }
        pendingOpen?.cancel()
        pendingOpen = nil
        guard !preparingShot else { return }
        // A first press can take over a passing hover. A second dismisses
        // the fan even if the editor is still mounting or contains a query.
        if fromShortcut && openedByShortcut && togglesIfOpen {
            collapse()
            return
        }
        openedByShortcut = fromShortcut
        if !model.expanded && model.layout.window.offset != 0 {
            updateLayout(for: currentAnchor, status: model.status, offset: 0)
        }
        model.expanded = true
        lastSearchPointer = point
        // Hover alone must not take keyboard focus from a Drop target
        // or consume Escape. A deliberate shortcut or loupe still searches.
        if !model.status.working || fromShortcut {
            beginSearch(keepOpen: fromShortcut)
        } else {
            // Without a search field the frame stays put, but the buttons
            // now occupy space previously available to answers and Notify.
            onLayoutChange()
        }
        orderFrontRegardless()
        _ = route(point)
    }

    private func scroll(by steps: Int) {
        guard !preparingShot, model.expanded, start == nil || model.lift != nil, !trackingMenu, steps != 0 else { return }
        let window = model.layout.window
        let offset = max(0, min(window.maxOffset, window.offset + steps))
        guard offset != window.offset else { return }
        model.search?.scrolled(to: offset, in: window)
        model.scrollDirection = steps > 0 ? 1 : -1
        model.hovered = nil
        updateLayout(for: currentAnchor, status: model.status, offset: offset)
    }

    private func customize(_ action: EdgeToolAction) {
        guard isVisible, model.expanded, !model.status.hasRequest, model.status.voice == nil else { return }
        switch action {
        case .hotkey(let tool):
            guard !tool.isComingSoon, model.layout.tools.contains(tool) else { return }
            collapse()
            onAction(.hotkey(tool))
        case .remove(let tool):
            guard model.layout.tools.contains(tool), store.removeEdgeTool(tool) else { return }
            updateLayout(for: currentAnchor, status: model.status)
        }
    }

    private func openMenu(for event: NSEvent, at cursor: CGPoint) -> Bool {
        guard model.expanded, model.status.voice == nil, start == nil,
              case .tool(let tool) = hit(cursor), let contentView else { return false }
        var chosen: EdgeToolAction?
        let menu = EdgeToolAction.menu(for: tool, removable: store.edgeTools.contains(tool)) { chosen = $0 }
        trackingMenu = true
        model.pressed = .tool(tool)
        showMenu(menu, event, contentView)
        model.pressed = nil
        trackingMenu = false
        // AppKit still owns the keyboard inside the NSMenu action.
        if let chosen { customize(chosen) }
        _ = route(NSEvent.mouseLocation)
        return true
    }

    private func prepareLift(of target: EdgeFanTarget, timestamp: TimeInterval) {
        guard case .tool(let tool) = target,
              model.layout.window.canMove(tool),
              model.layout.tools.contains(where: { $0 != tool && model.layout.window.canMove($0) }) else { return }
        pendingLift?.cancel()
        liftDeadline = timestamp + 0.26
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(260))
        pendingLift = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.beginLiftIfDue(at: .infinity)
        }
    }

    /// Holding still lifts the card, but a deliberate drag need not wait for
    /// the timer. Use event timestamps even when the main thread is busy.
    private func beginLiftIfDue(at timestamp: TimeInterval, cursor: CGPoint? = nil) {
        guard pendingLift != nil, model.expanded, let start,
              case .tool(let tool) = model.pressed else { return }
        if timestamp < liftDeadline {
            guard let cursor, hypot(cursor.x - start.x, cursor.y - start.y) >= 5 else { return }
        }
        pendingLift?.cancel()
        pendingLift = nil
        let point = convertPoint(fromScreen: start)
        model.lift = EdgeToolDrag(source: tool, start: point, cursor: point, pickup: model.layout)
        model.pressed = nil
    }

    private func updateLift(at point: CGPoint, layoutChanged: Bool = false) {
        guard var lift = model.lift else { return }
        let previous = lift.destination
        let previousStep = lift.edge?.step
        let window = model.layout.window
        lift.move(to: point, in: model.layout, preview: true)
        if layoutChanged || lift.destination != previous {
            model.preview = lift.destination.flatMap { window.moving(lift.source, to: $0) }.map {
                makeLayout(for: currentAnchor, status: model.status, offset: window.offset, selection: $0)
            }
        }
        model.lift = lift
        updateDragScroll(lift, previousStep: previousStep)
    }

    /// Keep moving even when AppKit stops delivering drag events. A short
    /// dwell leaves time to drop on the end row without scrolling. Subsequent
    /// steps use the latest pointer depth, one row at a time even after a stall.
    private func updateDragScroll(_ lift: EdgeToolDrag, previousStep: Int?) {
        let window = model.layout.window
        guard let edge = lift.edge, (0...window.maxOffset).contains(window.offset + edge.step),
              lift.pickup.window.offset != window.offset ||
                hypot(lift.cursor.x - lift.start.x, lift.cursor.y - lift.start.y) >= 5 else {
            dragScroll?.cancel()
            dragScroll = nil
            return
        }
        guard previousStep != edge.step || dragScroll == nil else { return }
        dragScroll?.cancel()
        dragScroll = Task { @MainActor [weak self] in
            var delay = max(.milliseconds(360), edge.interval)
            while !Task.isCancelled {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.model.expanded, let current = self.model.lift?.edge,
                      current.step == edge.step, !Task.isCancelled else { return }
                self.scroll(by: current.step)
                delay = current.interval
            }
        }
    }

    private func cancelToolPress() {
        dragScroll?.cancel()
        dragScroll = nil
        pendingLift?.cancel()
        pendingLift = nil
        start = nil
        if model.pressed != nil { model.pressed = nil }
        model.preview = nil
        if model.lift != nil { model.lift = nil }
    }

    private func finishLift(at point: CGPoint?) {
        guard var lift = model.lift else { return }
        cancelToolPress()
        if let point {
            lift.move(to: point, in: model.layout)
            if let destination = lift.destination {
                moveTool(lift.source, destination)
                return
            }
        }
        // A cancelled drag can have scrolled its own source off the page.
        scroll(by: lift.pickup.window.offset - model.layout.window.offset)
    }

    private func moveTool(_ source: HoverTool, _ destination: HoverTool) {
        guard model.expanded, store.moveEdgeTool(source, to: destination, in: model.layout.window) else { return }
        updateLayout(for: currentAnchor, status: model.status)
    }

    override func sendEvent(_ event: NSEvent) {
        if preparingShot {
            switch event.type {
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .scrollWheel, .keyDown: return
            default: break
            }
        }
        let cursor = convertPoint(toScreen: event.locationInWindow)
        if dragging, event.type == .keyDown,
           EscapeCloseEventMonitor.isBareEscape(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            collapse()
            return
        }
        if model.search != nil {
            switch event.type {
            case .leftMouseDown, .rightMouseDown:
                // Leave selection, the cancel cell and the editing menu with AppKit.
                if hit(cursor) == .search {
                    keepsSearchOpen = true
                    super.sendEvent(event)
                    return
                }
            case .leftMouseDragged, .leftMouseUp:
                if start == nil { super.sendEvent(event); return }
            case .keyDown where EscapeCloseEventMonitor.isBareEscape(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
                && (firstResponder as? NSTextView)?.hasMarkedText() != true:
                if !event.isARepeat { handleSearchCommand(.cancel) }
                return
            default: break
            }
        }
        switch event.type {
        case .scrollWheel:
            if start != nil && (model.lift == nil || !event.momentumPhase.isEmpty) { return }
            guard model.expanded, model.layout.window.maxOffset > 0, !trackingMenu else {
                super.sendEvent(event)
                return
            }
            let count = wheel.steps(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                    precise: event.hasPreciseScrollingDeltas, mirrored: model.layout.mirrored,
                                    began: event.phase.contains(.began), timestamp: event.timestamp)
            scroll(by: count)
            if count != 0 { _ = route(cursor) }
        case .rightMouseDown:
            _ = openMenu(for: event, at: cursor)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control), openMenu(for: event, at: cursor) { return }
            guard let target = hit(cursor), target != .tool(.meetingRecord) || !model.status.working else { return }
            start = cursor
            if target == .orb {
                let control = model.status.voice != nil && !model.status.drawerOpen
                    ? model.layout.input.ring : model.layout.rect(.orb, open: model.status.showsFullRing)
                let center = convertPoint(toScreen: CGPoint(x: control.midX, y: control.midY))
                // The expanded idle ring shrinks to the strip under the pointer.
                grabOffset = model.expanded && !model.status.showsFullRing ? .zero
                    : CGSize(width: cursor.x - center.x, height: cursor.y - center.y)
            }
            model.pressed = target
            prepareLift(of: target, timestamp: event.timestamp)
        case .leftMouseDragged:
            guard let start, anchor != nil else { return }
            beginLiftIfDue(at: event.timestamp, cursor: cursor)
            if model.lift != nil {
                updateLift(at: event.locationInWindow)
                return
            }
            if pendingLift != nil { return }
            if !model.hasQuery, model.pressed == .orb,
               dragging || hypot(cursor.x - start.x, cursor.y - start.y) >= 5 {
                if !dragging {
                    dragging = true
                    model.expanded = false
                    openedByShortcut = false
                    endSearch()
                }
                move(to: placement(at: cursor))
            } else if model.pressed != .orb, hit(cursor) != model.pressed {
                model.pressed = nil
            }
        case .leftMouseUp:
            guard start != nil else { return }
            beginLiftIfDue(at: event.timestamp, cursor: cursor)
            if model.lift != nil {
                finishLift(at: event.locationInWindow)
                _ = route(cursor)
                return
            }
            let pressed = model.pressed
            cancelToolPress()
            if dragging {
                dragging = false
                let location = placement(at: cursor)
                if location != currentAnchor { move(to: location) }
                anchor = location
                placement.set(location)
                suppressUntilExit = true
            } else if let pressed, pressed == hit(cursor) {
                activate(pressed)
            }
            _ = route(cursor)
        default: super.sendEvent(event)
        }
    }
}

struct EdgeFanView: View {
    @ObservedObject var model: EdgeFanModel
    let flow: IslandAgentFlowStore
    var meeting: AppState = .shared
    var placement: EdgeFanPreferences = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func reveal(_ target: EdgeFanTarget) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        // Fade the outgoing label before its neighbour reaches it. This
        // applies to the first wheel step too, before a direction is known.
        let removal = AnyTransition.opacity.animation(.easeIn(duration: model.layout.window.maxOffset > 0 ? 0.04 : 0.12))
        if model.scrollDirection != 0 {
            let distance = 10 * model.scrollDirection
            let dx: CGFloat = model.layout.anchor.side.horizontal ? (model.layout.mirrored ? -distance : distance) : 0
            let insertion = AnyTransition.offset(x: dx, y: dx == 0 ? distance : 0)
                .combined(with: .opacity).animation(.easeOut(duration: 0.09).delay(0.14))
            return .asymmetric(insertion: insertion, removal: removal)
        }
        let ring = model.layout.rect(.orb, open: true)
        let button = model.layout.rect(target, open: true)
        let dx = ring.midX - button.midX
        let dy = button.midY - ring.midY
        let amount = min(0.18, 18 / max(1, hypot(dx, dy)))
        return .asymmetric(insertion: .offset(x: dx * amount, y: dy * amount).combined(with: .opacity),
                           removal: removal)
    }

    /// Wait for the ring to fold into the light, then grow out of it. Leave
    /// at once, because the ring needs the same room.
    private var closeReveal: AnyTransition {
        guard !reduceMotion else { return .identity }
        let side = model.layout.anchor.side
        let insertion = AnyTransition.offset(x: side == .left ? -8 : side == .right ? 8 : 0,
                                             y: side == .top ? -8 : side == .bottom ? 8 : 0)
            .combined(with: .opacity).animation(.easeOut(duration: 0.18).delay(0.16))
        return .asymmetric(insertion: insertion, removal: .opacity.animation(.easeIn(duration: 0.08)))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.expanded {
                if let lift = model.lift, model.displayed.tools.contains(lift.source) {
                    let slot = model.displayed.rect(.tool(lift.source), open: true)
                    let shape = RoundedRectangle(cornerRadius: EdgeFanLayout.toolRadius, style: .continuous)
                    shape.fill(.white.opacity(0.055))
                        .overlay { shape.strokeBorder(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: model.layout.size.height - slot.midY)
                        .transition(reduceMotion ? .identity : .opacity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                ForEach(model.visibleButtons, id: \.self) { target in
                    if target == .search {
                        EdgeFanSearchBar(model: model)
                            .transition(reveal(.search))
                    } else {
                        control(target)
                            .id(model.displayLayout(for: target).motionGroup[target])
                            .transition(model.layout.window.filtering ? .identity : reveal(target))
                    }
                }
                if let rect = model.layout.emptyResult {
                    Text("No tools found")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: rect.width, height: rect.height)
                        .background(EdgeControlSurface.tint(opaque: true),
                                    in: RoundedRectangle(cornerRadius: EdgeFanLayout.toolRadius))
                        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
                        .allowsHitTesting(false)
                        .transition(.identity)
                }
            }
            if let mode = model.status.voice, !model.expanded, !model.status.drawerOpen,
               mode != .agentTextInputActive, mode != .googleTextInputActive {
                EdgeVoiceActivity(flow: flow, mode: mode, layout: model.layout)
                    .modifier(EdgeContentVisibility(hidden: model.status.indicatorOnly))
                    .transition(reduceMotion ? .identity : .opacity)
            }
            if let legend = model.editLegend {
                let side = model.layout.anchor.side
                EdgeEditLegend(hint: legend.hint, frame: legend.frame,
                               lightFrame: model.layout.rect(.orb, open: false))
                    .position(x: legend.frame.midX, y: model.layout.size.height - legend.frame.midY)
                    .transition(EdgeEditLegend.transition(from: side, reduced: reduceMotion))
            }
            if model.allowsOnboardingHint {
                OnboardingEdgeHint(placement: placement, layout: model.layout)
            }
            control(.orb)
            if model.showsAnswerClose {
                EdgeAnswerClose(model: model)
                    .transition(closeReveal)
            }
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .clipped()
        // A passive message can take over the same space as a voice
        // ring. Retire that ring before the new actions accept a click.
        .transaction(value: model.status.showsFullRing) { transaction in
            guard model.status.indicatorOnly, !model.status.showsFullRing else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .transaction(value: model.status.command) { transaction in
            // The full ring appears with the focused field, including on hotkey open.
            guard model.status.command == .translate else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        // A result and the card it replaces share a slot. Retire the old
        // label in the same frame, even when its hover animation is running.
        .transaction(value: model.search?.query ?? "") { transaction in
            guard model.expanded, model.search != nil else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .animation(reduceMotion || model.layout.window.filtering ? nil : .easeInOut(duration: 0.19), value: model.layout.window.offset)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: model.expanded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: model.status.voice != nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: model.status.showsFullRing)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: model.showsAnswerClose)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.status.command)
        .transaction { transaction in
            if model.dragging {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .background(IslandHoverMenuDismissObserver(enabled: model.expanded || model.dragging, consumesEscapeElsewhere: false,
                                                    dismissOnClickThrough: true,
                                                    ignores: { event in
                                                        event.window is IslandNotificationPanel ||
                                                        event.window is EdgeMeetingControlPanel ||
                                                        (model.search != nil && event.type == .keyDown && event.window is EdgeFanPanel)
                                                    },
                                                    onDismiss: model.dismiss))
    }

    private func control(_ target: EdgeFanTarget) -> some View {
        EdgeFanControl(target: target, model: model, meeting: meeting, status: model.status,
                       expanded: model.expanded, layout: model.layout, displayed: model.displayed,
                       hovered: model.hovered == target, pressed: model.pressed == target,
                       selected: model.search?.selected.map(EdgeFanTarget.tool) == target,
                       hasQuery: model.hasQuery, lift: model.lift,
                       drawerWorking: model.status.drawerOpen && IslandState.from(
                           phase: meeting.phase, agentPhase: meeting.agentPhase) != .idle)
    }
}

/// Read per-button values before the SwiftUI boundary. A move between
/// two commands leaves the other buttons and their material unchanged.
/// The model reference is only for dispatching actions.
private struct EdgeFanControl: View {
    let target: EdgeFanTarget
    let model: EdgeFanModel
    let meeting: AppState
    let status: EdgeFanStatus
    let expanded: Bool
    let layout: EdgeFanLayout
    let displayed: EdgeFanLayout
    let hovered: Bool
    let pressed: Bool
    let selected: Bool
    let hasQuery: Bool
    let lift: EdgeToolDrag?
    let drawerWorking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let passive = !status.acceptsTools
        let center = target == .orb
        let side = layout.anchor.side
        let iconFirst = side != .right
        let tool: HoverTool? = { if case .tool(let value) = target { return value }; return nil }()
        let voiceControl = center && status.voice != nil
        // During review the ring reports microphone/work state. It has
        // no action, but must not pick up a disabled button's double fade.
        let indicator = voiceControl && status.hasRequest && !expanded
        let title = voiceControl ? (expanded ? "Close tools" : "Open tools")
            : tool.flatMap { layout.labels[$0]?.title }
        let disabled = tool?.isComingSoon == true || (status.hasRequest && !passive)
            || (tool == .meetingRecord && status.working)
        let active = status.command
        let shortcut = tool.flatMap { layout.labels[$0]?.shortcut }
        let lifted = tool != nil && lift?.source == tool
        let highlighted = !disabled && (lift == nil ? hovered : lifted)
        let closesSearch = center && hasQuery
        let showsClose = center && (closesSearch || status.symbol(highlighted: highlighted) == "xmark")
        let closeOnly = showsClose && status.voice == nil && !drawerWorking
        let down = !disabled && pressed
        let large = highlighted && !center && !reduceMotion
        let rect: CGRect
        if lifted, let lift {
            rect = lift.frame(in: displayed, magnified: large)
        } else {
            rect = voiceControl && !expanded ? layout.input.ring
                : displayed.rect(target, open: expanded || status.showsFullRing, magnified: large)
        }
        let resting = center && !expanded && !status.showsFullRing
        // The meeting's own mark needs the whole light.
        let showLight = resting && status.secondLight == nil
        let unfoldsOrb = center && status.unfoldsOrb
        let size = center ? CGSize(width: EdgeInputLayout.diameter, height: EdgeInputLayout.diameter) : rect.size
        let radius = center ? size.height / 2 : EdgeFanLayout.toolRadius + (large ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        return Button {
            model.activate(target)
        } label: {
            ZStack {
                if center {
                    EdgeRing(requestedMode: resting ? .idle : status.activity ?? .idle, diameter: size.width, meter: meeting.dictationMeter)
                        .allowsHitTesting(false)
                        .modifier(EdgeContentVisibility(hidden: closeOnly))
                    if showsClose {
                        EdgeCloseLabel(showsEscape: false, stacked: true, hovered: highlighted, pressed: down)
                        .accessibilityHidden(true)
                    } else if status.activity == nil || highlighted,
                              let glyph = status.symbol(highlighted: highlighted) {
                        Image(systemName: glyph)
                            .font(.system(size: 14, weight: .semibold))
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: glyph)
                            .accessibilityHidden(true)
                    }
                } else if target == .add {
                    Image(systemName: "plus")
                        .font(.system(size: large ? 16 : 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(highlighted ? 1 : 0.78))
                } else if let tool {
                    HStack(spacing: EdgeShortcutLabel.gap + (large ? 1 : 0)) {
                        if !iconFirst, let shortcut { EdgeShortcutKeys(shortcut: shortcut) }
                        if !iconFirst { Text(title ?? "").monospacedDigit() }
                        Image(systemName: tool.edgeSymbol(mode: status.dropMode))
                            .frame(width: EdgeShortcutLabel.icon)
                        if iconFirst { Text(title ?? "").monospacedDigit() }
                        if iconFirst, let shortcut { EdgeShortcutKeys(shortcut: shortcut) }
                    }
                    .font(.system(size: EdgeShortcutLabel.fontSize + (large ? 1 : 0), weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.86)
                    .padding(.horizontal, EdgeShortcutLabel.inset - 1)
                }
            }
            .frame(width: size.width, height: size.height)
            .foregroundStyle(.white)
            .background {
                if closeOnly {
                    // Fit the chip inside the original 48 pt pointer and drag target.
                    EdgePanelSurface(radius: EdgeFanLayout.closeRadius)
                        .frame(width: EdgeFanLayout.closeSize.width, height: EdgeFanLayout.closeSize.height)
                } else {
                    IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                        nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                        reduceTransparency: reduceTransparency), cornerRadius: radius)
                    if center {
                        shape.fill(.black.opacity(0.93))
                    } else {
                        shape.fill(EdgeControlSurface.tint(opaque: reduceTransparency || lifted))
                    }
                    EdgeControlSurface(radius: radius, highlighted: highlighted, pressed: down, focused: selected)
                }
            }
            .clipShape(shape)
            .overlay {
                if lifted {
                    shape.strokeBorder(.white.opacity(0.58), lineWidth: 1)
                }
                if target == .add && layout.window.maxOffset > 0 {
                    EdgeFanScrollMark(layout: layout)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(EdgeControlButtonStyle(indicator: indicator))
        .focusEffectDisabled(closeOnly)
        .disabled(disabled)
        // The waiting light is a passive indicator. Keep it independent
        // of the disabled button's automatic tint and interaction state.
        .modifier(EdgeLightReveal(horizontal: side.horizontal, state: status.light, second: status.secondLight,
                                  highlighted: highlighted, pressed: down, opaque: reduceTransparency,
                                  progress: resting ? 0 : 1, orb: unfoldsOrb ? 1 : 0, returning: resting))
        .allowsHitTesting(!status.indicatorOnly && !passive && !disabled)
        .accessibilityHidden(status.indicatorOnly || passive || (center && status.hasRequest))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(closesSearch ? "Close search" : target == .add ? "Edit Edge shortcuts"
            : (status.drawerOpen || status.closesTranslation) && center ? "Close " + (active?.edgeTitle(mode: status.dropMode) ?? "tools")
            : title ?? status.restingLabel)
        .accessibilityHint(closesSearch ? "Escape"
            : shortcut.map { "Hotkey " + HotkeySettingRow.spokenKeys($0.contents) } ?? "")
        .overlay {
            if showLight && status.recording && status.recordingPaused {
                EdgeMeetingPauseMark(side: side)
                    .transition(.opacity)
            }
        }
        .accessibilityActions {
            if let tool {
                Button("Set Hotkey") { model.customize(.hotkey(tool)) }
                if layout.window.selection.contains(tool) {
                    Button("Remove from Edge") { model.customize(.remove(tool)) }
                }
                if layout.window.canMove(tool) {
                    let movable = layout.tools.filter(layout.window.canMove)
                    if let index = movable.firstIndex(of: tool) {
                        if index > 0 {
                            Button(layout.singleColumn ? "Move up" : "Move earlier") { model.moveTool(tool, movable[index - 1]) }
                        }
                        if index + 1 < movable.count {
                            Button(layout.singleColumn ? "Move down" : "Move later") { model.moveTool(tool, movable[index + 1]) }
                        }
                    }
                }
            }
            if target == .add {
                if layout.window.offset > 0 { Button("Previous commands") { model.scroll(-1) } }
                if layout.window.offset < layout.window.maxOffset { Button("Next commands") { model.scroll(1) } }
            }
        }
        .opacity(indicator ? 1 : disabled && !resting ? 0.45 : (!passive && status.dimmed && !expanded && !highlighted ? 0.54 : 1))
        .scaleEffect(reduceMotion ? 1 : lifted ? 1.035 : center && down ? 0.96 : 1)
        .shadow(color: .black.opacity(center && !closeOnly ? 0 : lifted ? 0.42 : highlighted ? 0.30 : 0.22),
                radius: lifted ? 10 : highlighted ? 7 : 5, y: lifted ? 4 : 2)
        .position(x: rect.midX, y: layout.size.height - rect.midY)
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: unfoldsOrb)
        .zIndex(lifted ? 2 : 0)
        // Only neighbours slide into place. The lifted card follows the pointer.
        .animation(reduceMotion || lifted || layout.window.filtering ? nil : .easeInOut(duration: 0.16),
                   value: displayed.tools)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: lifted)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: highlighted)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: down)
    }
}

/// The × of a finished answer. The light beside it stays Edge.
// WHY: .project-docs/decisions/2026-12-30-edge-stays-beside-answer.md
private struct EdgeAnswerClose: View {
    @ObservedObject var model: EdgeFanModel

    var body: some View {
        let rect = model.layout.rect(.closeAnswer, open: false)
        let escape = model.status.showsAnswerEscape
        let shape = RoundedRectangle(cornerRadius: EdgeFanLayout.closeRadius, style: .continuous)
        Button { model.activate(.closeAnswer) } label: {
            EdgeCloseLabel(showsEscape: escape, stacked: true, hovered: model.hovered == .closeAnswer,
                           pressed: model.pressed == .closeAnswer)
                .frame(width: rect.width, height: rect.height)
                .background { EdgePanelSurface(radius: EdgeFanLayout.closeRadius) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel("Close answer")
        .accessibilityHint(escape ? "Escape" : "")
        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
    }
}

private struct EdgeControlButtonStyle: PrimitiveButtonStyle {
    let indicator: Bool
    func makeBody(configuration: Configuration) -> some View {
        if indicator { configuration.label }
        else { Button(configuration).buttonStyle(.plain) }
    }
}

/// Keep the travel indicator on the field when results replace the plus.
struct EdgeFanScrollMark: View {
    let layout: EdgeFanLayout
    var inSearch = false
    var ink: Color = .white

    var body: some View {
        let window = layout.window
        let horizontal = layout.anchor.side.horizontal && !inSearch
        let length: CGFloat = horizontal ? 22 : 18
        let thumb = max(5, length * CGFloat(window.tools.count) / CGFloat(window.allTools.count))
        let progress = CGFloat(window.offset) / CGFloat(max(1, window.maxOffset))
        let shift = (progress - 0.5) * (length - thumb)
        return Capsule().fill(ink.opacity(0.17))
            .frame(width: horizontal ? length : 2, height: horizontal ? 2 : length)
            .overlay {
                Capsule().fill(ink.opacity(0.78))
                    .frame(width: horizontal ? thumb : 2, height: horizontal ? 2 : thumb)
                    .offset(x: horizontal ? (layout.mirrored ? -shift : shift) : 0, y: horizontal ? 0 : shift)
            }
            .offset(x: horizontal ? 0 : inSearch ? EdgeFanLayout.searchWidth / 2 - 6 : 14, y: horizontal ? 11 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private extension EnvironmentValues {
    @Entry var foldingOrb = false
}

/// The orb opens perpendicular to the display edge. Compress the actual
/// strands into the light, keeping a single button, meter and timeline.
struct EdgeLightReveal: ViewModifier, Animatable {
    let horizontal: Bool
    let state: EdgeLightState
    var second: EdgeLightState? = nil
    let highlighted: Bool
    let pressed: Bool
    let opaque: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var progress: CGFloat
    var orb: CGFloat
    let returning: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(progress, orb) }
        set { progress = newValue.first; orb = newValue.second }
    }

    func body(content: Content) -> some View {
        let t = min(1, max(0, progress))
        // Interpolate both weights so reversing mid-flight retraces the
        // same shape. Opening tools still draws the original white stroke.
        let mix = t > 0 ? min(1, max(0, orb / t)) : 0
        let diameter = EdgeInputLayout.diameter
        let depth = 1 - mix * (1 - t) * (1 - (EdgeFanLayout.lightWidth + 2) / diameter)
        let length = 1 - mix * (1 - t * t) * (1 - (EdgeFanLayout.lightLength + 2) / diameter)
        let ring = min(1, max(0, (t - 0.88) / 0.06))
        let strands = min(1, t / 0.16)
        let stroke = min(1, (1 - t) / 0.06)
        let line = max(0, 1 - t / 0.30)
        let gather = (1 - line) * mix
        content
            .environment(\.foldingOrb, returning && orb > 0 && t > 0)
            .scaleEffect(x: horizontal ? length : depth, y: horizontal ? depth : length)
            .opacity(ring + (strands - ring) * mix)
            .overlay {
                if t < 1 {
                    light(at: t * (1 - mix))
                        .compositingGroup()
                        .scaleEffect(x: 1 - (horizontal ? 0.58 : 0.3) * gather,
                                     y: 1 - (horizontal ? 0.3 : 0.58) * gather)
                        .blur(radius: 1.8 * gather)
                        .opacity(stroke + (line - stroke) * mix)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
    }

    private func light(at t: CGFloat) -> some View {
        let depth = EdgeFanLayout.lightWidth + (40 - EdgeFanLayout.lightWidth) * t
        let length = EdgeFanLayout.lightLength + (40 - EdgeFanLayout.lightLength) * t
        let width = horizontal ? length : depth
        let height = horizontal ? depth : length
        let rim = 2 + 6 * t
        return ZStack {
            Capsule(style: .circular)
                .fill(Color(white: 0.095).opacity(opaque ? 1 : 0.52 + 0.44 * t))
                .frame(width: width + rim, height: height + rim)
            // Two lights share the strip in halves and close up into one ring.
            let half = 0.5 - EdgeFanLayout.lightGap / 2 * (1 - t) / length
            let round = depth / 2 * (1 - t)
            EdgeLightStroke(state: state, horizontal: horizontal, lineWidth: 2 + 1.25 * t,
                            end: second == nil ? 1 : half, radius: second == nil ? 0 : round)
                .frame(width: width, height: height)
            if let second {
                EdgeLightStroke(state: second, horizontal: horizontal, lineWidth: 2 + 1.25 * t,
                                start: 1 - half, radius: round)
                    .frame(width: width, height: height)
                    .transition(.opacity)
            }
        }
        .opacity(pressed ? 0.72 : 1)
        .brightness(highlighted && !pressed ? 0.15 * (1 - t) : 0)
        .scaleEffect(highlighted && !pressed && !reduceMotion ? 1 + 0.09 * (1 - t) : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: [state, second])
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: [state, second]) { light, pulse in
            // A single breath along the edge announces the change without
            // changing the trigger radius or looping through the meeting.
            let amount = reduceMotion || state == .idle ? 0 : pulse * (1 - t)
            light.scaleEffect(x: 1 + amount * (horizontal ? 0.36 : 0.16),
                              y: 1 + amount * (horizontal ? 0.16 : 0.36))
                .brightness(0.14 * amount)
        } keyframes: { _ in
            CubicKeyframe(1, duration: 0.14)
            CubicKeyframe(0, duration: 0.36)
        }
    }
}

/// The Agent's colors travel along the light while it works.
private struct EdgeLightStroke: View {
    private static let period: TimeInterval = 2.4
    let state: EdgeLightState
    let horizontal: Bool
    let lineWidth: CGFloat
    /// The part of the strip that belongs to this light.
    var start: CGFloat = 0
    var end: CGFloat = 1
    var radius: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.travels && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                stroke(shift: time.truncatingRemainder(dividingBy: Self.period) / Self.period)
            }
        } else {
            stroke(shift: 0)
        }
    }

    private var colors: [Color] {
        switch state {
        case .idle: [Color(red: 0.76, green: 0.88, blue: 1), .white, Color(red: 0.87, green: 0.84, blue: 1)]
        case .waiting: [Color(red: 0.45, green: 0.86, blue: 1), .white, Color(red: 0.69, green: 0.55, blue: 1)]
        case .working:
            travelingColors(Color(red: 0.55, green: 0.36, blue: 1), Color(red: 0.97, green: 0.60, blue: 0.85))
        case .computerUse:
            travelingColors(Color(red: 0.08, green: 0.36, blue: 1), Color(red: 0.29, green: 0.81, blue: 1))
        case .recording: [Color(red: 1, green: 0.39, blue: 0.32), .red, Color(red: 1, green: 0.25, blue: 0.36)]
        case .paused: [.orange, .yellow, .orange]
        }
    }

    private func travelingColors(_ first: Color, _ second: Color) -> [Color] {
        // Two rounds keep a full shift seamless.
        [first, second, first, second, first]
    }

    private func stroke(shift: Double) -> some View {
        // Each light runs its whole gradient inside its own part.
        let from = start + (end - start) * (state.travels ? shift - 1 : 0)
        let to = start + (end - start) * (state.travels ? shift + 1 : 1)
        return Capsule(style: .circular)
            .strokeBorder(LinearGradient(
                colors: colors,
                startPoint: horizontal ? UnitPoint(x: from, y: 0.5) : UnitPoint(x: 0.5, y: from),
                endPoint: horizontal ? UnitPoint(x: to, y: 0.5) : UnitPoint(x: 0.5, y: to)),
                lineWidth: lineWidth)
            .clipShape(EdgeLightPart(horizontal: horizontal, start: start, end: end, radius: radius))
    }
}

/// The inner end of a half is as round as the outer one.
private struct EdgeLightPart: Shape {
    let horizontal: Bool
    var start: CGFloat
    var end: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { .init(.init(start, end), radius) }
        set { start = newValue.first.first; end = newValue.first.second; radius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let part = horizontal
            ? CGRect(x: rect.minX + rect.width * start, y: rect.minY, width: rect.width * (end - start), height: rect.height)
            : CGRect(x: rect.minX, y: rect.minY + rect.height * start, width: rect.width, height: rect.height * (end - start))
        return Path(roundedRect: part, cornerRadius: max(0, min(radius, part.width / 2, part.height / 2)), style: .circular)
    }
}

private struct EdgeContentVisibility: ViewModifier {
    let hidden: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if !hidden { content }
    }
}

/// Keep a single orb alive when a gesture changes state. Audio levels
/// invalidate only its drawing, never the positions of the controls.
private struct EdgeRing: View {
    let requestedMode: VoiceOrbMode
    let diameter: CGFloat
    @ObservedObject var meter: DictationMeter
    @Environment(\.foldingOrb) private var foldingOrb
    @State private var lastActiveMode: VoiceOrbMode?

    // Cancelling resets the status immediately. Finish folding the
    // outgoing strands before switching back to the hidden idle ring.
    private var mode: VoiceOrbMode {
        foldingOrb ? lastActiveMode ?? requestedMode : requestedMode
    }

    var body: some View {
        VoiceOrbView(mode: mode, levels: mode.isVoiceDriven ? meter.levels : [], isDarkBackground: true)
            .frame(width: VoiceOrbView.canvasSize, height: VoiceOrbView.canvasSize)
            .scaleEffect((diameter - (mode.isActive ? 14 : 11)) / VoiceOrbView.orbSize)
            .frame(width: diameter, height: diameter)
            .onChange(of: requestedMode, initial: true) { _, next in
                if next.isActive { lastActiveMode = next }
            }
            // The outer reveal owns this transition. Do not dissolve the
            // idle white ring over the first frames of the active orb.
            .transaction(value: mode.isActive) { transaction in
                guard mode.isActive else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }
}

/// Grow away from the ring. The ticker scrolls in the actual maximum
/// viewport, and its visible clip always ends before the trailing inset.
private struct EdgeVoiceActivity: View {
    @ObservedObject var flow: IslandAgentFlowStore
    let mode: VoiceOrbMode
    let layout: EdgeFanLayout
    @State private var textWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let drop = mode == .dropVoice || mode == .dropProcessing
        let face = drop ? flow.dropFace : IslandAgentFlowStore.DropFace(
            wing: flow.wing, label: flow.activityLabel, provider: flow.recordingProviderBrand)
        let recording = if case .recording = face.wing { true } else { false }
        let input = layout.input
        let trailing: CGFloat = recording ? EdgeInputLayout.textInset : 0
        let viewport = max(0, input.maximumWidth - trailing)
        let measured = recording
            ? IslandAgentWingView.recordingFaceWidth(textWidth: textWidth + 2,
                providerMarkVisible: face.provider != nil, maximum: viewport)
            : IslandAgentWingView.actingMeasuredContentWidth(label: face.label, providerMarkVisible: face.provider != nil)
        let strip = input.strip(width: measured + trailing)
        if (recording && (drop || !flow.liveTranscriptIsEmpty)) || (face.wing == .acting && !face.label.isEmpty) {
            IslandAgentWingView(wing: face.wing, faceWidth: strip.width - trailing, activityLabel: face.label,
                                recordingProviderBrand: face.provider, height: strip.height,
                                onComposingFocusChange: { _ in },
                                recordingViewportWidth: viewport,
                                onRecordingTextWidthChange: { width, text in
                                    guard !text.isEmpty, width.isFinite else { return }
                                    let next = min(viewport, ceil(width))
                                    if next > textWidth { textWidth = next }
                                })
                .frame(width: strip.width - trailing, height: strip.height, alignment: .leading)
                .clipped()
                .padding(.trailing, trailing)
                .environment(\.islandEdgeStyle, true)
                .background { EdgePanelSurface(capsule: true) }
                .clipShape(Capsule())
                .modifier(EdgeSurfaceEntrance(side: layout.anchor.side))
                .position(x: strip.midX, y: layout.size.height - strip.midY)
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: recording)
                .onChange(of: recording) { _, isRecording in
                    if !isRecording { textWidth = 0 }
                }
                .onDisappear { textWidth = 0 }
                .allowsHitTesting(false)
        }
    }
}
