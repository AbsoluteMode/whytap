import AppKit
import SwiftUI

// WHY: .project-docs/decisions/2026-12-16-floating-todo.md
enum TodoPanelGeometry {
    static let minimum = CGSize(width: 310, height: 210)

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

/// The source window owns down through up. Its SwiftUI header can disappear
/// at lift without dropping the rest of the gesture or forwarding it to a tile.
@MainActor
final class TodoTitleDrag {
    weak var marker: TodoTitleMarker?
    weak var background: TodoDragSurface?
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
              let frame = marker.sourceFrame else { return false }
        let onTitle = marker.convert(marker.bounds.intersection(marker.visibleRect), to: nil).contains(point)
        guard onTitle || background?.accepts(point, in: window) == true else { return false }
        start = window.convertPoint(toScreen: point)
        origin = frame
        pressedMarker = marker
        if onTitle { marker.press(true) }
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
            // The detached list can be narrower or shorter than the source.
            // Keep the grab inside it when lifting from the bottom or side.
            let grabX = size.width < origin.width ? min(start.x - origin.minX, size.width - 12) : start.x - origin.minX
            let grabY = size.height < origin.height ? min(origin.maxY - start.y, size.height - 12) : origin.maxY - start.y
            origin = CGRect(x: start.x - grabX, y: start.y + grabY - size.height,
                            width: size.width, height: size.height)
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
    private(set) var resize: TodoPanelResize?
    var resizeEnded: () -> Void = {}
    var setCursor: (NSCursor) -> Void = { $0.set() }
    private var resizeCursor: NSCursor?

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
        let radius = IslandDropModeControl.detachedPanelCornerRadius
        for view in [frameView, host] {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            layer.isOpaque = false
            layer.backgroundColor = NSColor.clear.cgColor
            layer.cornerCurve = .continuous
            layer.cornerRadius = radius
            layer.masksToBounds = true
        }
    }

    override func becomeKey() {
        super.becomeKey()
        updateCorners()
    }

    override func resignKey() {
        super.resignKey()
        updateCorners()
    }

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { dock() }

    func cancelResize() {
        resize = nil
        showCursor(nil)
    }

    private func showCursor(_ handle: TodoResizeHandle?) {
        if let handle {
            let cursor = handle.cursor
            resizeCursor = cursor
            if NSCursor.current !== cursor { setCursor(cursor) }
        } else if let previous = resizeCursor {
            resizeCursor = nil
            if NSCursor.current === previous { setCursor(.arrow) }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        if resize == nil && !drag.active {
            showCursor(.hit(event.locationInWindow, in: frame.size))
        }
    }

    override func mouseExited(with event: NSEvent) {
        if resize == nil { showCursor(nil) }
    }

    override func sendEvent(_ event: NSEvent) {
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
                resize = TodoPanelResize(handle: handle, start: frame,
                                         pointer: convertPoint(toScreen: point), screen: screen)
                showCursor(handle)
                return
            }
            if TodoResizeHandle.hit(point, in: frame.size) == nil,
               CGRect(origin: .zero, size: frame.size).contains(point) {
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
                   drag.begin(point, in: self) { return }
                if !isKeyWindow { makeKey() }
            }
        case .leftMouseDragged, .leftMouseUp:
            if let resize {
                let pointer = convertPoint(toScreen: point)
                let target = resize.frame(at: pointer)
                if target != frame { setFrame(target, display: true) }
                if event.type == .leftMouseUp {
                    self.resize = nil
                    resizeEnded()
                    showCursor(.hit(convertPoint(fromScreen: pointer), in: frame.size))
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
            if !drag.active { showCursor(resize?.handle ?? .hit(point, in: frame.size)) }
            return
        default: break
        }
        super.sendEvent(event)
    }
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
        self.moving = moving
        window.sharingType = screenshotProtected() ? .none : .readOnly
        window.resizeEnded = { [weak self] in self?.settle() }
        window.dock = { [weak self] in self?.dock() }
        model.detach()
        leaveIsland()
        let edge = IslandScreenResolver.currentDescriptor().edge
        let content = TodoHoverView(model: model, floating: self, onBack: window.dock)
            .coordinateSpace(name: HistoryHoverView.hoverZoneSpaceName)
            .islandHoverGlassSurface()
            .environment(\.islandEdgeStyle, edge != nil)
            .environment(\.colorScheme, .dark)
        let host = TodoPanelHost(rootView: content)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: window.frame.size)
        window.contentView = host
        host.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: window))
        window.updateCorners()
        if !moving { EdgeWindowArrival.prepare(window, from: edge?.side) }
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        present(window)
    }

    func move(to frame: CGRect) {
        moving = true
        panel?.setFrame(frame, display: true)
    }

    func settle(pointer: CGPoint? = nil) {
        guard let panel else { return }
        moving = false
        let frame = TodoPanelGeometry.fitted(panel.frame, screens: screens(), pointer: pointer)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        remember()
    }

    @objc private func screensChanged() {
        panel?.cancelResize()
        settle()
    }
    func windowDidMove(_ notification: Notification) { remember() }
    func windowDidResize(_ notification: Notification) {
        panel?.updateCorners()
        remember()
    }
    func windowDidEndLiveResize(_ notification: Notification) { settle() }

    private func remember() {
        guard let panel, !moving, panel.resize == nil, !panel.inLiveResize else { return }
        defaults.set(NSStringFromRect(panel.frame), forKey: Self.frameKey)
    }

    func dock() {
        guard let panel else { return }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        panel.cancelResize()
        panel.drag.finish()
        settle()
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        model.returnToIsland()
    }
}
