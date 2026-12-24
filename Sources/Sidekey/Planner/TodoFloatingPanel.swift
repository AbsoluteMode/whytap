import AppKit
import Combine
import SwiftUI

// WHY: .project-docs/decisions/2026-12-16-floating-todo.md
enum TodoPanelGeometry {
    // The smallest host can be History (58 pt above and around a row).
    // Once laid out, keep the actual controls and one usable row visible.
    static let minimum = CGSize(width: 310, height: 58 + 32)

    /// Use the screen containing the pointer on release, otherwise the screen
    /// containing most of the window. Screen origins can be negative.
    static func display(for frame: CGRect, screens: [CGRect], pointer: CGPoint? = nil) -> CGRect? {
        let screens = screens.filter { !$0.isEmpty }
        func area(_ screen: CGRect) -> CGFloat {
            let r = frame.intersection(screen)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let first = screens.first else { return nil }
        let best = screens.reduce(first) { area($1) > area($0) ? $1 : $0 }
        return pointer.flatMap { p in screens.first { $0.contains(p) } } ?? best
    }

    static func fitted(_ frame: CGRect, screens: [CGRect], pointer: CGPoint? = nil) -> CGRect {
        guard let screen = display(for: frame, screens: screens, pointer: pointer) else { return frame }
        let w = min(screen.width, max(frame.width, minimum.width))
        let h = min(screen.height, max(frame.height, minimum.height))
        return CGRect(x: min(max(frame.minX, screen.minX), screen.maxX - w),
                      y: min(max(frame.maxY, screen.minY + h), screen.maxY) - h, width: w, height: h)
    }
}

/// Measure the unscrolled stack separately from the space for the header,
/// editor and any error. The visible scroll viewport is the *result* of fitting.
struct TodoPanelMeasurement: PreferenceKey, Equatable {
    var rows: CGFloat = 0
    var controls: CGFloat = 0
    static let defaultValue = Self()

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.rows = max(value.rows, next.rows)
        value.controls = max(value.controls, next.controls)
    }
}

/// The source window owns down through up. Its SwiftUI header can disappear
/// at lift without dropping the rest of the gesture or forwarding it to a tile.
@MainActor
final class TodoTitleDrag {
    weak var marker: TodoTitleMarker?
    private var start: CGPoint?
    private var origin: CGRect = .zero
    private weak var pressedMarker: TodoTitleMarker?
    private weak var controller: TodoFloatingController?
    // Closing the drawer during lift synchronously cancels ordinary tile presses.
    private var lifting = false
    var active: Bool { start != nil }

    func cancelPending() {
        if !lifting && controller == nil { finish() }
    }

    func begin(_ point: CGPoint, in window: NSWindow) -> Bool {
        finish()
        guard let marker, marker.window === window, !marker.isHiddenOrHasHiddenAncestor,
              marker.convert(marker.bounds.intersection(marker.visibleRect), to: nil).contains(point),
              let frame = marker.sourceFrame else { return false }
        start = window.convertPoint(toScreen: point)
        origin = frame
        pressedMarker = marker
        marker.press(true)
        return true
    }

    func move(_ point: CGPoint, in window: NSWindow) {
        guard let start else { return }
        let cursor = window.convertPoint(toScreen: point)
        let dx = cursor.x - start.x, dy = cursor.y - start.y
        if controller == nil {
            guard hypot(dx, dy) >= IslandHoverHitBridge.dragThreshold else { return }
            guard let pressedMarker, pressedMarker === marker, pressedMarker.window === window else {
                finish()
                return
            }
            lifting = true
            let lifted = pressedMarker.lift()
            lifting = false
            guard let owner = lifted, owner.panel != nil else { finish(); return }
            controller = owner
            let size = owner.panel?.frame.size ?? origin.size
            // Retain the grab point even when the previous resize changed the width.
            let grab = size.width < origin.width ? min(start.x - origin.minX, size.width - 112) : start.x - origin.minX
            origin = CGRect(x: start.x - grab,
                            y: origin.maxY - size.height, width: size.width, height: size.height)
        }
        controller?.move(to: origin.offsetBy(dx: dx, dy: dy))
    }

