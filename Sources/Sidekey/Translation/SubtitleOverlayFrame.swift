import AppKit

/// Where the floating Subtitles overlay sits and how big it is. The user drags
/// the box anywhere and resizes it by its edges and corners; the frame is
/// remembered across launches and restored on the display it was left on.
/// When that display is gone, the remembered size returns at the usual place
/// at the bottom of the island's display. The box fills the panel except for
/// a thin transparent `margin` (its shadow), so the panel's frame is what the
/// user sees and resizes.
// WHY: .project-docs/decisions/2026-11-25-subtitle-overlay-move-resize-scroll.md
enum SubtitleOverlayFrame {
    static let defaultsKey = "sidekey.translation.subtitleFrame"
    /// The first size: five lines of pairs, as the original overlay.
    static let defaultSize = NSSize(width: 760, height: 190)
    /// The smallest box that still holds its controls, a problem's message
    /// and its button (checked by offscreen renders at this size).
    static let minimumSize = NSSize(width: 480, height: 150)
    /// The transparent band around the box, where its shadow falls.
    static let margin: CGFloat = 10
    /// The overlay starts this far above the bottom of the visible frame.
    static let bottomInset: CGFloat = 72

    /// A display: its stable identity (`NSScreen.sidekeyDisplayUUID`) and
    /// visible frame.
    struct Display: Equatable {
        var id: String?
        var frame: NSRect

        init(id: String?, frame: NSRect) {
            self.id = id
            self.frame = frame
        }

        @MainActor init(_ screen: NSScreen) {
            self.init(id: screen.sidekeyDisplayUUID, frame: screen.visibleFrame)
        }
    }

    /// What is remembered: the frame relative to the visible frame of the
    /// display it was left on, with that display's identity. Coordinates
    /// alone are ambiguous: after unplugging a display another one can take
    /// its origin. Without an identity the frame is global (`display` nil).
    struct Saved: Equatable {
        var display: String?
        var frame: NSRect
    }

    typealias Handle = PanelResizeHandle

    /// The usual place: centred at the bottom of `screen`, `size` clamped to it.
    static func defaultFrame(size: NSSize = defaultSize, on screen: NSRect) -> NSRect {
        let width = max(min(size.width, screen.width - 32), min(minimumSize.width, screen.width))
        let height = max(min(size.height, screen.height - 48), min(minimumSize.height, screen.height))
        let y = min(screen.minY + bottomInset, screen.maxY - height)
        return NSRect(x: (screen.midX - width / 2).rounded(), y: max(screen.minY, y), width: width, height: height)
    }

    /// The frame kept inside `screen`: no larger than it, every edge on it.
    static func clamped(_ frame: NSRect, to screen: NSRect) -> NSRect {
        let width = min(max(frame.width, min(minimumSize.width, screen.width)), screen.width)
        let height = min(max(frame.height, min(minimumSize.height, screen.height)), screen.height)
        let x = min(max(frame.minX, screen.minX), screen.maxX - width)
        let y = min(max(frame.minY, screen.minY), screen.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// The display a frame belongs to: the one holding its centre, otherwise
    /// the one it overlaps most; nil when it is on none of them.
    static func screen(for frame: NSRect, among screens: [NSRect]) -> NSRect? {
        let centre = NSPoint(x: frame.midX, y: frame.midY)
        if let holding = screens.first(where: { $0.contains(centre) }) { return holding }
        let overlaps = screens.map { ($0, $0.intersection(frame)) }.filter { !$0.1.isNull && $0.1.width * $0.1.height > 0 }
        return overlaps.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }?.0
    }

    /// Where the overlay opens: the saved frame at the same place on the
    /// same display, kept inside it; the saved size at the usual place on
    /// `fallback` when that display is gone; the default frame when nothing
    /// was saved. A frame saved without a display identity goes by its
    /// coordinates (the display holding or overlapping it).
    static func restored(saved: Saved?, displays: [Display], fallback: NSRect) -> NSRect {
        guard let saved, saved.frame.width > 0, saved.frame.height > 0,
              saved.frame.width.isFinite, saved.frame.height.isFinite else {
            return defaultFrame(on: fallback)
        }
        if let id = saved.display {
            guard let display = displays.first(where: { $0.id == id }) else {
                return defaultFrame(size: saved.frame.size, on: fallback)
            }
            let frame = saved.frame.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
            return clamped(frame, to: display.frame)
        }
        return restored(saved: saved.frame, screens: displays.map(\.frame), fallback: fallback)
    }

    /// `restored` by coordinates only.
    static func restored(saved: NSRect?, screens: [NSRect], fallback: NSRect) -> NSRect {
        guard let saved, saved.width > 0, saved.height > 0, saved.width.isFinite, saved.height.isFinite else {
            return defaultFrame(on: fallback)
        }
        guard let screen = screen(for: saved, among: screens) else {
            return defaultFrame(size: saved.size, on: fallback)
        }
        return clamped(saved, to: screen)
    }

    /// What to remember for `frame`: its display (the one holding its centre
    /// or overlapping it most) and its place relative to that display.
    static func saved(_ frame: NSRect, among displays: [Display]) -> Saved {
        guard let screen = screen(for: frame, among: displays.map(\.frame)),
              let display = displays.first(where: { $0.frame == screen }), let id = display.id else {
            return Saved(display: nil, frame: frame.integral)
        }
        return Saved(display: id, frame: frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY).integral)
    }

