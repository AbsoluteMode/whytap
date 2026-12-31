import AppKit

/// A separate non-key window leaves the editor, its caret and the space
/// between the preview and the ring untouched.
@MainActor
final class AgentAttachmentStrip: NSPanel {
    private static let gap: CGFloat = 6
    private static let height: CGFloat = 46
    private let scroll = NSScrollView()
    private let row = NSView()
    private var tiles: [AgentAttachmentTile] = []
    private var focusedID: UUID?
    var remove: (UUID) -> Void = { _ in }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        acceptsMouseMovedEvents = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.contentView.clipsToBounds = true
        scroll.documentView = row
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        contentView = scroll
    }

    static func adjustedField(_ field: CGRect, in area: CGRect) -> CGRect {
        // Reserve only the missing space at a top corner. Neither Edge
        // preferences nor the original field frame change.
        field.offsetBy(dx: 0, dy: min(0, area.maxY - height - gap - 2 - field.maxY))
    }

    static func placement(width: CGFloat, field: CGRect, ring: CGRect, in area: CGRect) -> CGRect {
        let width = min(width, field.width)
        let y = field.maxY + gap
        var left = area.minX
        var right = area.maxX
        let start = field.minX + 13
        // At the top, the strip and the ring share a line.
        if y < ring.maxY, y + height > ring.minY {
            // The 6 pt gap above the field is internal to the composer.
            // At the ring leave the same space as the field itself. The
            // last tile's remove button reaches one point inside its frame.
            let clearance = EdgeInputLayout.gap - AgentAttachmentTile.inset
            let before = ring.minX - clearance - left
            let after = right - ring.maxX - clearance
            if start + width <= ring.minX - clearance || (start < ring.midX && before >= min(width, after)) {
                right = ring.minX - clearance
            } else {
                left = ring.maxX + clearance
            }
        }
        let w = min(width, max(0, right - left))
        return CGRect(x: max(left, min(start, right - w)), y: y, width: w, height: height)
    }

    func update(_ items: [AgentComposerAttachments.Item], field: CGRect, ring: CGRect, in area: CGRect) {
        var previous = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
        let appended = items.last.map { previous[$0.id] == nil } ?? false
        let oldErrors = Set(tiles.filter(\.hasError).map(\.id))
        var x: CGFloat = 0
        tiles = items.map { item in
            let tile = previous.removeValue(forKey: item.id) ?? AgentAttachmentTile(id: item.id)
            if tile.superview == nil {
                tile.onRemove = { [weak self] id in self?.remove(id) }
                row.addSubview(tile)
            }
            tile.configure(item.state, x: x)
            x = tile.frame.maxX + 3
            return tile
        }
        for tile in previous.values { tile.removeFromSuperview() }
        if !tiles.contains(where: { $0.id == focusedID }) { focusedID = nil }
        guard let last = tiles.last else { return }
        let target = Self.placement(width: last.frame.maxX, field: field, ring: ring, in: area)
        row.frame.size = CGSize(width: last.frame.maxX, height: target.height)
        if frame != target { setFrame(target, display: false) }
        if let error = tiles.first(where: { $0.hasError && !oldErrors.contains($0.id) }) {
            row.scrollToVisible(error.frame)
        } else if appended {
            row.scrollToVisible(last.frame)
        }
    }

    func revealError() {
        guard let error = tiles.first(where: \.hasError) else { return }
        row.scrollToVisible(error.frame)
        NSAccessibility.post(element: error, notification: .valueChanged)
    }

    func clearFocus() {
        focusedID = nil
        for tile in tiles { tile.keyboardFocused = false }
    }

    /// Tab walks the remove actions while the real field keeps first responder.
    /// Typing, clicking the text or leaving the list returns to normal editing.
    func handle(_ command: Selector) -> Bool {
        guard !tiles.isEmpty else { return false }
        let index = tiles.firstIndex { $0.id == focusedID }
        let next: Int
        switch command {
        case #selector(NSResponder.insertTab(_:)):
            next = (index ?? -1) + 1
        case #selector(NSResponder.insertBacktab(_:)):
            next = (index ?? tiles.count) - 1
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
             #selector(NSResponder.insertNewline(_:)):
            guard let focusedID else { return false }
            clearFocus()
            remove(focusedID)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            guard index != nil else { return false }
            clearFocus()
            return true
        default:
            clearFocus()
            return false
        }
        clearFocus()
        if tiles.indices.contains(next) {
            let tile = tiles[next]
            focusedID = tile.id
            tile.keyboardFocused = true
            row.scrollToVisible(tile.frame)
            NSAccessibility.post(element: tile, notification: .focusedUIElementChanged)
        }
        return true
    }
}

