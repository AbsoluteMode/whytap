import AppKit
import Combine
import SwiftUI

struct IslandHoverHitTargetID: Hashable {
    /// `moreTools` (the More rows) and `moreToggle` (the footer chevron) take
    /// clicks together with `tile`: they are on screen with the grid.
    enum Surface: Hashable {
        case tile, result, navigation, update, deliveryFailure, agentAnswer, moreTools, moreToggle, edgeShortcuts
        /// The hover drawer's glass panel itself (never a click target): the
        /// frame a dragged tile must leave to be removed.
        case drawer, hotkeyEditor
    }
    enum UpdateAction: Hashable { case download, skip, install, later }
    enum DisplayAction: Hashable { case hold, extra }
    enum DeliveryFailureAction: Hashable { case retry, dismiss }
    /// Buttons of a question shown over a panel (Monitor's delete question).
    enum ModalAction: Hashable { case cancel, confirm }
    private enum Control: Hashable {
        case pin(HoverTool)
        case hotkey(IslandHoverHotkeyEditor.Action)
        case tool(HoverTool), back(String), update(UpdateAction), display(DisplayAction)
        case deliveryFailure(DeliveryFailureAction), tableDisclosure(UUID), modal(ModalAction)
        case approval(String, Bool)
        case agentControl(UUID)
        case casePin(UUID, IslandCasePin.Action)
        case moreToolsToggle
    }
    let surface: Surface
    private let control: Control
    var updateAction: UpdateAction? { if case .update(let action) = control { return action }; return nil }
    var tool: HoverTool? {
        switch control {
        case .tool(let tool), .pin(let tool): return tool
        default: return nil
        }
    }
    var agentControlID: UUID? { if case .agentControl(let id) = control { return id }; return nil }
    var isPin: Bool { if case .pin = control { return true }; return false }
    init(pin tool: HoverTool) { surface = .moreTools; control = .pin(tool) }
    init(edgePin tool: HoverTool) { surface = .edgeShortcuts; control = .pin(tool) }
    static let finishEdgeSelection = IslandHoverHitTargetID(surface: .edgeShortcuts, control: .back("edgeShortcuts"))

    init(surface: Surface, tool: HoverTool) { self.surface = surface; control = .tool(tool) }
    init(hotkey action: IslandHoverHotkeyEditor.Action, surface: Surface = .tile) {
        self.surface = surface
        control = .hotkey(action)
    }
    var isHotkeyAction: Bool { if case .hotkey = control { return true }; return false }
    init(update action: UpdateAction) { surface = .update; control = .update(action) }
    init(deliveryFailure action: DeliveryFailureAction) { surface = .deliveryFailure; control = .deliveryFailure(action) }
    init(approval request: String, affirmative: Bool) { surface = .agentAnswer; control = .approval(request, affirmative) }
    init(agentControl id: UUID) { surface = .agentAnswer; control = .agentControl(id) }
    init(tableDisclosure id: UUID) { surface = .agentAnswer; control = .tableDisclosure(id) }
    init(back destination: String) { surface = .navigation; control = .back(destination) }
    init(casePin id: UUID, action: IslandCasePin.Action) { surface = .navigation; control = .casePin(id, action) }
    init(display action: DisplayAction) { surface = .navigation; control = .display(action) }
    init(modal action: ModalAction) { surface = .navigation; control = .modal(action) }
    /// The footer chevron that shows and hides the More tools section.
    static let moreToolsToggle = IslandHoverHitTargetID(surface: .moreToggle, control: .moreToolsToggle)
    private init(surface: Surface, control: Control) { self.surface = surface; self.control = control }
    /// While a modal question is shown, only its own buttons take clicks.
    var isModal: Bool { if case .modal = control { return true }; return false }
}

struct IslandHoverHitSnapshot: Equatable {
    let owner: UUID
    let id: IslandHoverHitTargetID
    let context: String
    /// The part that can be hit: clipped to the scroll viewport and region.
    let frame: CGRect
    /// The whole target, also where a scroll view clips it. A lifted tile is
    /// drawn whole, so its picture is measured from this.
    var fullFrame: CGRect? = nil
}

enum IslandHoverHitGeometry {
    static func visibleFrame(target: CGRect, visible: CGRect, region: CGRect) -> CGRect? {
        let clipped = target.intersection(visible).intersection(region)
        return clipped.isNull || clipped.isEmpty ? nil : clipped
    }
}

/// A press belongs to one measured, unchanged control. Leaving it cancels the
/// activation permanently, but its eventual mouse-up is still consumed.
struct IslandHoverPointerTracking {
    private(set) var captured: IslandHoverHitSnapshot?
    private(set) var consumesSequence = false

    /// The corner disc owns the overlap regardless of UUID ordering. Leaving a
    /// pressed face for the disc cancels the press even inside both rectangles.
    private func target(at point: CGPoint, in targets: [IslandHoverHitSnapshot]) -> IslandHoverHitSnapshot? {
        var first: IslandHoverHitSnapshot?
        for target in targets where target.frame.contains(point) {
            if let action = target.id.updateAction {
                guard IslandUpdateGeometry.contains(point, in: target.fullFrame ?? target.frame) else { continue }
                if action == .skip || action == .later { return target }
            }
            if first == nil { first = target }
        }
        return first
    }

    mutating func begin(at point: CGPoint, targets: [IslandHoverHitSnapshot], enabled: Bool) -> Bool {
        captured = nil
        consumesSequence = false
        guard enabled, let target = target(at: point, in: targets) else { return false }
        captured = target
        consumesSequence = true
        return true
    }

    mutating func move(at point: CGPoint, targets: [IslandHoverHitSnapshot], enabled: Bool) {
        guard let captured else { return }
        if !enabled || !captured.frame.contains(point) || !targets.contains(captured)
            || (captured.id.surface == .update && target(at: point, in: targets) != captured) {
            self.captured = nil
        }
    }

    mutating func end(at point: CGPoint, targets: [IslandHoverHitSnapshot], enabled: Bool) -> UUID? {
        move(at: point, targets: targets, enabled: enabled)
        let owner = captured?.owner
        captured = nil
        consumesSequence = false
        return owner
    }

    mutating func cancel() { captured = nil }
    mutating func discardSequence() { captured = nil; consumesSequence = false }
}

