import AppKit
import Combine
import Foundation
import SwiftUI

/// Which Costs row shows its "Models used" detail. One state for the whole
/// table and the only source of truth: AppKit never closes the detail on its
/// own (see `AIUsageModelsHoverController`).
///
/// Ownership is either the pointer or the keyboard. The pointer owns by
/// default: the detail and the fill belong to the row under it. Focus (Tab)
/// or keyboard activation gives ownership to that row; only real pointer
/// motion (a changed screen point) takes it back. Re-reading a resting
/// pointer (poll, scroll, layout) never changes ownership.
///
/// WHY: .project-docs/decisions/2026-11-26-costs-models-popover-hover.md
struct AIUsageModelsHoverState: Equatable {
    /// Entering the table from outside opens after this delay, so passing
    /// over it opens nothing. With a detail open, switching rows is immediate.
    static let openDelay: TimeInterval = 0.2

    /// Where the pointer is, resolved from geometry by the controller.
    enum Pointer: Equatable {
        case outside
        case row(String)
        /// On the open detail, which may cover other rows.
        case detail
    }

    enum Event: Equatable {
        /// A mouse-down off the rows and off the open detail: the click
        /// that closed a transient popover, now handled explicitly.
        case clickedOutside
        /// The pointer's location re-read without the pointer moving.
        case pointer(Pointer)
        /// The pointer itself moved (any changed screen point).
        case pointerMoved(Pointer)
        case focused(String)
        case unfocused(String)
        /// Click on a row, or Return/Space on its focused name.
        case clicked(String)
        case escape
        case disabled
        /// The table now shows exactly these rows (empty while loading,
        /// empty or failed). Anything that refers to another row is retired.
        case rowsChanged([String])
        case tick
    }

    struct Pending: Equatable {
        var target: String
        var at: Date
    }

    private(set) var open: String?
    private(set) var pointer: Pointer = .outside
    /// Non-nil while the keyboard owns the detail; always equals `open` then.
    private(set) var keyboardRow: String?
    private(set) var pending: Pending?
    /// Escape or a click closed this row's detail with the pointer on it; it
    /// stays closed until the pointer leaves the row.
    private(set) var suppressedRow: String?

    var pointerRow: String? { if case .row(let id) = pointer { return id } else { return nil } }

    /// The row painted with the hover fill: the owner's row.
    func highlighted(_ id: String) -> Bool {
        if let row = keyboardRow { return row == id }
        switch pointer {
        case .row(let row): return row == id
        case .detail: return open == id
        case .outside: return false
        }
    }

    mutating func send(_ event: Event, now: Date) {
        switch event {
        case .pointer(let location):
            if keyboardRow != nil {
                // A resting pointer never takes the keyboard's detail.
                record(location)
            } else {
                followPointer(to: location, now: now, force: false)
            }
        case .pointerMoved(let location):
            let handover = keyboardRow != nil
            keyboardRow = nil
            followPointer(to: location, now: now, force: handover)
        case .focused(let id):
            keyboardRow = id; open = id; pending = nil; suppressedRow = nil
        case .unfocused(let id):
            guard keyboardRow == id else { return }
            // Focus left for something that is not a model row: the pointer
            // owns again, wherever it rests.
            keyboardRow = nil
            followPointer(to: pointer, now: now, force: true)
        case .clicked(let id):
            pending = nil
            if open == id {
                open = nil; keyboardRow = nil
                suppressedRow = pointerRow == id ? id : nil
            } else {
                open = id; suppressedRow = nil
                // A click on the row under the pointer belongs to the
                // pointer; activation elsewhere (Return) to the keyboard.
                keyboardRow = pointerRow == id ? nil : id
            }
        case .clickedOutside:
            open = nil; keyboardRow = nil; pending = nil; suppressedRow = nil
            if pointer == .detail { pointer = .outside }
        case .escape:
            open = nil; keyboardRow = nil; pending = nil
            suppressedRow = pointerRow
            if pointer == .detail { pointer = .outside }
        case .disabled:
            self = Self()
        case .rowsChanged(let ids):
            let shown = Set(ids)
            if let id = open, !shown.contains(id) { open = nil; keyboardRow = nil; pending = nil }
            if let id = pointerRow, !shown.contains(id) { pointer = .outside }
            if open == nil, pointer == .detail { pointer = .outside }
            if let target = pending?.target, !shown.contains(target) { pending = nil }
            if let id = suppressedRow, !shown.contains(id) { suppressedRow = nil }
        case .tick:
            guard let due = pending, now >= due.at else { return }
            pending = nil
            if keyboardRow == nil, pointerRow == due.target { open = due.target }
        }
    }

