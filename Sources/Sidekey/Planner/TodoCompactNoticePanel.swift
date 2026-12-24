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
    private let heading, before, after: NSAttributedString
    private let choose: (TodoCompactStatus?) -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private static let textInset: CGFloat = 56
    private static let trailing: CGFloat = 12

    init(notice: TodoCompactNotice, choose: @escaping (TodoCompactStatus?) -> Void) {
        self.choose = choose
        group = TodoCompactStatus.classify(notice.to)
        func label(_ status: String?) -> String {
            let text = TodoCompactStatus.displayLabel(status)
            if text.isEmpty { return "No status" }
            return text.contains("_") ? TodoCompactStatus.classify(status)?.title ?? text : text
        }
        heading = NSAttributedString(string: notice.title.split(whereSeparator: \.isWhitespace).joined(separator: " "),
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white])
        before = NSAttributedString(string: label(notice.from),
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        after = NSAttributedString(string: label(notice.to), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: group?.color ?? NSColor.white])
        super.init(frame: CGRect(x: 0, y: 0, width: 266, height: 60))
        isBordered = false
        focusRingType = .none
        title = ""
        target = self
        action = #selector(openTasks)
        setAccessibilityIdentifier("tasks.compact.notice")
        setAccessibilityLabel("\(heading.string). \(before.string) → \(after.string)")
        setAccessibilityHelp("Open Tasks")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func openTasks() { choose(group) }

    func size(for width: CGFloat) -> CGSize {
        let textWidth = width - Self.textInset - Self.trailing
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
        let tint = group?.color ?? .white
        let emphasized = isEnabled && (hovered || isHighlighted || window?.firstResponder === self)
        (emphasized ? tint.withAlphaComponent(isHighlighted ? 1 : 0.72) : NSColor.white.withAlphaComponent(0.42))
            .setStroke()
        plate.stroke()
        drawIcon(at: CGPoint(x: 29, y: bounds.midY))
        let x = Self.textInset
        let width = bounds.width - x - Self.trailing
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        heading.draw(with: CGRect(x: x, y: 11, width: width, height: bounds.height - 42), options: options)
        let y = bounds.height - 27
        // Reserve space for both labels. A short label lends its unused width to the longer one.
        let available = width - 24
        let left = min(ceil(before.size().width), max(available / 2, available - ceil(after.size().width)))
        before.draw(with: CGRect(x: x, y: y, width: left, height: 16), options: options)
        ("→" as NSString).draw(at: CGPoint(x: x + left + 5, y: y - 1), withAttributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        after.draw(with: CGRect(x: x + left + 24, y: y, width: available - left, height: 16), options: options)
    }

    private func drawIcon(at point: CGPoint) {
        let tint = group?.color ?? .white
        let radius: CGFloat = isEnabled && isHighlighted ? 14 : 16
        let opacity: CGFloat = isEnabled && (hovered || isHighlighted) ? 0.27 : 0.13
        tint.withAlphaComponent(opacity).setFill()
        NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                    width: 2 * radius, height: 2 * radius)).fill()
        switch group {
        case .action: TodoCompactButton.drawRequest(at: point)
        case .work: TodoCompactButton.drawActivity(at: point)
        case .review, nil:
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .bold)
                .applying(.init(paletteColors: [tint]))
            let symbol = group == .review ? "checkmark" : "arrow.right"
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let origin = CGPoint(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2)
                image.draw(in: CGRect(origin: origin, size: image.size))
            }
        }
    }
}