    static func load(from defaults: UserDefaults) -> Saved? {
        guard let value = defaults.dictionary(forKey: defaultsKey), let rect = value["frame"] as? String else { return nil }
        let frame = NSRectFromString(rect)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return Saved(display: value["display"] as? String, frame: frame)
    }

    static func save(_ frame: NSRect, among displays: [Display], to defaults: UserDefaults) {
        let saved = saved(frame, among: displays)
        var value: [String: Any] = ["frame": NSStringFromRect(saved.frame)]
        if let display = saved.display { value["display"] = display }
        defaults.set(value, forKey: defaultsKey)
    }

    static func handle(at point: NSPoint, in size: NSSize) -> Handle? {
        Handle.hit(point, in: size, margin: margin)
    }

    /// Keep the opposite edges fixed, including after hitting a size limit.
    static func resized(_ start: NSRect, handle: Handle, by delta: CGVector, within screen: NSRect) -> NSRect {
        PanelResize(handle: handle, start: start, pointer: .zero, screen: screen)
            .frame(at: CGPoint(x: delta.dx, y: delta.dy), minimum: minimumSize, maximumHeight: screen.height)
    }

    /// `start` moved by `delta`, kept on the display the pointer is on.
    static func moved(_ start: NSRect, by delta: CGVector, within screen: NSRect) -> NSRect {
        clamped(start.offsetBy(dx: delta.dx, dy: delta.dy), to: screen)
    }
}