/// A tool lifted by pressing and dragging it in the island's tool grid. The grid's cells
/// stay where they were when the tool was lifted; only which tool sits in
/// which cell changes. The pointer over a cell puts the lifted tool in that
/// cell, so a tile sliding under the pointer never sends it back.
// WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
struct IslandHoverReorder: Equatable {
    let tool: HoverTool
    /// The order before the lift, for Escape.
    let original: [HoverTool]
    /// Cell frames in window coordinates by slot index, measured at the lift.
    let cells: [Int: CGRect]
    /// The drawer's frame in window coordinates at the lift (search band,
    /// grid, footer and More). A tile whose picture has left it entirely is
    /// taken out of the island on release.
    var panel: CGRect? = nil
    /// The lifted tile's frame at the lift and the point it was pressed at,
    /// both in window coordinates: the picture follows the pointer from there.
    var tile: CGRect? = nil
    var lift: CGPoint? = nil
    /// The highest point the pointer can reach (the screen's top), in window
    /// coordinates. Nil when unknown: the picture then follows the pointer
    /// exactly.
    var ceiling: CGFloat? = nil

    /// The area a tile must leave when the drawer's frame is unknown: the
    /// grid and this much around it.
    static let releaseMargin: CGFloat = 24

    /// The slot under the pointer, or nil outside the grid (the tool stays).
    func slot(at point: CGPoint) -> Int? {
        cells.filter { $0.value.contains(point) }.keys.min()
    }

    /// The lifted tile's picture with the pointer at `point`, as drawn while
    /// lifted (`liftedScale`, around its centre).
    func tileFrame(at point: CGPoint, scale: CGFloat = IslandHoverReorderMotionCurve.liftedScale) -> CGRect? {
        guard let tile, let lift, !tile.isNull, !tile.isEmpty else { return nil }
        let grow = scale - 1
        return tile.insetBy(dx: -tile.width * grow / 2, dy: -tile.height * grow / 2)
            .offsetBy(dx: point.x - lift.x, dy: point.y - lift.y)
    }

    /// The area the tile's picture must leave to be thrown out.
    private var removalArea: CGRect? {
        if let panel, !panel.isNull, !panel.isEmpty { return panel }
        let grid = cells.values.reduce(CGRect.null) { $0.union($1) }
        return grid.isNull ? nil : grid.insetBy(dx: -Self.releaseMargin, dy: -Self.releaseMargin)
    }

    /// Where the picture is drawn for the pointer at `point`. Below the
    /// drawer's top it follows the pointer exactly. Above it, toward the
    /// notch, the picture rises a little faster than the pointer when the
    /// screen's top would otherwise stop the pointer before the whole picture
    /// has left the drawer (a tile grabbed near its top edge): with the
    /// pointer at the top the picture is just past the drawer, so upward
    /// removal is reachable wherever the tile was grabbed. Removal is always
    /// judged on this drawn picture.
    // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
    func pictureAnchor(for point: CGPoint) -> CGPoint {
        guard let ceiling, let area = removalArea, let tile, let lift, !tile.isNull, !tile.isEmpty
        else { return point }
        let top = area.maxY
        guard point.y > top, ceiling > top else { return point }
        let half = tile.height * IslandHoverReorderMotionCurve.liftedScale / 2
        let bottomAtCeiling = tile.midY - half + (ceiling - lift.y)
        let shortfall = top - bottomAtCeiling
        guard shortfall > 0 else { return point }
        let progress = min(1, (point.y - top) / (ceiling - top))
        return CGPoint(x: point.x, y: point.y + shortfall * progress)
    }

    /// The tile's picture is entirely outside the hover: letting go here
    /// throws the tool out of the island. Any part of it still over the
    /// drawer (search, grid, footer, More) keeps it, so a release there is a
    /// reorder or, outside the grid, a cancel. Touching the edge is outside.
    /// Every side counts: below, beside, and above toward the notch.
    // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
    ///
    /// `outside` is whether the tile already shows the remove cue: it is then
    /// drawn smaller (`outsideScale`), and only that smaller picture touching
    /// the drawer again brings it back, so the cue does not flip at a boundary
    /// the visible tile never reached.
    func removesRelease(at point: CGPoint, outside: Bool = false) -> Bool {
        guard let area = removalArea else { return false }
        let scale = outside ? IslandHoverReorderMotionCurve.outsideScale : IslandHoverReorderMotionCurve.liftedScale
        guard let picture = tileFrame(at: pictureAnchor(for: point), scale: scale) else { return !area.contains(point) }
        let overlap = area.intersection(picture)
        return overlap.isNull || overlap.width <= 0 || overlap.height <= 0
    }

    /// The order to put back on cancel, or nil when the layout changed from
    /// elsewhere (Settings Sync, Settings) and the lift no longer describes it.
    func restoredOrder(current: [HoverTool]) -> [HoverTool]? {
        Set(current) == Set(original) && current.count == original.count ? original : nil
    }

    /// Settings is always last and cannot be lifted; a tool that is not in
    /// the island has no cell to leave.
    static func canLift(_ tool: HoverTool?, slots: [HoverTool]) -> Bool {
        guard let tool, tool != .settings, !tool.isComingSoon else { return false }
        return slots.contains(tool)
    }
}

/// Where the lifted tile is drawn: the pointer's travel since the lift, in
/// SwiftUI orientation (y down). Kept apart from the bridge so a pointer move
/// redraws only the floating tile, never the whole island.
// WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
@MainActor
final class IslandHoverReorderMotion: ObservableObject {
    @Published private(set) var translation: CGSize = .zero

    func follow(from lift: CGPoint, to point: CGPoint) {
        // Window coordinates grow upward; SwiftUI's grow downward.
        let next = CGSize(width: point.x - lift.x, height: lift.y - point.y)
        if next != translation { translation = next }
    }

    /// The tile is entirely outside the hover: letting go removes the tool.
    @Published private(set) var outside = false

    func setOutside(_ value: Bool) {
        guard outside != value else { return }
        withAnimation(IslandHoverHitBridge.reducesMotion ? nil : IslandHoverReorderMotionCurve.removeHint) {
            outside = value
        }
    }

    func reset() {
        if translation != .zero { translation = .zero }
        if outside { outside = false }
    }
}