    private mutating func record(_ location: Pointer) {
        pointer = (location == .detail && open == nil) ? .outside : location
    }

    /// Pointer ownership: the detail and fill belong to the row under it.
    /// `force` re-applies an unchanged location (ownership just returned).
    private mutating func followPointer(to location: Pointer, now: Date, force: Bool) {
        guard force || location != pointer else { return }
        let previous = pointer
        record(location)
        switch pointer {
        case .detail:
            pending = nil
        case .row(let id):
            if let row = suppressedRow, row != id { suppressedRow = nil }
            if suppressedRow == id { pending = nil; return }
            if open == id {
                pending = nil
            } else if open != nil || previous == .detail {
                // A detail is showing: follow the pointer at once and never
                // leave another row's detail on screen.
                open = id; pending = nil
            } else if pending?.target != id {
                pending = Pending(target: id, at: now.addingTimeInterval(Self.openDelay))
            }
        case .outside:
            open = nil; pending = nil; suppressedRow = nil
        }
    }
}

/// Resolves the pointer from geometry, drives `AIUsageModelsHoverState` and
/// places one detail view in the table overlay. A separate animated window
/// can make Stage Manager switch away from the app behind Settings on dismissal.
// WHY: docs/decisions/2027-01-01-costs-scrolling.md
@MainActor
final class AIUsageModelsHoverController: ObservableObject {
    static let coordinateSpace = "AIUsageCostsTable"
    @Published private(set) var state = AIUsageModelsHoverState()
    private let now: () -> Date
    private let mouseLocation: () -> NSPoint
    private let topWindowNumber: (NSPoint) -> Int
    private var rowFrames: [String: CGRect] = [:]
    private var nameFrames: [String: CGRect] = [:]
    private var rows: [String: AIUsageCostRow] = [:]
    private var rowOrder: [String] = []
    private weak var anchor: NSView?
    private var lastPoint: NSPoint?
    private(set) var isEnabled = true

    /// Inject detail geometry or presentation for deterministic pointer tests.
    var detailScreenFrameOverride: (() -> NSRect?)?
    var presenter: ((AIUsageCostRow?, NSRect) -> Void)?