/// Moves and resizes the subtitle overlay from the panel's own events: the
/// overlay floats over a video in another app, its panel is never key, and a
/// SwiftUI drag would lose the first press there (the same bridge that drops
/// × clicks, docs/bugs/2026-09-04-island-answer-close-first-mouse.md). The
/// window always gets the event. A press on a control (the language menus,
/// Stop, ×, a fix button) is left to the control.
// WHY: .project-docs/decisions/2026-11-25-subtitle-overlay-move-resize-scroll.md
@MainActor
final class SubtitleOverlayFrameTracker: NSResponder {
    /// Only the subtitle overlay moves this way; the text palette keeps
    /// AppKit's own behaviour.
    var isEnabled = false {
        didSet { if !isEnabled { cancel() } }
    }
    /// Where controls are, so a press there is theirs.
    weak var hitTargets: SubtitleOverlayHitTargets?
    /// The visible frames of the displays, and the one under a point.
    var screens: () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }
    /// A move or resize ended: the frame to remember.
    var didFinish: (NSRect) -> Void = { _ in }

    private enum Drag { case move, resize(SubtitleOverlayFrame.Handle) }
    private var drag: Drag?
    private var startFrame = NSRect.zero
    private var startPoint = NSPoint.zero
    var resizeHint: PanelResizeHint? { hitTargets?.resizeHint }
    var setCursor: (NSCursor) -> Void = { $0.set() }
    private var resizeCursor: NSCursor?

    /// True while a move or resize is in progress.
    var isTracking: Bool { drag != nil }

    func cancel() {
        drag = nil
        showGrip(nil)
    }

    /// Handles a mouse event aimed at the overlay's frame; true when consumed.
    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard isEnabled else { return false }
        switch event.type {
        case .leftMouseDown:
            if drag != nil { cancel() }
            let point = event.locationInWindow
            guard !event.modifierFlags.contains(.control), !isControl(point, in: window) else {
                showGrip(nil)
                return false
            }
            if let handle = SubtitleOverlayFrame.handle(at: point, in: window.frame.size) {
                drag = .resize(handle)
                showGrip(handle, at: point)
            } else {
                showGrip(nil)
                guard NSRect(origin: .zero, size: window.frame.size).contains(point) else { return false }
                drag = .move
            }
            startFrame = window.frame
            startPoint = window.convertPoint(toScreen: point)
            return true
        case .leftMouseDragged, .leftMouseUp:
            guard let drag else { return false }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let delta = CGVector(dx: point.x - startPoint.x, dy: point.y - startPoint.y)
            let screens = screens()
            let frame: NSRect
            switch drag {
            case .move:
                let screen = screens.first { $0.contains(point) }
                    ?? SubtitleOverlayFrame.screen(for: startFrame, among: screens) ?? startFrame
                // A plain click must not expand a compact setup panel.
                frame = point == startPoint ? startFrame : SubtitleOverlayFrame.moved(startFrame, by: delta, within: screen)
            case .resize(let handle):
                let screen = SubtitleOverlayFrame.screen(for: startFrame, among: screens) ?? startFrame.union(window.frame)
                frame = SubtitleOverlayFrame.resized(startFrame, handle: handle, by: delta, within: screen)
            }
            if frame != window.frame { window.setFrame(frame, display: true) }
            if event.type == .leftMouseUp {
                self.drag = nil
                if window.frame != startFrame { didFinish(window.frame) }
                hover(at: window.convertPoint(fromScreen: point), in: window)
            }
            return true
        case .mouseMoved, .cursorUpdate:
            hover(at: event.locationInWindow, in: window)
            return false
        default:
            return false
        }
    }

    // A non-key panel may receive tracking events while macOS still
    // displays the foreground app's cursor. The grip stays visible either way.
    func install(on view: NSView) {
        view.window?.acceptsMouseMovedEvents = true
        view.addTrackingArea(NSTrackingArea(rect: .zero,
                                            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard let window = resizeHint?.window else { return }
        let point = event.windowNumber == window.windowNumber
            ? event.locationInWindow : window.mouseLocationOutsideOfEventStream
        hover(at: point, in: window)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        if drag == nil { showGrip(nil) }
    }

    private func isControl(_ point: NSPoint, in window: NSWindow) -> Bool {
        hitTargets?.isControl(at: point, in: window) == true
    }

    private func hover(at point: CGPoint, in window: NSWindow) {
        guard isEnabled, drag == nil else { return }
        guard let handle = SubtitleOverlayFrame.handle(at: point, in: window.frame.size),
              !isControl(point, in: window) else {
            showGrip(nil)
            return
        }
        showGrip(handle, at: point)
    }

    private func showGrip(_ handle: SubtitleOverlayFrame.Handle?, at point: CGPoint = .zero) {
        if let hint = resizeHint {
            hint.show(handle, at: hint.convert(point, from: nil), pressed: handle != nil && drag != nil)
        }
        if let handle {
            let cursor = handle.cursor
            resizeCursor = cursor
            setCursor(cursor)
        } else if let previous = resizeCursor {
            resizeCursor = nil
            if NSCursor.current === previous { setCursor(.arrow) }
        }
    }
}