/// The reporters are geometry sources, never mouse catchers. Dispatch remains
/// at NSWindow.sendEvent, the layer that receives first mouse in this overlay.
@MainActor
final class IslandHoverHitBridge: ObservableObject {
    /// The lifted tile's pointer travel; observed only by the floating tile.
    let motion = IslandHoverReorderMotion()
    /// Where the button went down; the lifted tile keeps the same offset from
    /// the pointer it had there.
    private var pressPoint: CGPoint?
    private var liftPoint: CGPoint?
    @Published private(set) var pressedID: IslandHoverHitTargetID?
    // Isolate mouse movement from the rest of the observed island.
    let updateHover = CurrentValueSubject<IslandHoverHitTargetID.UpdateAction?, Never>(nil)
    func setUpdateHover(_ action: IslandHoverHitTargetID.UpdateAction?) {
        if updateHover.value != action { updateHover.send(action) }
    }
    /// The answer whose × the pointer is on, or on its way to. The × stands
    /// outside the card, so a hover region alone would drop it in between.
    let answerClose = CurrentValueSubject<UUID?, Never>(nil)
    func clearAnswerClose() {
        if answerClose.value != nil { answerClose.send(nil) }
    }

    /// Keep an already revealed × while the pointer is beside its card.
    /// Returns the button's frame only when the pointer is on the button.
    func routeAnswerClose(at point: CGPoint, in window: NSWindow) -> CGRect? {
        let targets = snapshots(in: window, allowsHover: false, allowsAnswer: true)
            .filter { $0.id.agentControlID != nil }
        // Two short answers stand close together. The button under the pointer
        // wins over the way to its neighbour.
        let button = targets.first { AnswerCloseGeometry.contains(point, in: $0.frame) }
        let target = button ?? targets.first { AnswerCloseGeometry.approach(to: $0.frame).contains(point) }
        if answerClose.value != target?.id.agentControlID { answerClose.send(target?.id.agentControlID) }
        return button?.frame
    }

    /// Where the reorder is, with the lift it belongs to. The island observes
    /// this, not the tool alone: a release and a new lift of the same tile in
    /// one display pass still change the generation, so the new lift gets its
    /// own picture.
    struct ReorderPhase: Equatable {
        /// `removed`: let go outside the hover; the tile vanishes in place.
        enum State: Equatable { case idle, lifted, settling, removed }
        var state: State = .idle
        var tool: HoverTool?
        var generation = 0
    }
    @Published private(set) var reorderPhase = ReorderPhase()
    /// The tool lifted by a press and drag, while it is being moved.
    var reorderingTool: HoverTool? { reorderPhase.state == .lifted ? reorderPhase.tool : nil }
    var isReordering: Bool { reorderingTool != nil }
    /// The tool flying into its cell after a release or cancel, until the
    /// island reports the landing done (`didSettle`) or a fallback ends it.
    var settlingTool: HoverTool? {
        reorderPhase.state == .settling || reorderPhase.state == .removed ? reorderPhase.tool : nil
    }
    /// Counts lifts, so an older landing never ends a newer one.
    var reorderGeneration: Int { reorderPhase.generation }
    /// The drawer stays open through the drag and its landing, while a
    /// tool's context menu is open, and after the island's tools changed
    /// until the person clicks outside or comes back and leaves again.
    var holdsDrawer: Bool { reorderingTool != nil || settlingTool != nil || showsToolMenu || hotkeyEditor != nil || editHold.holdsDrawer }
    /// A tool's context menu (Remove from Hover / Add to Hover) is open.
    @Published private(set) var showsToolMenu = false
    // WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md
    @Published private(set) var editHold = IslandHoverEditHold()
    /// Only the drawer observes this value. Crossing a tile must not
    /// invalidate the entire island or publish mouse movement per frame.
    @Observable fileprivate final class ToolPointer {
        var target: IslandHoverHitTargetID?
    }
    private let toolPointer = ToolPointer()
    var hoveredTile: HoverTool? {
        toolPointer.target?.surface == .tile ? toolPointer.target?.tool : nil
    }
    var hoveredMoreControl: IslandHoverHitTargetID? {
        get { toolPointer.target?.surface == .moreTools ? toolPointer.target : nil }
        set {
            if let target = newValue {
                guard target.surface == .moreTools, enabled, activeSurface == .tile,
                      moreToolsExpanded, !showsToolMenu, hotkeyEditor == nil, !isReordering else { return }
                toolPointer.target = target
            } else if hoveredMoreControl != nil {
                clearTileHover()
            }
        }
    }

    func clearTileHover() {
        if toolPointer.target != nil { toolPointer.target = nil }
    }

    private var moreToolsExpanded = false
    func setMoreToolsExpanded(_ expanded: Bool) {
        moreToolsExpanded = expanded
        if !expanded {
            hoveredMoreControl = nil
            if pendingHotkey?.surface == .moreTools { pendingHotkey = nil }
            if hotkeyEditor?.surface == .moreTools { hotkeyEditor?.cancel() }
        }
    }

    /// An exit can arrive after the next tile's enter during a fast sweep.
    func noteTileHover(_ tool: HoverTool, inside: Bool) {
        if inside {
            guard enabled, activeSurface == .tile, !showsToolMenu, hotkeyEditor == nil,
                  !isReordering, !tool.isComingSoon else { return }
            if hoveredTile != tool { toolPointer.target = .init(surface: .tile, tool: tool) }
        } else if hoveredTile == tool {
            clearTileHover()
        }
    }

    /// The last hover signal: the pointer over the island or its drawer.
    private(set) var pointerInside = false
    /// The floating tile's picture and place, drawn above the drawer's clip.
    let stage = IslandHoverReorderStage()
    /// The tile pressed at mouse-down that may still become a drag, kept
    /// even after a small move crosses its edge and cancels the click.
    private var dragCandidate: IslandHoverHitSnapshot?
    /// The layout the island shows. Dragging a tile moves tools here,
    /// the same store Settings -> Features -> Hover shows.
    weak var layoutStore: HoverLayoutStore?
    weak var hotkeys: HotkeyPreferences?
    @Published private(set) var hotkeyEditor: IslandHoverHotkeyEditor?
    @Published private(set) var hotkeyNotice: String?
    private var pendingHotkey: IslandHoverHitTargetID?
    var requestHotkeyFocus: ((Bool) -> Bool)?
    var monitorsHotkeyEvents = true
    /// How far the pointer moves with the button down before a tile lifts.
    /// Less is a click; this much says the person wants to drag (REV 3).
    static let dragThreshold: CGFloat = 4
    private var reorder: IslandHoverReorder?
    /// The lifted tile's frame as measured at the lift (for tests).
    var liftedTileFrame: CGRect? { reorder?.tile }
    /// Watches the layout while a tool is lifted: a change the drag did not
    /// make (Settings Sync, Settings, the MCP tool) ends the drag as it is.
    private var layoutWatch: AnyCancellable?
    private var writingLayout = false
    private weak var pressWindow: NSWindow?
    private var tracking = IslandHoverPointerTracking()
    private var targets: [UUID: WeakTarget] = [:]
    private var regions: [IslandHoverHitTargetID.Surface: WeakRegion] = [:]
    private var enabled = false
    /// Whether the open drawer takes clicks (for tests).
    var dispatchEnabled: Bool { enabled }
    var edgePickerOwnsFocus: Bool { enabled && activeSurface == .edgeShortcuts }
    private var activeSurface: IslandHoverHitTargetID.Surface = .tile
    @Published private(set) var context = ""