    private var scrollEnd: Task<Void, Never>?
    private var placement: (x: CGFloat, width: CGFloat)?
    private var presentedRect: NSRect?
    private var availableSize: NSSize?
    private var hosting: NSHostingController<AnyView>?
    private var presentedID: String?
    private var timer: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(now: @escaping () -> Date = Date.init,
         mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
         topWindowNumber: @escaping (NSPoint) -> Int = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }) {
        self.now = now; self.mouseLocation = mouseLocation; self.topWindowNumber = topWindowNumber
    }

    func isPresented(_ id: String) -> Bool { state.open == id }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { send(.disabled) }
    }

    func send(_ event: AIUsageModelsHoverState.Event) {
        if !isEnabled {
            // Only retiring state passes while the table is disabled.
            switch event {
            case .disabled, .rowsChanged: break
            default: return
            }
        }
        var next = state
        next.send(event, now: now())
        if next.keyboardRow != nil, next.keyboardRow != state.keyboardRow {
            // Keyboard ownership starts here: only motion from where the
            // pointer is now may take it back, not a move made while Costs
            // saw no pointer events (builder, ticket 719).
            lastPoint = mouseLocation()
        }
        guard next != state else { return }
        state = next
        reschedule()
        syncPresentation()
    }

    // MARK: Geometry

    func setAnchor(_ view: NSView) { anchor = view }
    func setRowFrame(_ frame: CGRect, for id: String) {
        rowFrames[id] = frame
        if state.open == id && nameFrames[id] == nil { syncPresentation() }
    }
    func setNameFrame(_ frame: CGRect, for id: String) {
        nameFrames[id] = frame
        if state.open == id { syncPresentation() }
    }

    /// The rows on screen now (empty while loading, empty or failed). No
    /// open, pending, pointer or focus state may outlive its row.
    func retain(rows visible: [AIUsageCostRow]) {
        rowOrder = visible.map(\.id)
        rows = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        rowFrames = rowFrames.filter { rows[$0.key] != nil }
        nameFrames = nameFrames.filter { rows[$0.key] != nil }
        send(.rowsChanged(rowOrder))
        syncPresentation(refresh: true)
    }

    /// Rows by id only (tests).
    func retain(rowIDs ids: [String]) {
        retain(rows: ids.map { AIUsageCostRow(title: $0, events: []) })
    }

    private func local(_ frame: CGRect, in anchor: NSView) -> NSRect {
        NSRect(x: frame.minX, y: anchor.isFlipped ? frame.minY : anchor.bounds.height - frame.maxY,
               width: frame.width, height: frame.height)
    }

    /// A row's visible frame on screen; nil when it is scrolled out of view.
    func screenFrame(of id: String) -> NSRect? {
        guard let frame = rowFrames[id], let anchor, let window = anchor.window else { return nil }
        let visible = local(frame, in: anchor).intersection(anchor.bounds)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        return window.convertToScreen(anchor.convert(visible, to: nil))
    }

    func resolve(_ point: NSPoint) -> AIUsageModelsHoverState.Pointer {
        let top = topWindowNumber(point)
        if state.open != nil, let detail = detailScreenFrame(), detail.contains(point),
           detailScreenFrameOverride != nil || top == anchor?.window?.windowNumber {
            return .detail
        }
        guard let window = anchor?.window, top == window.windowNumber else { return .outside }
        for id in rowOrder {
            if let frame = screenFrame(of: id), frame.contains(point) { return .row(id) }
        }
        return .outside
    }

    /// The Settings window shows the table: visible and not minimized.
    private var hostAvailable: Bool {
        guard let window = anchor?.window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    /// A detail whose window was hidden, minimized or closed is retired, so
    /// returning to Settings never resurrects it (builder, ticket 719).
    private func retireIfHostGone() -> Bool {
        // Without an anchor there is no host to judge yet (it registers with
        // the view); the view's disappearance retires everything itself.
        guard anchor != nil, state.open != nil || state.pending != nil, !hostAvailable else { return false }
        send(.disabled) // resets every owner and the open row; enabled state is unchanged
        return true
    }

    /// Re-reads the pointer. A changed screen point is motion; the first
    /// sample and the same point again (poll, scroll, layout) are re-reads.
    func checkPointer(at point: NSPoint? = nil) {
        guard !retireIfHostGone(), scrollEnd == nil else { return }
        let point = point ?? mouseLocation()
        let moved = lastPoint.map { $0 != point } ?? false
        lastPoint = point
        let location = resolve(point)
        send(moved ? .pointerMoved(location) : .pointer(location))
    }

    private func detailScreenFrame() -> NSRect? {
        if let override = detailScreenFrameOverride { return override() }
        return detailWindowFrame
    }

    // MARK: Presentation

    /// The open row's name in anchor coordinates, if it is visible.
    private func anchorRect(for id: String) -> NSRect? {
        guard let anchor, let frame = nameFrames[id] ?? rowFrames[id] else { return nil }
        let rect = local(frame, in: anchor)
        return rect.intersects(anchor.bounds) ? rect : nil
    }

    private func hideDetail() {
        hosting?.view.removeFromSuperview()
        hosting = nil
        presentedID = nil
        presentedRect = nil
        placement = nil
        presenter?(nil, .zero)
    }

    /// Pick a side once per row. Following every pixel of pointer motion would
    /// make the detail run away when the user tries to select or scroll its text.
    private func place(in bounds: NSRect, beside name: NSRect) -> (x: CGFloat, width: CGFloat) {
        let width = min(390, bounds.width)
        let x = min(name.maxX + 10, bounds.maxX - width)
        if let anchor, let window = anchor.window, state.keyboardRow == nil {
            let point = anchor.convert(window.convertPoint(fromScreen: mouseLocation()), from: nil)
            if point.x >= x - 8 && point.x <= x + width + 8 {
                let left = point.x - bounds.minX - 10
                let right = bounds.maxX - point.x - 10
                if left > right {
                    let w = min(width, left)
                    return (point.x - 10 - w, w)
                }
                return (point.x + 10, min(width, right))
            }
        }
        return (max(bounds.minX, x), width)
    }

    private func syncPresentation(refresh: Bool = false) {
        guard scrollEnd == nil else { return }
        guard let id = state.open, let row = rows[id], let anchor,
              let rect = anchorRect(for: id), hostAvailable else {
            hideDetail()
            return
        }
        if let presenter {
            presentedID = id
            presenter(row, rect)
            return
        }
        let bounds = anchor.bounds.insetBy(dx: 10, dy: 10)
        guard bounds.width > 0, bounds.height > 0 else { hideDetail(); return }
        let changed = presentedID != id || availableSize != bounds.size || hosting?.view.superview !== anchor
        if !changed && !refresh && presentedRect == rect { return }
        if changed { placement = place(in: bounds, beside: rect) }
        guard let placement else { return }
        if changed || refresh {
            let shape = RoundedRectangle(cornerRadius: MacSettingsTheme.radiusCard, style: .continuous)
            let card = AnyView(AIUsageModelsPopover(row: row, width: placement.width)
                .background(MacSettingsTheme.bgCard, in: shape)
                .overlay(shape.strokeBorder(MacSettingsTheme.sepStrong.opacity(0.65), lineWidth: 0.75))
                .onExitCommand { [weak self] in self?.send(.escape) })
            let host: NSHostingController<AnyView>
            if let hosting { host = hosting; host.rootView = card }
            else {
                host = NSHostingController(rootView: card)
                host.sizingOptions = []
                hosting = host
            }
            if host.view.superview !== anchor { anchor.addSubview(host.view) }
            let size = host.sizeThatFits(in: NSSize(width: placement.width, height: bounds.height))
            host.view.frame.size = NSSize(width: placement.width, height: min(bounds.height, ceil(size.height)))
        }
        guard let view = hosting?.view else { return }
        let y = min(bounds.maxY - view.frame.height, max(bounds.minY, rect.midY - view.frame.height / 2))
        view.setFrameOrigin(NSPoint(x: placement.x, y: y.rounded()))
        presentedID = id
        presentedRect = rect
        availableSize = bounds.size
    }

    var detailView: NSView? { hosting?.view }
    var detailWindowFrame: NSRect? {
        guard let view = detailView, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    var presentedRowID: String? { presentedID }
    var presentedAnchorScreenRect: NSRect? {
        guard let rect = presentedRect, let anchor, let window = anchor.window else { return nil }
        return window.convertToScreen(anchor.convert(rect, to: nil))
    }

    /// Remove the card before AppKit hit-tests the wheel event. A user who
    /// moved into a genuinely overflowing models list can still scroll that list.
    func scrollWheel(in window: NSWindow?, at location: NSPoint) {
        guard let anchor, let window, anchor.window === window else { return }
        let point = anchor.convert(location, from: nil)
        guard anchor.bounds.contains(point) else { return }
        if let scroll = detailView?.hitTest(point)?.enclosingScrollView,
           let document = scroll.documentView, document.bounds.height > scroll.contentView.bounds.height + 1 { return }
        tableDidScroll()
    }

    func tableDidScroll() {
        if scrollEnd == nil {
            timer?.cancel()
            timer = nil
            hideDetail()
        }
        scrollEnd?.cancel()
        scrollEnd = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.finishTableScroll()
        }
    }

    func finishTableScroll() {
        guard scrollEnd != nil else { return }
        scrollEnd?.cancel()
        scrollEnd = nil
        checkPointer()
        reschedule()
        syncPresentation()
    }

    // MARK: Event sources

    /// Wheel events are observed before delivery, including inertial scrolling.
    func start() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .scrollWheel, .mouseEntered, .mouseExited,
                           .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self else { return event }
                switch event.type {
                case .leftMouseDown, .rightMouseDown, .otherMouseDown: self.mouseDown(event)
                case .scrollWheel: self.scrollWheel(in: event.window, at: event.locationInWindow)
                default: self.checkPointer()
                }
                return event
            }
        }
        if resignObserver == nil {
            // A detail must not stay over another app.
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.escape) }
            }
        }
    }

    /// A real click (not motion, scroll or geometry) off the rows and off the
    /// detail closes it. Clicks on a row reach that row's own handler (same
    /// row closes, another row opens); clicks inside the detail are kept.
    func mouseDown(_ event: NSEvent) {
        let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber)
        // The click's own point, not wherever the pointer is when this runs.
        let point = window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? mouseLocation()
        mouseDown(atScreen: point, inDetail: window === anchor?.window && detailWindowFrame?.contains(point) == true)
    }

    func mouseDown(atScreen point: NSPoint, inDetail: Bool = false) {
        guard state.open != nil, !inDetail else { return }
        if resolve(point) == .outside { send(.clickedOutside) }
    }

    func stop() {
        timer?.cancel(); poll?.cancel(); timer = nil; poll = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        scrollEnd?.cancel(); scrollEnd = nil
        hideDetail()
    }

    private func reschedule() {
        timer?.cancel(); timer = nil
        if let due = state.pending {
            let delay = max(0, due.at.timeIntervalSince(now()))
            timer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000) + 1))
                guard !Task.isCancelled, let self else { return }
                self.checkPointer()
                self.send(.tick)
            }
        }
        if state.open == nil && state.pending == nil {
            poll?.cancel(); poll = nil
        } else if poll == nil {
            // Backstop for changes no event reports (content scrolled by
            // keyboard, the pointer leaving to another app).
            poll = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, let self else { return }
                    self.checkPointer()
                }
            }
        }
    }
}

/// An overlay outside the scrollable content. Its empty area is transparent
/// to input so the table can receive the original gesture.
struct AIUsageHoverAnchorView: NSViewRepresentable {
    let register: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = AnchorNSView(); register(view); return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { register(nsView) }
    private final class AnchorNSView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
    }
}
