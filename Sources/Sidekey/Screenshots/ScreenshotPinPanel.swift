import AppKit
import Combine

/// A reference for another app. Only the edited pixels belong to this window.
@MainActor
final class ScreenshotPinPanel: NSPanel, NSWindowDelegate {
    private static let minimumViewport = CGSize(width: 96, height: 32)
    var onClose: ((ScreenshotPinPanel) -> Void)?
    private let screenshotProtected: @MainActor () -> Bool
    private var protection: AnyCancellable?
    private let initialScreen: CGRect
    private let resizeHint = PinResizeHint(frame: .zero)
    private var resize: PanelResize?
    private var resizeCursor: NSCursor?
    var setCursor: (NSCursor) -> Void = { $0.set() }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(image: CGImage, selection: CGRect, screen: CGRect, longCapture: Bool,
         protected: @escaping @MainActor () -> Bool = { PrivacyPreferences.shared.screenshotProtectionEnabled }) {
        self.screenshotProtected = protected
        initialScreen = screen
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
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        delegate = self

        let picture = PinnedImageView(frame: CGRect(origin: .zero, size: selection.size))
        picture.image = NSImage(cgImage: image, size: selection.size)
        picture.setAccessibilityLabel("Pinned screenshot")
        picture.setAccessibilityHelp("Drag to move. Resize from an edge or corner. Close with the window’s close button.")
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
        contentMinSize = Self.minimumViewport
        setContentSize(size)
        setFrameOrigin(Self.origin(for: frame.size, selection: selection, screen: screen))
        // The grip stays on the viewport when the user scrolls a long instruction.
        if let contentView {
            resizeHint.frame = contentView.bounds
            contentView.addSubview(resizeHint)
            // AppKit resets shadowOpacity on its backing layer. Use the view
            // property so the white grip stays legible over a white document.
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowOffset = .zero
            shadow.shadowBlurRadius = 2.5
            resizeHint.shadow = shadow
            resizeHint.addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: resizeHint, userInfo: nil))
        }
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
        resize = nil
        hoverGrip(at: nil)
        protection = nil
        contentView = nil
        onClose?(self)
        onClose = nil
    }

    func windowDidResize(_ notification: Notification) {
        // NSScrollView tiles its own children and skips ordinary autoresizing.
        if let contentView { resizeHint.frame = contentView.bounds }
    }

    // Measure in the image viewport, leaving the native title bar and its buttons alone.
    private func grip(at point: CGPoint) -> PanelResizeHandle? {
        guard let handle = PanelResizeHandle.hit(point, in: resizeHint.bounds.size) else { return nil }
        if let scroll = contentView as? NSScrollView {
            for bar in [scroll.horizontalScroller, scroll.verticalScroller].compactMap({ $0 })
                where bar.isEnabled && !bar.isHiddenOrHasHiddenAncestor && bar.alphaValue > 0 {
                if bar.bounds.contains(bar.convert(point, from: resizeHint)) { return nil }
            }
        }
        return handle
    }

    fileprivate func hoverGrip(at location: CGPoint?) {
        guard resize == nil else { return }
        let point = location.map { resizeHint.convert($0, from: nil) }
        showGrip(point.flatMap(grip), at: point ?? .zero)
    }

    private func showGrip(_ handle: PanelResizeHandle?, at point: CGPoint) {
        resizeHint.show(handle, at: point, pressed: resize != nil)
        if let handle {
            let cursor = handle.cursor
            resizeCursor = cursor
            setCursor(cursor)
        } else if let previous = resizeCursor {
            resizeCursor = nil
            if NSCursor.current === previous {
                setCursor(resizeHint.bounds.contains(point) && point != .zero ? .openHand : .arrow)
            }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        let location = event.locationInWindow
        switch event.type {
        case .mouseMoved, .cursorUpdate:
            super.sendEvent(event)
            hoverGrip(at: location)
            return
        case .leftMouseDown:
            resize = nil
            let point = resizeHint.convert(location, from: nil)
            guard !event.modifierFlags.contains(.control), let handle = grip(at: point) else {
                hoverGrip(at: nil)
                break
            }
            let start = contentRect(forFrameRect: frame)
            let visible = contentRect(forFrameRect: screen?.visibleFrame ?? initialScreen)
            resize = PanelResize(handle: handle, start: start, pointer: convertPoint(toScreen: location),
                                 screen: visible.union(start))
            showGrip(handle, at: point)
            return
        case .leftMouseDragged, .leftMouseUp:
            if let resize {
                let pointer = convertPoint(toScreen: location)
                let target = contentView is NSScrollView
                    ? resize.frame(at: pointer, minimum: contentMinSize, maximumHeight: resize.screen.height)
                    : resize.imageFrame(at: pointer, aspect: contentAspectRatio, minimum: contentMinSize)
                let next = frameRect(forContentRect: target)
                if frame != next { setFrame(next, display: true) }
                if event.type == .leftMouseUp {
                    self.resize = nil
                    hoverGrip(at: convertPoint(fromScreen: pointer))
                }
                return
            }
        default: break
        }
        super.sendEvent(event)
    }

    static func initialSize(_ crop: CGSize, screen: CGRect, longCapture: Bool) -> CGSize {
        let width = screen.width * 0.55, height = screen.height * 0.75
        let scale = longCapture ? 1 : min(1, width / crop.width, height / crop.height)
        return CGSize(width: max(minimumViewport.width, min(width, crop.width * scale)),
                      height: max(minimumViewport.height, min(height, crop.height * scale)))
    }

    static func origin(for frame: CGSize, selection: CGRect, screen: CGRect) -> CGPoint {
        CGPoint(x: max(screen.minX, min(selection.minX, screen.maxX - frame.width)),
                y: max(screen.minY, min(selection.maxY, screen.maxY) - frame.height))
    }
}