    func finish(at point: CGPoint? = nil, in window: NSWindow? = nil) {
        guard active else { return }
        if let point, let window, controller != nil { move(point, in: window) }
        pressedMarker?.press(false)
        let owner = controller
        controller = nil
        start = nil
        pressedMarker = nil
        owner?.settle(pointer: point.flatMap { window?.convertPoint(toScreen: $0) })
    }
}

@MainActor
final class TodoTitleMarker: NSView {
    var lift: () -> TodoFloatingController? = { nil }
    var press: (Bool) -> Void = { _ in }
    var sourceFrame: CGRect? {
        guard let window else { return nil }
        if window is TodoFloatingPanel { return window.frame }
        // The middle header spans everything between Back and History.
        let title = window.convertToScreen(convert(bounds, to: nil))
        return CGRect(x: title.minX - 52, y: title.maxY + 12 - TodoHoverView.contentHeight,
                      width: panelWidth, height: TodoHoverView.contentHeight)
    }
    var panelWidth: CGFloat = 310
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

struct TodoTitleRegion: NSViewRepresentable {
    let drag: TodoTitleDrag
    let width: CGFloat
    let lift: () -> TodoFloatingController?
    let press: (Bool) -> Void

    func makeNSView(context: Context) -> TodoTitleMarker { TodoTitleMarker(frame: .zero) }
    func updateNSView(_ view: TodoTitleMarker, context: Context) {
        view.lift = lift
        view.press = press
        view.panelWidth = width
        drag.marker = view
    }
}

@MainActor
final class TodoFloatingPanel: NSPanel {
    let drag = TodoTitleDrag()
    var dock: () -> Void = {}

    private let screens: () -> [CGRect]
    let resizeHint = TodoResizeHint(frame: .zero)
    private(set) var resize: TodoPanelResize?
    var resizeEnded: (CGFloat) -> Void = { _ in }
    var setCursor: (NSCursor) -> Void = { $0.set() }
    private var resizeCursor: NSCursor?
    private(set) var noticePanel: TodoCompactNoticePanel?

    override var sharingType: NSWindow.SharingType {
        didSet { noticePanel?.sharingType = sharingType }
    }

    func showNotice(_ notice: TodoCompactNotice?, choose: @escaping (TodoCompactStatus?) -> Void) {
        if let old = noticePanel {
            if old.parent === self { removeChildWindow(old) }
            old.orderOut(nil)
            noticePanel = nil
        }
        guard let notice else { return }
        let card = TodoCompactNoticePanel(notice: notice, owner: self, choose: choose)
        noticePanel = card
        positionNotice()
        if isVisible { card.present(under: self) }
    }

    func positionNotice() {
        noticePanel?.position(around: frame, screen: TodoPanelGeometry.display(for: frame, screens: screens()))
    }

