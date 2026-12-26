import AppKit

/// The underlying app must keep receiving the user's scroll events. Shot's
/// keyboard handler owns Return and Escape while this non-key panel is shown.
@MainActor
final class ScreenshotScrollPanel: NSPanel {
    private let statusLabel = NSTextField(wrappingLabelWithString: "Scroll down slowly")
    private let done = ScreenshotToolbarButton(title: "Done", target: nil, action: nil)
    private let cancel = ScreenshotToolbarButton(title: "Cancel", target: nil, action: nil)
    private let onDone: () -> Void
    private let onCancel: () -> Void

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(selection: CGRect, visibleFrame: CGRect, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDone = onDone
        self.onCancel = onCancel
        let rect = Self.placement(selection: selection, visibleFrame: visibleFrame)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier("ScreenshotScrollPanel")
        title = "Scrolling screenshot"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .screenSaver
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none

        let surface = NSView(frame: CGRect(origin: .zero, size: rect.size))
        contentView = surface
        ScreenshotToolbarSurface.install(in: surface)
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.isSelectable = false
        surface.addSubview(statusLabel)

        let stacked = rect.height > Self.rowHeight
        let start = stacked ? (rect.width - 130) / 2 : rect.width - 138
        let y = stacked ? 8 : (rect.height - 30) / 2
        for (offset, button) in [cancel, done].enumerated() {
            button.frame = CGRect(x: start + CGFloat(offset * 68), y: y, width: 62, height: 30)
            button.bezelStyle = .inline
            button.isBordered = false
            button.focusRingType = .exterior
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.target = self
            button.setAccessibilityLabel(button.title)
            surface.addSubview(button)
        }
        cancel.action = #selector(cancelPressed)
        cancel.setAccessibilityHelp("Discard the scrolling capture")
        done.action = #selector(donePressed)
        done.isPrimaryAction = true
        done.setAccessibilityHelp("Open the stitched screenshot in the editor")
        done.isEnabled = false
        statusLabel.frame.size.width = stacked ? rect.width - 24 : start - 16
        statusLabel.alignment = stacked ? .center : .left
        centerStatus()
    }

    func update(status: String, canFinish: Bool, busy: Bool) {
        if statusLabel.stringValue != status {
            statusLabel.stringValue = status
            centerStatus()
        }
        let enabled = canFinish && !busy
        if done.isEnabled != enabled { done.isEnabled = enabled }
    }

    private func centerStatus() {
        guard let surface = contentView, let cell = statusLabel.cell else { return }
        let stacked = surface.bounds.height > Self.rowHeight
        let center = stacked ? (surface.bounds.height + 36) / 2 : surface.bounds.midY
        let width = statusLabel.frame.width
        let height = ceil(cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: 80)).height)
        statusLabel.frame = CGRect(x: 12, y: floor(center - height / 2), width: width, height: height)
    }

    @objc private func donePressed() { if done.isEnabled { onDone() } }
    @objc private func cancelPressed() { onCancel() }

    private static let rowHeight: CGFloat = 48
    private static func height(for width: CGFloat) -> CGFloat { width >= 338 ? rowHeight : 84 }

    /// Prefer one row above or below the crop. A narrow side strip can hold
    /// the same controls on two rows. Keep a fixed footprint as the count grows.
    static func placement(selection: CGRect, visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(380, area.width)
        let height = Self.height(for: width)
        let x = min(max(round(selection.midX - width / 2), area.minX), area.maxX - width)
        let below = selection.minY - 8 - height
        let above = selection.maxY + 8
        if below >= area.minY || above + height <= area.maxY {
            return CGRect(x: x, y: below >= area.minY ? below : above, width: width, height: height)
        }
        let left = selection.minX - area.minX, right = area.maxX - selection.maxX
        let sideWidth = min(width, max(left, right) - 8)
        if sideWidth >= 172 {
            let sideHeight = Self.height(for: sideWidth)
            let y = min(max(round(selection.midY - sideHeight / 2), area.minY), area.maxY - sideHeight)
            return CGRect(x: right >= left ? selection.maxX + 8 : selection.minX - 8 - sideWidth,
                          y: y, width: sideWidth, height: sideHeight)
        }
        // Full-screen and near-full-screen crops have no free strip. Keep the
        // center available for scrolling. ScreenCaptureKit excludes the panel.
        return CGRect(x: right >= left ? area.maxX - width : area.minX,
                      y: area.maxY - selection.maxY > selection.minY - area.minY ? area.maxY - height : area.minY,
                      width: width, height: height)
    }
}