    private struct WeakTarget { weak var view: IslandHoverHitTargetView? }
    private struct WeakRegion { weak var view: IslandHoverHitRegionView? }
    private struct WeakModal { weak var view: IslandHoverHitModalView? }
    private var modals: [ObjectIdentifier: WeakModal] = [:]

    let todoDrag = TodoTitleDrag()
    private(set) var blocksPillAfterTodoDrag = false

    func dismissForTodoDetach() {
        blocksPillAfterTodoDrag = todoDrag.active
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            editHold.release()
            dismissals.send()
        }
    }

    // The drawer can disappear under the cursor. Only a fresh pill entry
    // after mouse-up should expand it, even when released on the pill.
    func updateTodoDragExit(insidePill: Bool) {
        if !insidePill && !todoDrag.active { blocksPillAfterTodoDrag = false }
    }

    var consumesPointerSequence: Bool { tracking.consumesSequence || todoDrag.active }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        // The drawer closed: nothing is left to hold open.
        if !enabled, !showsToolMenu { editHold.release() }
        if !enabled, tracking.captured?.id.surface != .agentAnswer { cancelPress() }
        // The drawer closed for another reason (an agent, a meeting): the
        // order reached so far is already saved.
        if !enabled {
            clearTileHover()
            pendingHotkey = nil
            requestedEdgeHotkey = nil
            hotkeyNotice = nil
            hotkeyEditor?.cancel()
            finishReorder()
        }
    }

    func cancelPress() {
        todoDrag.cancelPending()
        tracking.cancel()
        dragCandidate = nil
        pressedID = nil
    }
    func cancelPress(for surface: IslandHoverHitTargetID.Surface) {
        if tracking.captured?.id.surface == surface { cancelPress() }
    }

    func discardSequence() {
        todoDrag.finish()
        tracking.discardSequence()
        dragCandidate = nil
        pressedID = nil
        finishReorder()
    }

    // MARK: - Pin / unpin from the drawer
    // WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md

    /// Takes a tool out of the island; neighbours slide into its place.
    @discardableResult
    func unpin(_ tool: HoverTool) -> Bool {
        guard reorder == nil, let store = layoutStore else { return false }
        return editLayout { store.unpin(tool) }
    }

    /// Adds a tool from More at the end of the island, before Settings.
    @discardableResult
    func pin(_ tool: HoverTool) -> Bool {
        guard reorder == nil, let store = layoutStore else { return false }
        return editLayout { store.pin(tool) }
    }

    /// One transaction for everything an add or remove changes: the layout,
    /// the edit hold and the released press. A second change in another
    /// transaction right after the animated one makes SwiftUI flush the
    /// first synchronously, inside the click, before the tile can move
    /// (6-13 ms measured per click; 0.2 ms in one transaction).
    // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
    private func editLayout(_ change: () -> Bool) -> Bool {
        var changed = false
        withAnimation(Self.reorderAnimation) {
            changed = change()
            if changed {
                var next = editHold
                next.edited(pointerInside: pointerInside)
                if next != editHold { editHold = next }
                if pressedID != nil { pressedID = nil }
            }
        }
        return changed
    }

    /// The tool a right-click or Control-click at `point` is about: a tile
    /// or a More row. Nothing while a tool is lifted.
    func contextMenuTarget(at point: CGPoint, in window: NSWindow, allowed: Bool) -> IslandHoverHitTargetID? {
        guard reorder == nil, hotkeyEditor == nil, allowed else { return nil }
        // A tool whose own action is off (Calendar shown as Soon) can still be
        // removed: the menu is about its place in Hover, not about opening it.
        return snapshots(in: window, allowsHover: true, allowsAnswer: false, includesInactive: true)
            .first { ($0.id.surface == .tile || $0.id.surface == .moreTools) && $0.frame.contains(point) }?.id
    }

    /// The menu takes the pointer to another window; the drawer must not
    /// read that as the pointer leaving.
    func toolMenuWillOpen() {
        cancelPress()
        clearTileHover()
        showsToolMenu = true
        editHold.edited(pointerInside: pointerInside)
    }

    /// Whatever the menu did, the pointer has not come back yet.
    func toolMenuDidClose() {
        showsToolMenu = false
        editHold.edited(pointerInside: pointerInside)
        if let target = pendingHotkey, let tool = target.tool {
            pendingHotkey = nil
            editHotkey(for: tool, in: target.surface)
        }
    }

    /// NSMenu still owns keyboard tracking when its action runs. Wait for
    /// popUpContextMenu to return before asking the island to become key.
    @discardableResult
    func editHotkey(for tool: HoverTool, in surface: IslandHoverHitTargetID.Surface = .tile) -> Bool {
        let owner: IslandHoverHitTargetID.Surface = surface == .edgeShortcuts ? .edgeShortcuts : .tile
        guard enabled, activeSurface == owner, let layoutStore, reorder == nil,
              hotkeyEditor == nil, let hotkeys else { return false }
        // Recheck after the menu closes. An external layout edit can move a
        // tool between the two grids while the menu still owns the pointer.
        switch surface {
        case .tile: guard layoutStore.slots.contains(tool) else { return false }
        case .edgeShortcuts: guard !tool.isComingSoon else { return false }
        case .moreTools:
            guard moreToolsExpanded, !tool.isComingSoon, layoutStore.unpinnedTools.contains(tool) else { return false }
        default: return false
        }
        if showsToolMenu {
            pendingHotkey = .init(surface: surface, tool: tool)
            return true
        }
        cancelPress()
        hotkeyNotice = nil
        guard !AppState.shared.hotkeyRecordingActive, AppState.shared.phase != .recording else {
            hotkeyNotice = "Finish recording before setting a hotkey."
            return false
        }
        guard requestHotkeyFocus?(true) == true else {
            let command = surface == .moreTools ? "Bind Hotkey" : "Set Hotkey"
            hotkeyNotice = "Couldn’t focus the keyboard. Try \(command) again."
            return false
        }
        // Edge opens this picker explicitly. A separate pointer hold would
        // keep the drawer alive after the user saves and clicks Done.
        if surface != .edgeShortcuts { editHold.edited(pointerInside: pointerInside) }
        let editor = IslandHoverHotkeyEditor(tool: tool, surface: surface, preferences: hotkeys) { [weak self] in
            guard let self else { return }
            self.cancelPress()
            self.hotkeyEditor = nil
            if hotkeys.unavailableToolShortcuts.contains(tool) {
                self.hotkeyNotice = "Shortcut unavailable. Check Settings → Hotkeys."
            }
            _ = self.requestHotkeyFocus?(false)
        }
        clearTileHover()
        hotkeyEditor = editor
        editor.start(monitorsEvents: monitorsHotkeyEvents)
        return true
    }

    func clearHotkeyNotice() { hotkeyNotice = nil }

    /// The pointer is (or is not) over the island and its drawer.
    func notePointer(inside: Bool) {
        pointerInside = inside
        if !inside { clearTileHover() }
        guard hotkeyEditor == nil else { return }
        var next = editHold
        next.pointer(inside: inside)
        if next != editHold { editHold = next }
    }

    /// A click outside the drawer or Escape after an edit: end the hold and
    /// ask the island to close the drawer through its explicit dismissal,
    /// even with the pointer still over the pill or the drawer.
    func dismissAfterEdit() {
        // Escape during a drag only cancels that drag (`escapeBelongsToDrag`).
        guard !showsToolMenu, !isReordering, editHold.holdsDrawer else { return }
        hotkeyEditor?.cancel()
        editHold.release()
        dismissals.send()
    }

    /// Fires when the drawer must close now (`IslandView.dismissHoverMenu`).
    let dismissals = PassthroughSubject<Void, Never>()
    let edgeActions = PassthroughSubject<EdgeFanTarget, Never>()
    var requestedEdgeHotkey: HoverTool?
    weak var edgeHistoryKeys: HistoryHoverKeyMonitor?

    func escapeBelongsToHistory(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == HistoryKeyDecision.escapeKeyCode
            && edgeHistoryKeys?.selectedCards().isEmpty == false
    }

    // MARK: - Press-and-drag reorder

    /// The pressed tile moved far enough to be dragged rather than clicked.
    private func startsDrag(at point: CGPoint) -> Bool {
        guard let pressPoint, dragCandidate != nil else { return false }
        return hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= Self.dragThreshold
    }

    /// Lifts the tile pressed since mouse-down, once the pointer moved
    /// `dragThreshold`; returns false when the press was released, left its
    /// tile or is not a tool that can move. From here on the press never
    /// activates the tool.
    /// The candidate is re-checked against the live, allowed targets: a
    /// window that stopped allowing hover dispatch, or a tile that changed,
    /// never lifts.
    @discardableResult
    func liftPressedTool(allowed: Bool = true) -> Bool {
        guard reorder == nil, allowed, let candidate = dragCandidate,
              let store = layoutStore, IslandHoverReorder.canLift(candidate.id.tool, slots: store.slots),
              let tool = candidate.id.tool, let window = pressWindow else { return false }
        let live = snapshots(in: window, allowsHover: allowed, allowsAnswer: false)
        guard live.contains(where: { $0.owner == candidate.owner && $0.id == candidate.id
            && $0.context == candidate.context }) else { return false }
        var cells: [Int: CGRect] = [:]
        for tile in live where tile.id.surface == .tile && tile.context == candidate.context {
            if let placed = tile.id.tool, let index = store.slots.firstIndex(of: placed) { cells[index] = tile.frame }
        }
        // The screen's top in window coordinates: the pointer stops there.
        let screenTop = (window.screen?.frame.maxY ?? window.frame.maxY) - window.frame.minY
        reorder = IslandHoverReorder(tool: tool, original: store.slots, cells: cells, panel: drawerFrame(in: window),
                                     tile: candidate.fullFrame ?? candidate.frame, lift: pressPoint,
                                     ceiling: screenTop)
        liftPoint = pressPoint
        motion.reset()
        startEscapeWatch()
        // Settings Sync, Settings or the MCP tool changed the layout: keep
        // theirs. A sync reload counts even when it equals the preview.
        let ended: () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.writingLayout else { return }
                self.finishReorder(save: false)
            }
        }
        layoutWatch = store.$slots.dropFirst().map { _ in () }
            .merge(with: store.externalReloads)
            .sink { ended() }
        tracking.cancel()
        dragCandidate = nil
        pressedID = nil
        clearTileHover()
        reorderPhase = ReorderPhase(state: .lifted, tool: tool, generation: reorderPhase.generation + 1)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        return true
    }

    /// The drawer's glass panel in window coordinates, reported by the glass
    /// backdrop itself (`islandHoverGlassSurface(reportingDrawerTo:)`).
    // WHY: .project-docs/decisions/2026-11-28-hover-drag-out-whole-tile.md
    func drawerFrame(in window: NSWindow) -> CGRect? { regionFrame(.drawer, in: window) }

    /// A live control's hit frame in window coordinates (what a press and a
    /// lift measure).
    func targetFrame(_ id: IslandHoverHitTargetID, in window: NSWindow) -> CGRect? {
        snapshots(in: window, allowsHover: true, allowsAnswer: id.surface == .agentAnswer).first { $0.id == id }?.frame
    }

    /// A registered region's frame in window coordinates, limited to what is
    /// visible. `visibleRect` alone is not: since macOS 14 views do not clip
    /// to their bounds by default, and a region's visible rect came back as
    /// the whole island window (700 x 520 around a 310 x 311 drawer).
    func regionFrame(_ surface: IslandHoverHitTargetID.Surface, in window: NSWindow) -> CGRect? {
        guard let region = regions[surface]?.view, region.window === window,
              !region.isHiddenOrHasHiddenAncestor else { return nil }
        let visible = region.bounds.intersection(region.visibleRect)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        return region.convert(visible, to: nil)
    }

    /// The lifted tool takes the place of the cell under the pointer at once.
    /// Once the tile's picture is entirely outside the hover it shows that
    /// letting go removes it; any part back over the drawer clears that.
    func moveLiftedTool(to point: CGPoint) {
        guard let reorder else { return }
        if let liftPoint { motion.follow(from: liftPoint, to: reorder.pictureAnchor(for: point)) }
        let outside = reorder.removesRelease(at: point, outside: motion.outside)
        if outside != motion.outside {
            motion.setOutside(outside)
            dragEffects.cursor(outside)
        }
        guard !outside else { return }
        guard let store = layoutStore, let slot = reorder.slot(at: point),
              let current = store.slots.firstIndex(of: reorder.tool), current != slot else { return }
        writeLayout { _ = store.placeTool(reorder.tool, at: slot, persist: false) }
    }

    /// Releasing keeps the order the island shows and saves it once. The
    /// tile then lands; the drawer stays until it has.
    func finishReorder(save: Bool = true) {
        layoutWatch = nil
        stopEscapeWatch()
        guard let reorder else { return }
        if motion.outside { motion.setOutside(false); dragEffects.cursor(false) }
        if save, let store = layoutStore, store.slots != reorder.original { store.saveLayout() }
        self.reorder = nil
        liftPoint = nil
        reorderPhase = ReorderPhase(state: .settling, tool: reorder.tool, generation: reorderPhase.generation)
        // If the island never reports the landing (it closed), let go anyway.
        scheduleSettleFallback(reorderGeneration)
    }

    /// Let go outside the hover: the tool leaves the island where it was
    /// dropped, with a poof, and its neighbours close the gap. The drawer
    /// stays (the edit hold) until a click outside or the pointer's return.
    // WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md
    func removeLiftedTool(at point: CGPoint, in window: NSWindow?) {
        guard let reorder else { return }
        layoutWatch = nil
        stopEscapeWatch()
        self.reorder = nil
        liftPoint = nil
        motion.setOutside(false)
        dragEffects.cursor(false)
        let generation = reorderGeneration
        var removed = false
        if let store = layoutStore {
            writeLayout { removed = store.unpin(reorder.tool) }
        }
        guard removed else {
            // Settings Sync took it out meanwhile: nothing left to remove.
            reorderPhase = ReorderPhase(state: .settling, tool: reorder.tool, generation: generation)
            scheduleSettleFallback(generation)
            return
        }
        // Let go outside the hover: the pointer is out, so its return and
        // next leave (or a click outside) close the drawer.
        pointerInside = false
        editHold.edited(pointerInside: false)
        reorderPhase = ReorderPhase(state: .removed, tool: reorder.tool, generation: generation)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        if !Self.reducesMotion, let window {
            let screen = window.convertPoint(toScreen: point)
            dragEffects.poof(screen)
        }
        scheduleSettleFallback(generation)
    }

    private func scheduleSettleFallback(_ generation: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            self?.didSettle(generation: generation)
        }
    }

    static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// What a drag shows outside SwiftUI: the cursor and the system poof.
    /// Tests replace them; the poof is a window of its own.
    struct DragEffects {
        var cursor: (_ removing: Bool) -> Void
        var poof: (_ screenPoint: CGPoint) -> Void

        static let live = DragEffects(
            cursor: { removing in (removing ? NSCursor.disappearingItem : NSCursor.arrow).set() },
            poof: { point in NSAnimationEffect.poof.show(centeredAt: point, size: .zero) }
        )
        static let silent = DragEffects(cursor: { _ in }, poof: { _ in })
    }

    var dragEffects = DragEffects.live

    // Escape cancels a drag. The island is not key while the pointer drags,
    // so the key is watched for the drag's duration only and never consumed.
    private var escapeMonitors: [Any] = []

    private func startEscapeWatch() {
        stopEscapeWatch()
        let handler: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.handleDragKey(event) }
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { handler($0); return $0 }) {
            escapeMonitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler) {
            escapeMonitors.append(global)
        }
    }

    /// The Escape that cancelled the last drag. The edit-dismiss observer can
    /// see the same key before or after the drag's monitor does.
    private var lastDragEscape: TimeInterval?
    /// That Escape may still be held: its auto-repeats belong to the drag
    /// too, until a new press (not a repeat) arrives.
    private var dragEscapeHeld = false

    /// Escape while a tool is lifted belongs to the drag alone: it puts the
    /// tools back and never also closes a drawer held by an earlier edit.
    func handleDragKey(_ event: NSEvent) {
        guard event.type == .keyDown, event.keyCode == 53, isReordering else { return }
        lastDragEscape = event.timestamp
        dragEscapeHeld = true
        cancelReorder()
    }

    /// True for an Escape the drag owns, whether the drag's monitor has
    /// already handled it or not, including auto-repeats of the same held
    /// key; other observers must leave it alone. A new press is not the
    /// drag's once no tile is lifted.
    func escapeBelongsToDrag(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53 else { return false }
        if isReordering || event.timestamp == lastDragEscape { return true }
        if event.isARepeat { return dragEscapeHeld }
        dragEscapeHeld = false
        return false
    }

    private func stopEscapeWatch() {
        escapeMonitors.forEach(NSEvent.removeMonitor)
        escapeMonitors = []
    }

    /// The island finished landing the tile of `generation`.
    func didSettle(generation: Int) {
        // The picture of that lift goes too (a newer lift keeps its own).
        stage.clear(generation: generation)
        guard generation == reorderGeneration, reorder == nil,
              reorderPhase.state == .settling || reorderPhase.state == .removed else { return }
        reorderPhase = ReorderPhase(state: .idle, tool: nil, generation: generation)
    }

    /// Puts every tool back where it was before the lift (a release outside
    /// the tools, or Escape when the island already has keyboard focus).
    func cancelReorder() {
        guard let reorder else { return }
        // The saved layout was never touched during the drag: restore the
        // screen only, so a cancel writes nothing.
        if let store = layoutStore, let order = reorder.restoredOrder(current: store.slots), store.slots != order {
            writeLayout { store.replaceEditableSlots(with: order, persist: false) }
        }
        finishReorder(save: false)
        tracking.discardSequence()
    }

    private func writeLayout(_ change: () -> Void) {
        writingLayout = true
        defer { writingLayout = false }
        withAnimation(Self.reorderAnimation) { change() }
    }

    /// Neighbours make way with a soft, fully damped-out spring.
    static var reorderAnimation: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : .spring(response: 0.32, dampingFraction: 0.86)
    }

    func setSurface(_ surface: IslandHoverHitTargetID.Surface) {
        if activeSurface != surface { clearTileHover() }
        activeSurface = surface
        if let editor = hotkeyEditor, surface != (editor.surface == .moreTools ? .tile : editor.surface) {
            editor.cancel()
        }
        cancelPress()
    }

    func setContext(_ context: String) {
        self.context = context
        cancelPress()
    }

    fileprivate func register(_ view: IslandHoverHitTargetView) {
        if let captured = tracking.captured, captured.owner == view.owner,
           (captured.id != view.targetID || captured.context != view.targetContext) {
            cancelPress()
        }
        targets[view.owner] = WeakTarget(view: view)
    }

    fileprivate func unregister(_ view: IslandHoverHitTargetView) {
        targets.removeValue(forKey: view.owner)
        if tracking.captured?.owner == view.owner { cancelPress() }
    }

    fileprivate func registerRegion(_ view: IslandHoverHitRegionView) {
        regions[view.surface] = WeakRegion(view: view)
    }

    fileprivate func unregisterRegion(_ view: IslandHoverHitRegionView) {
        if regions[view.surface]?.view === view {
            regions.removeValue(forKey: view.surface)
            if tracking.captured?.id.surface == view.surface { cancelPress() }
        }
    }

    fileprivate func registerModal(_ view: IslandHoverHitModalView) {
        modals[ObjectIdentifier(view)] = WeakModal(view: view)
        cancelPress()
    }

    fileprivate func unregisterModal(_ view: IslandHoverHitModalView) {
        modals[ObjectIdentifier(view)] = nil
    }

    /// Compute frames at event time, including scroll clipping. A search row
    /// must also intersect its measured viewport, never the search/footer.
    /// While a modal question is shown in this window, targets under it
    /// (Back, tiles) are left out and only the question's buttons remain.
    /// `includesInactive`: also targets whose primary action is disabled;
    /// only the context menu asks for them, clicks never reach them.
    private func snapshots(in window: NSWindow, allowsHover: Bool, allowsAnswer: Bool,
                           compact: IslandHoverHitTargetID.Surface? = nil, includesInactive: Bool = false) -> [IslandHoverHitSnapshot] {
        targets = targets.filter { $0.value.view != nil }
        modals = modals.filter { $0.value.view != nil }
        let modalShown = modals.values.contains { entry in
            guard let view = entry.view else { return false }
            return view.window === window && !view.isHiddenOrHasHiddenAncestor
        }
        return targets.values.compactMap { entry in
            guard let view = entry.view,
                  view.activates || includesInactive,
                  !modalShown || view.targetID.isModal,
                  accepts(view, allowsHover: allowsHover, allowsAnswer: allowsAnswer, compact: compact),
                  view.window === window, !view.isHiddenOrHasHiddenAncestor,
                  let region = regions[view.targetID.surface]?.view, region.surface == view.targetID.surface,
                  region.window === window,
                  !region.isHiddenOrHasHiddenAncestor else { return nil }
            let targetFrame = view.convert(view.bounds, to: nil)
            let visibleFrame = view.convert(view.visibleRect, to: nil)
            let regionFrame = region.convert(region.visibleRect, to: nil)
            guard let clipped = IslandHoverHitGeometry.visibleFrame(
                target: targetFrame, visible: visibleFrame, region: regionFrame
            ) else { return nil }
            return IslandHoverHitSnapshot(owner: view.owner, id: view.targetID,
                                          context: view.targetContext, frame: clipped, fullFrame: targetFrame)
        }
        .sorted { $0.owner.uuidString < $1.owner.uuidString }
    }

    private func accepts(_ view: IslandHoverHitTargetView, allowsHover: Bool, allowsAnswer: Bool,
                         compact: IslandHoverHitTargetID.Surface?) -> Bool {
        let surface = view.targetID.surface
        guard view.targetID.isHotkeyAction == (hotkeyEditor != nil) else { return false }
        if let hotkeyEditor, surface != hotkeyEditor.surface { return false }
        if surface == .agentAnswer { return allowsAnswer }
        guard view.targetContext == context else { return false }
        if surface == .update { return allowsHover || compact == surface }
        return allowsHover
            && (surface == .deliveryFailure
                || (enabled && (surface == activeSurface || Self.isCompanion(surface, of: activeSurface))))
    }

    /// Surfaces on screen together with the tool grid.
    static func isCompanion(_ surface: IslandHoverHitTargetID.Surface,
                            of active: IslandHoverHitTargetID.Surface) -> Bool {
        active == .tile && (surface == .moreTools || surface == .moreToggle)
    }

    func mouseDown(at point: CGPoint, in window: NSWindow, allowed: Bool, allowsAnswer: Bool = false,
                   compact: IslandHoverHitTargetID.Surface? = nil) -> Bool {
        finishReorder()
        if allowed, enabled, activeSurface == .navigation, todoDrag.begin(point, in: window) {
            tracking.discardSequence()
            return true
        }
        let targets = snapshots(in: window, allowsHover: allowed, allowsAnswer: allowsAnswer, compact: compact)
        let consumed = tracking.begin(at: point, targets: targets, enabled: allowed || allowsAnswer || compact != nil)
        pressedID = tracking.captured?.id
        pressWindow = window
        pressPoint = point
        dragCandidate = tracking.captured.flatMap { captured in
            captured.id.surface == .tile
                && IslandHoverReorder.canLift(captured.id.tool, slots: layoutStore?.slots ?? []) ? captured : nil
        }
        return consumed
    }

    func mouseDragged(at point: CGPoint, in window: NSWindow, allowed: Bool, allowsAnswer: Bool = false,
                      compact: IslandHoverHitTargetID.Surface? = nil) {
        if todoDrag.active { todoDrag.move(point, in: window); return }
        if reorder == nil, startsDrag(at: point) { liftPressedTool(allowed: allowed) }
        if reorder != nil {
            if allowed { moveLiftedTool(to: point) }
            return
        }
        let targets = snapshots(in: window, allowsHover: allowed, allowsAnswer: allowsAnswer, compact: compact)
        tracking.move(at: point, targets: targets, enabled: allowed || allowsAnswer || compact != nil)
        pressedID = tracking.captured?.id
    }

    func mouseUp(at point: CGPoint, in window: NSWindow, allowed: Bool, allowsAnswer: Bool = false,
                 compact: IslandHoverHitTargetID.Surface? = nil) {
        if todoDrag.active { todoDrag.finish(at: point, in: window); return }
        dragCandidate = nil
        if let reorder {
            // The landing starts from where the pointer let go.
            if let liftPoint { motion.follow(from: liftPoint, to: reorder.pictureAnchor(for: point)) }
            if !allowed {
                // Hover dispatch stopped: keep the last allowed order, never
                // the cell under an ineligible release.
                finishReorder()
                tracking.discardSequence()
            } else if reorder.removesRelease(at: point, outside: motion.outside) {
                removeLiftedTool(at: point, in: window)
                tracking.discardSequence()
            } else {
                moveLiftedTool(to: point)
                finishReorder()
                tracking.discardSequence()
            }
            pressedID = nil
            return
        }
        let liveTargets = snapshots(in: window, allowsHover: allowed, allowsAnswer: allowsAnswer, compact: compact)
        let owner = tracking.end(at: point, targets: liveTargets, enabled: allowed || allowsAnswer || compact != nil)
        let action = owner.flatMap { targets[$0]?.view?.activate }
        // After the action, and only if it did not already: an add or remove
        // releases the press inside its own transaction (`editLayout`).
        action?()
        if pressedID != nil { pressedID = nil }
    }
}