    init(frame: CGRect, screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }) {
        self.screens = screens
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: true)
        title = HoverToolRegistry.info(for: .tasks).title
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        minSize = TodoPanelGeometry.minimum
        appearance = NSAppearance(named: .darkAqua)
        isRestorable = false
    }

    // Glass shapes only the backdrop. AppKit also composites a resizable
    // frame around the host, including when a field makes this panel key.
    // Clip both layers without changing the rectangular native resize zones.
    func updateCorners() {
        guard let host = contentView, let frameView = host.superview else { return }
        let compact = host is TodoCompactBar
        let radius = compact ? TodoCompactBar.height / 2 : IslandDropModeControl.detachedPanelCornerRadius
        for view in [frameView, host] {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            layer.isOpaque = false
            layer.backgroundColor = NSColor.clear.cgColor
            layer.cornerCurve = compact ? .circular : .continuous
            layer.cornerRadius = radius
            layer.masksToBounds = true
        }
    }

    override func becomeKey() {
        super.becomeKey()
        updateCorners()
    }

    override func resignKey() {
        acceptsKeyboard = false
        super.resignKey()
        updateCorners()
    }

    override var canBecomeMain: Bool { false }
    // A nonactivating panel can take keyboard events while the caret
    // remains visible in another app. Even a SwiftUI button's host can
    // request key status. Only a text edit opens a keyboard session.
    private var acceptsKeyboard = false
    override var canBecomeKey: Bool { acceptsKeyboard }
    override func performClose(_ sender: Any?) { dock() }

    func beginTextEntry() {
        guard !(contentView is TodoCompactBar) else { return }
        acceptsKeyboard = true
        if isVisible && !isKeyWindow { makeKey() }
    }

    func endTextEntry() {
        guard acceptsKeyboard || isKeyWindow || firstResponder is NSText else { return }
        guard firstResponder === self || makeFirstResponder(nil) else { return }
        acceptsKeyboard = false
        if isKeyWindow { resignKey() }
    }

    /// Keep Tab and keyboard-driven collapse/expand in the same session.
    /// Clicks on passive controls, including the compact strip, end it.
    var navigatingByKeyboard: () -> Bool = {
        NSApp.currentEvent?.type == .keyDown || NSApp.currentEvent?.type == .keyUp
    }

    func routePointerDown(at point: CGPoint) {
        guard let contentView, let frameView = contentView.superview else { return }
        let location = frameView.convert(point, from: nil)
        var hit = contentView.hitTest(location)
        while let view = hit {
            if let field = view as? NSTextField, field.isEnabled, field.isEditable {
                beginTextEntry()
                return
            }
            if let editor = view as? NSTextView, editor.isEditable {
                beginTextEntry()
                return
            }
            if view === contentView { break }
            hit = view.superview
        }
        endTextEntry()
    }

    func cancelResize() {
        resize = nil
        showCursor(nil)
    }

    private func showCursor(_ handle: TodoResizeHandle?, at point: CGPoint = .zero) {
        resizeHint.show(handle, at: point, pressed: resize != nil)
        if let handle {
            let cursor = handle.cursor
            resizeCursor = cursor
            setCursor(cursor)
        } else if let previous = resizeCursor {
            resizeCursor = nil
            if NSCursor.current === previous { setCursor(.arrow) }
        }
    }

    func hoverGrip(at point: CGPoint?) {
        guard !(contentView is TodoCompactBar), resize == nil, !drag.active else { return }
        showCursor(point.flatMap { TodoResizeHandle.hit($0, in: frame.size) }, at: point ?? .zero)
    }

    override func sendEvent(_ event: NSEvent) {
        if let bar = contentView as? TodoCompactBar {
            if event.type == .leftMouseDown || event.type == .rightMouseDown { endTextEntry() }
            if !bar.track(event) { super.sendEvent(event) }
            return
        }
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            // An interrupted drag (e.g. a display change) must never take
            // the next press away from the editor or the title.
            if event.type == .leftMouseDown, resize != nil { cancelResize() }
            // Handle only the inside margin. AppKit still owns its outer
            // perimeter, including the native resize area outside our frame.
            if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
               let handle = TodoResizeHandle.hit(point, in: frame.size),
               let screen = TodoPanelGeometry.display(for: frame, screens: screens()) {
                // A grip owns the press even if a field lies underneath.
                // Preserve an active edit without starting a new one.
                if (firstResponder as? NSText)?.isEditable != true { endTextEntry() }
                resize = TodoPanelResize(handle: handle, start: frame,
                                         pointer: convertPoint(toScreen: point), screen: screen)
                showCursor(handle, at: point)
                return
            }
            routePointerDown(at: point)
            if TodoResizeHandle.hit(point, in: frame.size) == nil,
               CGRect(origin: .zero, size: frame.size).contains(point) {
                showCursor(nil)
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
                   drag.begin(point, in: self) { return }
            }
        case .leftMouseDragged, .leftMouseUp:
            if let resize {
                let pointer = convertPoint(toScreen: point)
                let target = resize.frame(at: pointer, minimum: minSize, maximumHeight: maxSize.height)
                if target != frame { setFrame(target, display: true) }
                if event.type == .leftMouseUp {
                    self.resize = nil
                    resizeEnded(resize.start.height)
                    hoverGrip(at: convertPoint(fromScreen: pointer))
                }
                return
            }
            if drag.active {
                if event.type == .leftMouseUp { drag.finish(at: point, in: self) }
                else { drag.move(point, in: self) }
                return
            }
        case .mouseMoved, .cursorUpdate:
            super.sendEvent(event)
            hoverGrip(at: point)
            return
        default: break
        }
        super.sendEvent(event)
    }
}