@MainActor
private final class PinnedImageView: NSImageView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        window?.performDrag(with: event)
    }
}

private final class PinResizeHint: PanelResizeHint {
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard let panel = window as? ScreenshotPinPanel else { return }
        panel.hoverGrip(at: event.windowNumber == panel.windowNumber ? event.locationInWindow : panel.mouseLocationOutsideOfEventStream)
    }
    override func mouseExited(with event: NSEvent) {
        (window as? ScreenshotPinPanel)?.hoverGrip(at: nil)
    }
}

private extension PanelResize {
    // setFrame bypasses AppKit's aspect constraint. Project the drag onto the
    // image diagonal for a corner, or the chosen axis for a single edge.
    func imageFrame(at point: CGPoint, aspect: CGSize, minimum: CGSize) -> CGRect {
        let x: CGFloat = handle.contains(.left) ? -1 : handle.contains(.right) ? 1 : 0
        let y: CGFloat = handle.contains(.bottom) ? -1 : handle.contains(.top) ? 1 : 0
        let dx = x * aspect.width, dy = y * aspect.height
        let delta = ((point.x - pointer.x) * dx + (point.y - pointer.y) * dy) / (dx * dx + dy * dy)
        let w = x < 0 ? start.maxX - screen.minX : x > 0 ? screen.maxX - start.minX : screen.width
        let h = y < 0 ? start.maxY - screen.minY : y > 0 ? screen.maxY - start.minY : screen.height
        let lower = max(max(1, minimum.width) / aspect.width, max(1, minimum.height) / aspect.height)
        let scale = min(w / aspect.width, h / aspect.height, max(lower, start.width / aspect.width + delta))
        let width = aspect.width * scale, height = aspect.height * scale
        let left = x < 0 ? start.maxX - width : x > 0 ? start.minX : start.midX - width / 2
        let bottom = y < 0 ? start.maxY - height : y > 0 ? start.minY : start.midY - height / 2
        return CGRect(x: max(screen.minX, min(left, screen.maxX - width)),
                      y: max(screen.minY, min(bottom, screen.maxY - height)), width: width, height: height)
    }
}
