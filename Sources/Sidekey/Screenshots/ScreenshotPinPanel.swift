import AppKit
import Combine

/// A reference for another app. Only the edited pixels belong to this window.
@MainActor
final class ScreenshotPinPanel: NSPanel, NSWindowDelegate {
    var onClose: ((ScreenshotPinPanel) -> Void)?
    private let screenshotProtected: @MainActor () -> Bool
    private var protection: AnyCancellable?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(image: CGImage, selection: CGRect, screen: CGRect, longCapture: Bool,
         protected: @escaping @MainActor () -> Bool = { PrivacyPreferences.shared.screenshotProtectionEnabled }) {
        self.screenshotProtected = protected
        let size = Self.initialSize(selection.size, screen: screen, longCapture: longCapture)
        super.init(contentRect: CGRect(origin: screen.origin, size: size),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Shot"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        delegate = self

        let picture = PinnedImageView(frame: CGRect(origin: .zero, size: selection.size))
        picture.image = NSImage(cgImage: image, size: selection.size)
        picture.setAccessibilityLabel("Pinned screenshot")
        picture.setAccessibilityHelp("Drag to move. Resize from an edge. Close with the window’s close button.")
        if longCapture {
            // Keep stitched instructions at their original point size, starting at the top left.
            let scroll = NSScrollView(frame: CGRect(origin: .zero, size: size))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = picture
            contentView = scroll
            picture.scroll(NSPoint(x: 0, y: max(0, selection.height - scroll.contentSize.height)))
        } else {
            picture.imageScaling = .scaleProportionallyUpOrDown
            contentView = picture
            contentAspectRatio = size
        }
        setContentSize(size)
        setFrameOrigin(Self.origin(for: frame.size, selection: selection, screen: screen))
        refreshProtection()
        protection = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshProtection() }
    }

    // A capture can start before the settings notification reaches the main queue.
    @discardableResult
    func refreshProtection() -> Bool {
        let enabled = screenshotProtected()
        let mode: NSWindow.SharingType = enabled ? .none : .readOnly
        if sharingType != mode { sharingType = mode }
        return enabled
    }

    func windowWillClose(_ notification: Notification) {
        protection = nil
        contentView = nil
        onClose?(self)
        onClose = nil
    }

    static func initialSize(_ crop: CGSize, screen: CGRect, longCapture: Bool) -> CGSize {
        let width = screen.width * 0.55, height = screen.height * 0.75
        let scale = longCapture ? 1 : min(1, width / crop.width, height / crop.height)
        return CGSize(width: max(96, min(width, crop.width * scale)),
                      height: max(32, min(height, crop.height * scale)))
    }

    static func origin(for frame: CGSize, selection: CGRect, screen: CGRect) -> CGPoint {
        CGPoint(x: max(screen.minX, min(selection.minX, screen.maxX - frame.width)),
                y: max(screen.minY, min(selection.maxY, screen.maxY) - frame.height))
    }
}

@MainActor
private final class PinnedImageView: NSImageView {
    private var hover: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private var dragging = false { didSet { needsDisplay = true } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hover = area
    }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {
        dragging = true
        defer { dragging = false }
        window?.performDrag(with: event)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hovered || dragging else { return }
        NSColor.controlAccentColor.withAlphaComponent(dragging ? 1 : 0.65).setStroke()
        let outline = NSBezierPath(rect: visibleRect.insetBy(dx: 1, dy: 1))
        outline.lineWidth = 2
        outline.stroke()
    }
}