private struct TodoPanelGripOverlay: NSViewRepresentable {
    let hint: TodoResizeHint
    func makeNSView(context: Context) -> TodoResizeHint { hint }
    func updateNSView(_ view: TodoResizeHint, context: Context) {}
}

private final class TodoPanelHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class TodoFloatingController: NSObject, NSWindowDelegate {
    static let shared = TodoFloatingController(model: .shared, defaults: .standard,
                                               screenshotProtected: { PrivacyPreferences.shared.screenshotProtectionEnabled })
    static let frameKey = "todo.detachedFrame"
    private(set) var panel: TodoFloatingPanel?
    private let model: TodoHoverModel
    private let defaults: UserDefaults
    private let screenshotProtected: () -> Bool
    private let screens: () -> [CGRect]
    private let present: @MainActor (NSWindow) -> Void
    private var moving = false
    private var measurement = TodoPanelMeasurement()
    private var heightLimit: CGFloat = TodoHoverView.contentHeight
    private var nativeResizeStart: CGFloat?
    private var fitting = false
    private var expanded: (host: NSView, frame: CGRect, minimum: CGSize, maximum: CGSize)?
    private var compactUpdates: AnyCancellable?
    private var noticeUpdates: AnyCancellable?

    init(model: TodoHoverModel, defaults: UserDefaults, screenshotProtected: @escaping () -> Bool,
         screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
         present: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }) {
        self.model = model
        self.defaults = defaults
        self.screenshotProtected = screenshotProtected
        self.screens = screens
        self.present = present
        super.init()
    }

    @discardableResult
    func reveal() -> Bool {
        guard let panel else { return false }
        if expanded != nil { expand(first: nil) }
        present(panel)
        return true
    }

    func detach(from frame: CGRect, moving: Bool, leaveIsland: () -> Void) {
        guard panel == nil, model.visible else { return }
        let saved = defaults.string(forKey: Self.frameKey).map(NSRectFromString).flatMap {
            $0.isEmpty || !$0.width.isFinite || !$0.height.isFinite || !$0.minX.isFinite || !$0.minY.isFinite ? nil : $0
        }
        let size = saved?.size ?? frame.size
        let initial = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        let target = moving ? initial : (saved ?? initial)
        let window = TodoFloatingPanel(frame: TodoPanelGeometry.fitted(target, screens: screens()), screens: screens)
        panel = window
        measurement = .init()
        heightLimit = window.frame.height
        self.moving = moving
        window.sharingType = screenshotProtected() ? .none : .readOnly
        window.resizeEnded = { [weak self] in self?.finishResize(from: $0) }
        window.dock = { [weak self] in self?.dock() }
        model.detach()
        leaveIsland()
        let content = TodoHoverView(model: model, floating: self, onBack: window.dock)
            .coordinateSpace(name: HistoryHoverView.hoverZoneSpaceName)
            .islandHoverGlassSurface()
            .environment(\.colorScheme, .dark)
            .overlay {
                TodoPanelGripOverlay(hint: window.resizeHint)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onPreferenceChange(TodoPanelMeasurement.self) { [weak self, weak window] size in
                guard let self, let window, self.panel === window,
                      size.rows > 0, size.controls > 0 else { return }
                self.measurement = size
                // Leave the SwiftUI layout pass before changing its AppKit host.
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, self.panel === window, self.measurement == size else { return }
                    self.fitContent()
                }
            }
        let host = TodoPanelHost(rootView: content)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: window.frame.size)
        window.contentView = host
        // Fit before presenting. A saved height may be much taller than the
        // current list, especially after closing a panel near the screen edge.
        host.layoutSubtreeIfNeeded()
        fitContent(top: target.maxY)
        host.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: window.resizeHint))
        window.updateCorners()
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        present(window)
    }

    // WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
    func collapse() {
        guard let panel, let host = panel.contentView, expanded == nil, !moving,
              !model.showingHistory, !panel.inLiveResize, panel.resize == nil else { return }
        let keyboard = panel.navigatingByKeyboard()
        panel.makeFirstResponder(nil)
        if !keyboard { panel.endTextEntry() }
        panel.cancelResize()
        remember()
        expanded = (host, panel.frame, panel.minSize, panel.maxSize)
        model.resetCompletion()
        let bar = TodoCompactBar(snapshot: model.compactSnapshot) { [weak self] group in
            self?.expand(first: group)
        }
        bar.move = { [weak self, weak bar] corner, pointer, finished in
            guard let self, let bar, self.panel?.contentView === bar else { return }
            self.fitCompact(bar, corner: corner, pointer: pointer)
            if finished, let frame = self.expanded?.frame {
                self.saveFrame(TodoPanelGeometry.fitted(frame, screens: self.screens(), pointer: pointer))
            }
        }
        panel.styleMask.remove(.resizable)
        panel.contentView = bar
        fitCompact(bar)
        if keyboard {
            panel.makeFirstResponder(bar.subviews.first)
        }
        noticeUpdates = bar.notices.$current.dropFirst().sink { [weak panel, weak self] notice in
            panel?.showNotice(notice) { [weak self] in self?.expand(first: $0) }
        }
        compactUpdates = model.store.$archive.dropFirst().sink { [weak self, weak bar] archive in
            guard let self, let bar else { return }
            // @Published still exposes the old scoped rows here. Capture each
            // transition before another MCP save can overwrite the same task.
            let changes = TodoCompactNotice.changes(from: self.model.compactSnapshot, to: archive.tasks)
            DispatchQueue.main.async { [weak self, weak bar] in
                guard let self, let bar, self.panel?.contentView === bar else { return }
                let next = self.model.compactSnapshot
                bar.update(next)
                self.fitCompact(bar)
                bar.notices.receive(changes, visible: next)
            }
        }
    }

    private func fitCompact(_ bar: TodoCompactBar, corner: CGPoint? = nil, pointer: CGPoint? = nil) {
        guard let panel, let expanded else { return }
        let size = CGSize(width: bar.subviews.last?.frame.maxX ?? 0, height: TodoCompactBar.height)
        let anchor = corner ?? CGPoint(x: expanded.frame.minX, y: expanded.frame.maxY)
        var target = CGRect(x: anchor.x, y: anchor.y - size.height, width: size.width, height: size.height)
        if let screen = TodoPanelGeometry.display(for: target, screens: screens(), pointer: pointer) {
            target.origin.x = max(screen.minX, min(target.minX, screen.maxX - size.width))
            target.origin.y = max(screen.minY, min(target.minY, screen.maxY - size.height))
        }
        // Preserve the expanded dimensions even at the bottom/right edges,
        // where the strip fits but the full panel will need to shift inward.
        self.expanded?.frame.origin = CGPoint(x: target.minX, y: target.maxY - expanded.frame.height)
        panel.minSize = .zero
        panel.setFrame(target, display: true)
        panel.updateCorners()
        panel.positionNotice()
    }

    func expand(first group: TodoCompactStatus?) {
        guard let panel, let saved = expanded else { return }
        compactUpdates = nil
        (panel.contentView as? TodoCompactBar)?.notices.clear()
        noticeUpdates = nil
        panel.makeFirstResponder(nil)
        panel.styleMask.insert(.resizable)
        if !panel.navigatingByKeyboard() { panel.endTextEntry() }
        panel.maxSize = saved.maximum
        panel.minSize = saved.minimum
        let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let frame = TodoPanelGeometry.fitted(saved.frame, screens: screens(), pointer: anchor)
        panel.setFrame(frame, display: false)
        model.prioritize(group)
        panel.contentView = saved.host
        saved.host.frame = CGRect(origin: .zero, size: frame.size)
        saved.host.layoutSubtreeIfNeeded()
        expanded = nil
        fitContent(pointer: anchor, top: frame.maxY)
        panel.updateCorners()
    }

    func move(to frame: CGRect) {
        moving = true
        guard let panel else { return }
        // A first measurement can arrive while the user is still pulling
        // the title out of Hover. Keep the grab point and fitted height.
        panel.setFrame(CGRect(x: frame.minX, y: frame.maxY - panel.frame.height,
                              width: panel.frame.width, height: panel.frame.height), display: true)
    }

    func settle(pointer: CGPoint? = nil) {
        guard panel != nil else { return }
        moving = false
        fitContent(pointer: pointer)
        remember()
    }

    private func fitContent(pointer: CGPoint? = nil, top: CGFloat? = nil) {
        guard expanded == nil, let panel, panel.resize == nil, !panel.inLiveResize, nativeResizeStart == nil else { return }
        fitting = true
        defer { fitting = false }
        var target = panel.frame
        if measurement.rows > 0 {
            let maximum = ceil(measurement.controls + measurement.rows)
            // Leave room for a two-line title or a History row with its date.
            let minimum = min(maximum, ceil(measurement.controls + (model.showingHistory ? 48 : 44)))
            let height = min(maximum, max(minimum, heightLimit))
            target.origin.y = (top ?? target.maxY) - height
            target.size.height = height
            // Keep AppKit's outer perimeter and the inner grips in sync.
            if maximum > panel.maxSize.height { panel.maxSize.height = maximum }
            if minimum != panel.minSize.height { panel.minSize.height = minimum }
            if maximum != panel.maxSize.height { panel.maxSize.height = maximum }
        }
        if !moving { target = TodoPanelGeometry.fitted(target, screens: screens(), pointer: pointer) }
        if target != panel.frame { panel.setFrame(target, display: true) }
    }

    private func finishResize(from startHeight: CGFloat) {
        if let panel, panel.frame.height != startHeight { heightLimit = panel.frame.height }
        settle()
    }

    @objc private func screensChanged() {
        if let bar = panel?.contentView as? TodoCompactBar { fitCompact(bar); return }
        panel?.cancelResize()
        settle()
    }
    func windowDidMove(_ notification: Notification) { remember() }
    func windowDidResize(_ notification: Notification) {
        panel?.updateCorners()
        remember()
    }
    func windowWillStartLiveResize(_ notification: Notification) { nativeResizeStart = panel?.frame.height }
    func windowDidEndLiveResize(_ notification: Notification) {
        let start = nativeResizeStart
        nativeResizeStart = nil
        if let start { finishResize(from: start) }
    }

    private func remember() {
        guard expanded == nil, let panel, !moving, !fitting, panel.resize == nil, !panel.inLiveResize, nativeResizeStart == nil else { return }
        saveFrame(panel.frame)
    }

    private func saveFrame(_ frame: CGRect) {
        // Preserve the chosen height and top edge even when a short list
        // temporarily fits in less space. Reuse the existing frame setting.
        var preferred = frame
        preferred.origin.y = preferred.maxY - heightLimit
        preferred.size.height = heightLimit
        defaults.set(NSStringFromRect(preferred), forKey: Self.frameKey)
    }

    func dock() {
        guard let panel else { return }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        panel.cancelResize()
        nativeResizeStart = nil
        panel.drag.finish()
        settle()
        panel.delegate = nil
        compactUpdates = nil
        (panel.contentView as? TodoCompactBar)?.notices.clear()
        noticeUpdates = nil
        panel.orderOut(nil)
        expanded = nil
        panel.contentView = nil
        self.panel = nil
        model.returnToIsland()
    }
}
