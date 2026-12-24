import AppKit

// WHY: .project-docs/decisions/2026-12-16-floating-todo.md
struct TodoResizeHandle: OptionSet {
    let rawValue: Int
    static let left = Self(rawValue: 1)
    static let right = Self(rawValue: 2)
    static let bottom = Self(rawValue: 4)
    static let top = Self(rawValue: 8)

    /// Stay inside the 12 pt content padding. A corner extends along both
    /// adjacent edges, never into the close button, History or scroll bar.
    static func hit(_ point: CGPoint, in size: CGSize) -> Self? {
        let x = min(point.x, size.width - point.x)
        let y = min(point.y, size.height - point.y)
        guard x >= 0, y >= 0, min(x, y) <= 11 else { return nil }
        var edges = Self()
        if x <= 26 { edges.insert(point.x < size.width / 2 ? .left : .right) }
        if y <= 26 { edges.insert(point.y < size.height / 2 ? .bottom : .top) }
        return edges
    }

    @MainActor var cursor: NSCursor {
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition
            switch self {
            case .left: position = .left
            case .right: position = .right
            case .top: position = .top
            case .bottom: position = .bottom
            case [.top, .left]: position = .topLeft
            case [.top, .right]: position = .topRight
            case [.bottom, .left]: position = .bottomLeft
            default: position = .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        if self == .left || self == .right { return .resizeLeftRight }
        if self == .bottom || self == .top { return .resizeUpDown }
        let symbol = contains(.left) == contains(.top)
            ? "arrow.up.left.and.arrow.down.right" : "arrow.up.right.and.arrow.down.left"
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return .crosshair }
        return NSCursor(image: image, hotSpot: CGPoint(x: image.size.width / 2, y: image.size.height / 2))
    }
}

/// Screen coordinates keep the opposite edges fixed as the window origin
/// moves. Recompute from mouse-down even after crossing a size limit.
struct TodoPanelResize {
    let handle: TodoResizeHandle
    let start: CGRect
    let pointer: CGPoint
    let screen: CGRect

    func frame(at point: CGPoint, minimum: CGSize, maximumHeight: CGFloat) -> CGRect {
        let dx = point.x - pointer.x
        let dy = point.y - pointer.y
        let w = min(start.width, minimum.width)
        let h = min(start.height, minimum.height)
        var x = start.minX, right = start.maxX, y = start.minY, top = start.maxY
        if handle.contains(.left) { x = min(right - w, max(screen.minX, x + dx)) }
        if handle.contains(.right) { right = max(x + w, min(screen.maxX, right + dx)) }
        if handle.contains(.bottom) { y = min(top - h, max(screen.minY, top - maximumHeight, y + dy)) }
        if handle.contains(.top) { top = max(y + h, min(screen.maxY, y + maximumHeight, top + dy)) }
        return CGRect(x: x, y: y, width: right - x, height: top - y)
    }
}

/// The indicator lives in the existing gutter. Tracking it independently
/// keeps hover feedback visible while another app has focus.
/// WHY: .project-docs/decisions/2026-12-16-floating-todo.md
final class TodoResizeHint: NSView {
    private(set) var handle: TodoResizeHandle?
    private(set) var pressed = false
    private var point = CGPoint.zero
    private var grabSize = CGSize.zero
    private let grip = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grip.lineCap = .round
        grip.fillColor = nil
        grip.shadowOffset = .zero
        grip.shadowRadius = 3.5
        grip.shadowColor = NSColor.white.cgColor
        grip.strokeColor = NSColor.white.cgColor
        grip.opacity = 0
        layer?.addSublayer(grip)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        if let handle { drawGrip(handle, animated: false) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard let panel = window as? TodoFloatingPanel else { return }
        let location = event.windowNumber == panel.windowNumber ? event.locationInWindow : panel.mouseLocationOutsideOfEventStream
        panel.hoverGrip(at: location)
    }
    override func mouseExited(with event: NSEvent) {
        (window as? TodoFloatingPanel)?.hoverGrip(at: nil)
    }

    func show(_ handle: TodoResizeHandle?, at location: CGPoint, pressed: Bool) {
        let changed = self.handle != handle || self.pressed != pressed
        guard changed || (handle != nil && point != location) else { return }
        point = location
        grabSize = bounds.size
        self.handle = handle
        self.pressed = pressed
        if let handle { drawGrip(handle, animated: changed) }
        else { updateOpacity(0) }
    }

    private func updateOpacity(_ value: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.12)
        grip.opacity = value
        CATransaction.commit()
    }

    private func drawGrip(_ handle: TodoResizeHandle, animated: Bool) {
        guard !bounds.isEmpty else { return }
        // Project the pointer onto a rounded corner with two straight arms.
        // Trim one continuous stroke so the grip wraps the bend without
        // jumping when the cursor switches from horizontal to diagonal.
        let left = handle.contains(.left) || (!handle.contains(.right) && point.x < bounds.midX)
        let bottom = handle.contains(.bottom) || (!handle.contains(.top) && point.y < bounds.midY)
        let w = bounds.width, h = bounds.height
        let radius = IslandDropModeControl.detachedPanelCornerRadius
        let inset: CGFloat = 5, r = radius - inset
        // During drag the grip follows the resizing frame, even at a size limit.
        let x = (left ? point.x : grabSize.width - point.x) - radius
        let y = (bottom ? point.y : grabSize.height - point.y) - radius
        let arc = r * .pi / 2
        let center = x >= 0 ? w - x : y >= 0 ? w + arc + y : w + r * atan2(-x, -y)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: w + radius, y: inset))
        path.addArc(tangent1End: CGPoint(x: inset, y: inset),
                    tangent2End: CGPoint(x: inset, y: radius + h), radius: r)
        path.addLine(to: CGPoint(x: inset, y: radius + h))
        var transform = CGAffineTransform(translationX: left ? 0 : w, y: bottom ? 0 : h)
            .scaledBy(x: left ? 1 : -1, y: bottom ? 1 : -1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grip.path = path.copy(using: &transform)
        grip.strokeStart = (center - 17) / (w + arc + h)
        grip.strokeEnd = (center + 17) / (w + arc + h)
        grip.lineWidth = pressed ? 3.5 : 2.5
        grip.shadowOpacity = pressed ? 0.9 : 0.65
        CATransaction.commit()
        if animated { updateOpacity(pressed ? 1 : 0.85) }
    }
}
