import AppKit

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// A child window keeps the counters in place and the gap click-through.
@MainActor
final class TodoCompactNoticePanel: NSPanel {
    private let card: TodoCompactNoticeButton

    init(notice: TodoCompactNotice, owner: NSWindow, choose: @escaping (TodoCompactStatus?) -> Void) {
        card = TodoCompactNoticeButton(notice: notice, choose: choose)
        super.init(contentRect: card.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = owner.level
        collectionBehavior = owner.collectionBehavior
        sharingType = owner.sharingType
        hidesOnDeactivate = false
        animationBehavior = .none
        appearance = owner.appearance
        contentView = card
    }

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    func position(around bar: CGRect, screen: CGRect?) {
        let size = card.size(for: min(266, screen?.width ?? 266))
        var x = (bar.midX - size.width / 2).rounded()
        var y = bar.minY - 9 - size.height
        if let screen {
            x = max(screen.minX, min(x, screen.maxX - size.width))
            if y < screen.minY { y = bar.maxY + 9 }
        }
        setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    func present(under owner: NSWindow) {
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate { alphaValue = 0 }
        owner.addChildWindow(self, ordered: .above)
        if !isVisible { orderFrontRegardless() }
        guard animate else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = 1
        }
    }
}

@MainActor
final class TodoCompactNoticeButton: NSButton {
    private let group: TodoCompactStatus?
    private let status, heading: NSAttributedString
    private let choose: (TodoCompactStatus?) -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private static let textInset: CGFloat = 15

    init(notice: TodoCompactNotice, choose: @escaping (TodoCompactStatus?) -> Void) {
        self.choose = choose
        group = TodoCompactStatus.classify(notice.to)
        status = NSAttributedString(string: notice.currentLabel, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: group?.color ?? NSColor.white])
        heading = NSAttributedString(string: notice.title.split(whereSeparator: \.isWhitespace).joined(separator: " "),
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor(white: 0.98, alpha: 1)])
        super.init(frame: CGRect(x: 0, y: 0, width: 266, height: 60))
        isBordered = false
        focusRingType = .none
        title = ""
        target = self
        action = #selector(openTasks)
        setAccessibilityIdentifier("tasks.compact.notice")
        setAccessibilityLabel("\(status.string). \(heading.string)")
        setAccessibilityHelp("Open Tasks")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func openTasks() { choose(group) }

    func size(for width: CGFloat) -> CGSize {
        let textWidth = width - 2 * Self.textInset
        return CGSize(width: width, height: heading.size().width > textWidth ? 77 : 60)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 17, yRadius: 17)
        NSGradient(starting: NSColor(srgbRed: 0.15, green: 0.16, blue: 0.19, alpha: 1),
                   ending: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1))?.draw(in: plate, angle: 90)
        let emphasized = isEnabled && (hovered || isHighlighted || window?.firstResponder === self)
        NSColor.white.withAlphaComponent(emphasized ? (isHighlighted ? 1 : 0.72) : 0.35).setStroke()
        plate.stroke()

        let x = Self.textInset
        let width = bounds.width - 2 * x
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        status.draw(with: CGRect(x: x, y: 11, width: width, height: 18), options: options)
        heading.draw(with: CGRect(x: x, y: 30, width: width, height: bounds.height - 42), options: options)
    }
}