private struct IslandHoverNativePressedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct IslandAnswerHitBridgeKey: EnvironmentKey {
    static let defaultValue: IslandHoverHitBridge? = nil
}

extension EnvironmentValues {
    var islandAnswerHitBridge: IslandHoverHitBridge? {
        get { self[IslandAnswerHitBridgeKey.self] }
        set { self[IslandAnswerHitBridgeKey.self] = newValue }
    }

    var islandHoverNativePressed: Bool {
        get { self[IslandHoverNativePressedKey.self] }
        set { self[IslandHoverNativePressedKey.self] = newValue }
    }
}

private struct IslandHoverHitTargetModifier: ViewModifier {
    @ObservedObject var bridge: IslandHoverHitBridge
    @Environment(\.isEnabled) private var isEnabled
    let id: IslandHoverHitTargetID
    let context: String
    let active: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.islandHoverNativePressed, active && isEnabled && bridge.pressedID == id)
            // A disabled control still reports its frame, marked inactive, so
            // its context menu (Remove from Hover) works; clicks skip it.
            .background {
                IslandHoverHitTargetReporter(bridge: bridge, id: id, context: context,
                                             activates: active && isEnabled, action: action)
            }
    }
}

extension View {
    func islandHoverHitTarget(bridge: IslandHoverHitBridge, id: IslandHoverHitTargetID,
                             context: String, active: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(IslandHoverHitTargetModifier(bridge: bridge, id: id, context: context, active: active, action: action))
    }

