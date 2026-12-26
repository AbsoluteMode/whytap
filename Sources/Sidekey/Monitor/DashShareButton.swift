import AppKit
import SwiftUI
import WhytapCaseKit

/// A drag offers the same local link to URL-aware and plain-text editors.
/// No report, file path, task text or executable markup travels with it.
@MainActor
enum DashTransfer {
    static func item(_ link: DashLink) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(link.string, forType: .string)
        item.setString(link.string, forType: .URL)
        return item
    }

    @discardableResult
    static func copy(_ link: DashLink, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([item(link)])
    }
}

struct DashShareButton: View {
    let link: DashLink
    let title: String
    let ink: Color

    var body: some View {
        DashLinkControl(link: link, label: title, ink: ink).frame(width: 24, height: 22)
    }
}

private struct DashLinkControl: NSViewRepresentable {
    let link: DashLink
    let label: String
    let ink: Color

    func makeNSView(context: Context) -> DashLinkButton { DashLinkButton() }

    func updateNSView(_ button: DashLinkButton, context: Context) {
        button.configure(link: link, label: label, ink: NSColor(ink), enabled: context.environment.isEnabled)
    }
}

/// A native drag source is shared by SwiftUI task rows and the AppKit title bar.
/// Separating mouse-up from drag initiation prevents a cancelled drag from
/// overwriting the user's clipboard. Only an explicit click writes to it.
@MainActor
final class DashLinkButton: NSButton, NSDraggingSource {
    private(set) var link: DashLink?
    private var ink = NSColor.labelColor
    private var hoverArea: NSTrackingArea?
    private var hovering = false { didSet { needsDisplay = true } }
    private var press: NSPoint?
    private var clearFeedback: Task<Void, Never>?
    private(set) var copied = false { didSet { needsDisplay = true } }
    var copyLink: (DashLink) -> Bool = { DashTransfer.copy($0, to: .general) }
    var startDrag: ((NSDraggingItem, NSEvent) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(copyAction)
        identifier = .init("dash.share")
        setAccessibilityIdentifier("dash.share")
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 22) }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(link: DashLink?, label: String, ink: NSColor = .labelColor, enabled: Bool = true) {
        if link != self.link || !enabled {
            cancelPress()
            clearFeedback?.cancel()
            copied = false
        }
        self.link = link
        self.ink = ink
        isEnabled = enabled && link != nil
        let name = link?.boardID == nil ? "handoff" : "Dash"
        toolTip = "Drag the \(name) link to a chat or click to copy"
        setAccessibilityLabel("Copy \(name) link for \(label)")
        setAccessibilityHelp(toolTip)
        needsDisplay = true
    }

    @objc private func copyAction() {
        guard isEnabled, let link, copyLink(link) else { return }
        copied = true
        clearFeedback?.cancel()
        clearFeedback = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { self?.copied = false }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelPress()
        hovering = false
        super.viewWillMove(toWindow: newWindow)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovering || isHighlighted || copied) {
            ink.withAlphaComponent(isHighlighted ? 0.24 : 0.13).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let symbol = copied ? "checkmark" : "link"
        let weight = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let config = weight.applying(.init(paletteColors: [ink]))
        if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let origin = NSPoint(x: (bounds.midX - glyph.size.width / 2).rounded(),
                                 y: (bounds.midY - glyph.size.height / 2).rounded())
            let opacity: CGFloat = isEnabled ? (isHighlighted ? 0.6 : hovering || copied ? 1 : 0.78) : 0.35
            glyph.draw(in: NSRect(origin: origin, size: glyph.size), from: .zero, operation: .sourceOver,
                       fraction: opacity, respectFlipped: true, hints: nil)
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            if !event.isARepeat { performClick(nil) }
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, link != nil else { return }
        press = event.locationInWindow
        highlight(true)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        cancelPress()
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { copyAction() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, isEnabled, let link else { return }
        let p = event.locationInWindow
        guard hypot(p.x - press.x, p.y - press.y) >= 4 else { return }
        cancelPress()
        let drag = NSDraggingItem(pasteboardWriter: DashTransfer.item(link))
        let icon = NSImage(systemSymbolName: "link.circle.fill", accessibilityDescription: "Dash link")?
            .withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor]))
        let here = convert(p, from: nil)
        drag.setDraggingFrame(NSRect(x: here.x - 14, y: here.y - 14, width: 28, height: 28), contents: icon)
        if let startDrag { startDrag(drag, event) }
        else { beginDraggingSession(with: [drag], event: event, source: self) }
    }

    override func cancelOperation(_ sender: Any?) {
        if press != nil { cancelPress() }
        else { super.cancelOperation(sender) }
    }

    private func cancelPress() {
        press = nil
        highlight(false)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
