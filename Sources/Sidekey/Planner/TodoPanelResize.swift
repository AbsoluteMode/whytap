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