    func islandHoverHitRegion(bridge: IslandHoverHitBridge,
                              surface: IslandHoverHitTargetID.Surface) -> some View {
        background(IslandHoverHitRegionReporter(bridge: bridge, surface: surface))
    }

    /// Marks a question shown over the panel: while it is in the window, the
    /// window's first-mouse dispatch reaches only `.modal` targets.
    func islandHoverHitModal(bridge: IslandHoverHitBridge) -> some View {
        background(IslandHoverHitModalReporter(bridge: bridge))
    }
}

@MainActor
private struct IslandHoverHitModalReporter: NSViewRepresentable {
    let bridge: IslandHoverHitBridge

    func makeNSView(context: Context) -> IslandHoverHitModalView { IslandHoverHitModalView(frame: .zero) }
    func updateNSView(_ view: IslandHoverHitModalView, context: Context) {
        if view.bridge !== bridge { view.bridge?.unregisterModal(view) }
        view.bridge = bridge
        if view.window != nil { bridge.registerModal(view) }
    }
    static func dismantleNSView(_ view: IslandHoverHitModalView, coordinator: ()) {
        view.bridge?.unregisterModal(view)
        view.bridge = nil
    }
}

@MainActor
fileprivate final class IslandHoverHitModalView: NSView {
    weak var bridge: IslandHoverHitBridge?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { bridge?.registerModal(self) }
        else { bridge?.unregisterModal(self) }
    }
}

