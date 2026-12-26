import AppKit

/// The underlying app must keep receiving the user's scroll events. Shot's
/// keyboard handler owns Return and Escape while this non-key panel is shown.
@MainActor
final class ScreenshotScrollPanel: NSPanel {
    private let statusLabel = NSTextField(labelWithString: "Scroll slowly")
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
        // Keep the same frames throughout capture. Use narrower controls in a
        // side strip rather than stacking the count above the buttons.
        let icons = rect.width < 288
        let buttonWidth: CGFloat = icons ? 28 : 62
        let gap: CGFloat = icons ? 2 : 6
        let start = rect.width - (icons ? 6 : 8) - 2 * buttonWidth - gap
        let inset: CGFloat = icons ? 6 : 12
        statusLabel.font = .monospacedDigitSystemFont(ofSize: rect.width < 200 ? 11 : 13, weight: .medium)
        statusLabel.maximumNumberOfLines = 1
        statusLabel.cell?.usesSingleLineMode = true
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isSelectable = false
        statusLabel.sizeToFit()
        let height = statusLabel.frame.height
        statusLabel.frame = CGRect(x: inset, y: floor((rect.height - height) / 2),
                                   width: start - inset - gap, height: height)
        surface.addSubview(statusLabel)

        for (offset, button) in [cancel, done].enumerated() {
            button.frame = CGRect(x: start + CGFloat(offset) * (buttonWidth + gap), y: (rect.height - 30) / 2,
                                  width: buttonWidth, height: 30)
            button.bezelStyle = .inline
            button.isBordered = false
            button.focusRingType = .exterior
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.target = self
            button.setAccessibilityLabel(button.title)
            if icons {
                button.image = NSImage(systemSymbolName: button === done ? "checkmark" : "xmark",
                                       accessibilityDescription: button.title)
                button.imagePosition = .imageOnly
                button.title = ""
            }
            surface.addSubview(button)
        }
        cancel.action = #selector(cancelPressed)
        cancel.setAccessibilityHelp("Discard the scrolling capture")
        done.action = #selector(donePressed)
        done.isPrimaryAction = true
        done.setAccessibilityHelp("Open the stitched screenshot in the editor")
        done.isEnabled = false
    }

    func update(status: ScreenshotScrollStatus, canFinish: Bool, busy: Bool) {
        let text = status.text(compact: statusLabel.frame.width < Self.fullStatusWidth)
        if statusLabel.stringValue != text {
            statusLabel.stringValue = text
            statusLabel.setAccessibilityLabel(status.text())
        }
        let enabled = canFinish && !busy
        if done.isEnabled != enabled { done.isEnabled = enabled }
    }

    @objc private func donePressed() { if done.isEnabled { onDone() } }
    @objc private func cancelPressed() { onCancel() }

    private static let fullStatusWidth: CGFloat = 256

    /// Prefer a free strip above or below the crop, then either side.
    static func placement(selection: CGRect, visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(412, area.width)
        let height: CGFloat = 48
        let x = min(max(round(selection.midX - width / 2), area.minX), area.maxX - width)
        let below = selection.minY - 8 - height
        let above = selection.maxY + 8
        if below >= area.minY || above + height <= area.maxY {
            return CGRect(x: x, y: below >= area.minY ? below : above, width: width, height: height)
        }
        let left = selection.minX - area.minX, right = area.maxX - selection.maxX
        let sideWidth = min(width, max(left, right) - 4)
        if sideWidth >= 176 {
            let y = min(max(round(selection.midY - height / 2), area.minY), area.maxY - height)
            return CGRect(x: right >= left ? selection.maxX + 4 : selection.minX - 4 - sideWidth,
                          y: y, width: sideWidth, height: height)
        }
        // Full-screen and near-full-screen crops have no free strip. Keep the
        // center available for scrolling. ScreenCaptureKit excludes the panel.
        return CGRect(x: right >= left ? area.maxX - width : area.minX,
                      y: area.maxY - selection.maxY > selection.minY - area.minY ? area.maxY - height : area.minY,
                      width: width, height: height)
    }
}