@MainActor
final class AgentAttachmentTile: NSButton {
    let id: UUID
    var onRemove: (UUID) -> Void = { _ in }
    var keyboardFocused = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private(set) var hovered = false
    private var overButton = false
    private var preview: NSImage?
    private var message: String?
    private var spinner: NSProgressIndicator?
    static let inset: CGFloat = 1
    private var face: CGRect { CGRect(x: Self.inset, y: 1, width: bounds.width - 12, height: 44) }
    private var button: CGRect { CGRect(x: face.maxX - 12, y: face.midY - 11, width: 22, height: 22) }
    var showsRemove: Bool { hovered || keyboardFocused }
    var hasError: Bool { message != nil }

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        focusRingType = .none
        target = self
        action = #selector(removeItem)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func removeItem() { onRemove(id) }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        removeItem()
        return true
    }

    func configure(_ state: AgentComposerAttachments.State, x: CGFloat) {
        if frame.width > 0 {
            frame.origin.x = x
            if spinner == nil { return }
            if case .pending = state { return }
        }
        spinner?.removeFromSuperview()
        spinner = nil
        switch state {
        case .pending:
            let progress = NSProgressIndicator()
            progress.style = .spinning
            progress.controlSize = .small
            progress.appearance = NSAppearance(named: .darkAqua)
            progress.frame = NSRect(x: 20, y: 15, width: 16, height: 16)
            addSubview(progress)
            progress.startAnimation(nil)
            spinner = progress
            setAccessibilityLabel("Cancel loading attachment")
        case .failed(let reason):
            message = reason
            setAccessibilityLabel("Dismiss attachment error. " + reason)
        case .ready(let file, let image):
            preview = image.map { NSImage(cgImage: $0, size: .zero) }
            setAccessibilityLabel("Remove " + file.name)
        }
        frame = CGRect(x: x, y: 0, width: message == nil ? 66 : 220, height: 46)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { pointer(convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { pointer(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { pointer(nil) }

    func pointer(_ point: CGPoint?) {
        hovered = isEnabled && point != nil
        overButton = point.map { button.contains($0) } ?? false
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled, showsRemove, button.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: face, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor(white: 0.08, alpha: 0.94).setFill()
        face.fill()
        if let preview {
            let size = preview.size
            let scale = max(face.width / size.width, face.height / size.height)
            let w = size.width * scale, h = size.height * scale
            preview.draw(in: CGRect(x: face.midX - w / 2, y: face.midY - h / 2, width: w, height: h),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let message {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.white
            ]
            var rect = face.insetBy(dx: 13, dy: 2)
            let height = ceil((message as NSString).boundingRect(with: rect.size,
                options: .usesLineFragmentOrigin, attributes: attributes).height)
            rect.origin.y = floor(face.midY - height / 2)
            (message as NSString).draw(in: rect, withAttributes: attributes)
        } else if spinner == nil {
            let icon = NSImage(systemSymbolName: "doc.text.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white]))
            icon?.draw(in: face.insetBy(dx: 14, dy: 9), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        (keyboardFocused ? NSColor.keyboardFocusIndicatorColor :
            NSColor.white.withAlphaComponent(showsRemove ? 0.86 : 0.48)).setStroke()
        shape.lineWidth = keyboardFocused ? 2 : 0.8
        shape.stroke()
        guard showsRemove else { return }
        let circle = NSBezierPath(ovalIn: button.insetBy(dx: 2, dy: 2))
        NSColor(white: isHighlighted ? 0.52 : overButton ? 0.29 : 0.07, alpha: 0.96).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.54).setStroke()
        circle.lineWidth = 0.65
        circle.stroke()
        let mark = NSBezierPath()
        for sign: CGFloat in [-1, 1] {
            mark.move(to: CGPoint(x: button.midX - 3, y: button.midY - 3 * sign))
            mark.line(to: CGPoint(x: button.midX + 3, y: button.midY + 3 * sign))
        }
        NSColor.white.setStroke()
        mark.lineWidth = 1.4
        mark.lineCapStyle = .round
        mark.stroke()
    }
}