@MainActor
private struct IslandHoverHitTargetReporter: NSViewRepresentable {
    let bridge: IslandHoverHitBridge
    let id: IslandHoverHitTargetID
    let context: String
    let activates: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> IslandHoverHitTargetView {
        IslandHoverHitTargetView(frame: .zero)
    }

    func updateNSView(_ view: IslandHoverHitTargetView, context: Context) {
        view.bridge = bridge
        view.targetID = id
        view.targetContext = self.context
        view.activates = activates
        view.activate = action
        if view.window != nil { bridge.register(view) }
    }

    static func dismantleNSView(_ view: IslandHoverHitTargetView, coordinator: ()) {
        view.bridge?.unregister(view)
        view.bridge = nil
        view.activate = {}
    }
}

@MainActor
fileprivate final class IslandHoverHitTargetView: NSView {
    let owner = UUID()
    weak var bridge: IslandHoverHitBridge?
    var targetID = IslandHoverHitTargetID(surface: .tile, tool: .settings)
    var targetContext = ""
    /// False while the control is disabled: only its context menu sees it.
    var activates = true
    var activate: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { bridge?.register(self) }
        else { bridge?.unregister(self) }
    }
}

@MainActor
private struct IslandHoverHitRegionReporter: NSViewRepresentable {
    let bridge: IslandHoverHitBridge
    let surface: IslandHoverHitTargetID.Surface

    func makeNSView(context: Context) -> IslandHoverHitRegionView { IslandHoverHitRegionView(frame: .zero) }
    func updateNSView(_ view: IslandHoverHitRegionView, context: Context) {
        if view.bridge !== bridge || view.surface != surface { view.bridge?.unregisterRegion(view) }
        view.bridge = bridge
        view.surface = surface
        if view.window != nil { bridge.registerRegion(view) }
    }
    static func dismantleNSView(_ view: IslandHoverHitRegionView, coordinator: ()) {
        view.bridge?.unregisterRegion(view)
        view.bridge = nil
    }
}

@MainActor
fileprivate final class IslandHoverHitRegionView: NSView {
    weak var bridge: IslandHoverHitBridge?
    var surface: IslandHoverHitTargetID.Surface = .tile
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { bridge?.registerRegion(self) }
        else { bridge?.unregisterRegion(self) }
    }
}
