import AppKit

/// WindowServer chooses a window before the mouse monitor can turn the island's
/// click-through off. Keep just the open Tasks drawer covered during that gap.
/// The island stays above this child and normally receives the event directly.
@MainActor
final class EdgeTasksPointerPanel: NSPanel {
    private final class Surface: NSView {
        override func draw(_ dirtyRect: NSRect) {
            // Fully transparent pixels pass clicks through, including the corners.
            let radius = IslandDropModeControl.detachedPanelCornerRadius
            NSColor(white: 0, alpha: 0.03).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
    }

    static func covers(_ presentation: EdgePresentation?) -> Bool {
        guard let presentation, presentation.showsIsland, let fan = presentation.fan else { return false }
        return fan.drawerOpen && fan.command == .tasks
    }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        animationBehavior = .none
        hidesOnDeactivate = false
        isMovable = false
        contentView = Surface(frame: CGRect(origin: .zero, size: frame.size))
    }

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func follow(_ island: NSWindow, drawer: CGRect) {
        let visible = drawer.intersection(island.frame)
        guard !visible.isEmpty else { dismiss(); return }
        if frame != visible { setFrame(visible, display: true) }
        if parent !== island {
            level = island.level
            collectionBehavior = island.collectionBehavior
            island.addChildWindow(self, ordered: .below)
        }
        if !isVisible { order(.below, relativeTo: island.windowNumber) }
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        guard let island = parent else { return }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp:
            // Preserve the original sequence and the normal AppKit/SwiftUI hit
            // test. Never post a click back to the system or re-read the cursor.
            let point = island.convertPoint(fromScreen: convertPoint(toScreen: event.locationInWindow))
            if let local = NSEvent.mouseEvent(with: event.type, location: point, modifierFlags: event.modifierFlags,
                timestamp: event.timestamp, windowNumber: island.windowNumber, context: nil, eventNumber: event.eventNumber,
                clickCount: event.clickCount, pressure: event.pressure) {
                island.sendEvent(local)
            }
        case .scrollWheel:
            let point = island.convertPoint(fromScreen: convertPoint(toScreen: event.locationInWindow))
            island.contentView?.hitTest(point)?.scrollWheel(with: event)
        default:
            super.sendEvent(event)
        }
    }
}
