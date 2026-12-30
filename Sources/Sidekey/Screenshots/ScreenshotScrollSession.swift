import AppKit

/// Local crop in display pixels, aligned once to the same edges as the first
/// frozen frame. ScreenCaptureKit uses display-relative, top-down points.
struct ScreenshotScrollCrop {
    let pixels: CGRect
    let points: CGRect
    let frame: CGRect
    let capturePoints: CGRect
    let capturePixels: CGRect
    let localPixels: CGRect

    init(selection: CGRect, display: CGRect, imageSize: CGSize) throws {
        let rect = ScreenshotGeometry.pixelRect(selection, size: display.size, pixels: imageSize)
        guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { throw ScreenshotImageError.emptySelection }
        // ScreenCaptureKit rounds fractional point origins. Capture at most
        // one extra point per edge, then crop exactly to the selected pixels.
        let envelope = selection.integral.intersection(CGRect(origin: .zero, size: display.size))
        let expanded = ScreenshotGeometry.pixelRect(envelope, size: display.size, pixels: imageSize)
        capturePoints = CGRect(x: envelope.minX, y: display.height - envelope.maxY,
                               width: envelope.width, height: envelope.height)
        capturePixels = expanded
        localPixels = rect.offsetBy(dx: -expanded.minX, dy: -expanded.minY)
        pixels = rect
        points = CGRect(x: rect.minX * display.width / imageSize.width, y: rect.minY * display.height / imageSize.height,
                        width: rect.width * display.width / imageSize.width, height: rect.height * display.height / imageSize.height)
        frame = CGRect(x: display.minX + points.minX, y: display.maxY - points.maxY, width: points.width, height: points.height)
    }
}

/// Mouse input passes through the transparent viewport to the page underneath.
/// Return and Escape remain local to Shot while this nonactivating panel is key.
@MainActor
private final class ScreenshotScrollOutline: NSPanel {
    var onCancel: (() -> Void)?
    var onFinish: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(display: CGRect, selection: CGRect) {
        super.init(contentRect: display, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        sharingType = .none
        backgroundColor = .clear
        let overlay = CAShapeLayer()
        overlay.frame = CGRect(origin: .zero, size: display.size)
        let path = CGMutablePath()
        path.addRect(overlay.bounds)
        let hole = selection.offsetBy(dx: -display.minX, dy: -display.minY)
        path.addRect(hole)
        overlay.path = path
        overlay.fillRule = .evenOdd
        overlay.fillColor = NSColor.black.withAlphaComponent(0.35).cgColor
        let border = CAShapeLayer()
        border.path = CGPath(rect: hole.insetBy(dx: -1, dy: -1), transform: nil)
        border.strokeColor = NSColor.controlAccentColor.cgColor
        border.fillColor = nil
        border.lineWidth = 2
        overlay.addSublayer(border)
        contentView?.layer = overlay
        contentView?.wantsLayer = true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 53 { onCancel?(); return }
            if [36, 76].contains(event.keyCode) { if !event.isARepeat { onFinish?() }; return }
        }
        super.sendEvent(event)
    }
}

@MainActor
final class ScreenshotScrollSession {
    private let outline: ScreenshotScrollOutline
    private let controls: ScreenshotScrollPanel
    private let recorder: ScreenshotScrollRecorder
    private let crop: ScreenshotScrollCrop
    private var monitors: [Any] = []

    init(screen: NSScreen, crop: ScreenshotScrollCrop, completion: @escaping (ScreenshotScrollRecorder.Result) -> Void) {
        self.crop = crop
        let id = ScreenshotDisplayLayout(screen: screen).id
        let outline = ScreenshotScrollOutline(display: screen.frame, selection: crop.frame)
        self.outline = outline
        let controls = ScreenshotScrollPanel(selection: crop.frame, visibleFrame: screen.visibleFrame,
            onDone: { [weak outline] in outline?.onFinish?() }, onCancel: { [weak outline] in outline?.onCancel?() })
        self.controls = controls
        controls.sharingType = .none
        let recorder = ScreenshotScrollRecorder(capture: {
            try await crop.capture(displayID: id, excluding: [outline, controls])
        }, status: { status, ready, busy in
            controls.update(status: status, canFinish: ready, busy: busy)
        }, completion: completion)
        self.recorder = recorder
        outline.onCancel = { [weak recorder] in recorder?.cancel() }
        outline.onFinish = { [weak recorder] in recorder?.finish() }
    }

    func start(first: CGImage) {
        outline.orderFrontRegardless()
        outline.makeKey()
        controls.orderFrontRegardless()
        recorder.start(first: first)
        let events: NSEvent.EventTypeMask = [.scrollWheel, .leftMouseDragged, .leftMouseUp]
        let observe: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.crop.frame.contains(NSEvent.mouseLocation) else { return }
                if event.type == .scrollWheel && event.scrollingDeltaX == 0 && event.scrollingDeltaY == 0 { return }
                self.recorder.didScroll()
            }
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: observe) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak controls] event in
            if event.window !== controls { observe(event) }
            return event
        }) { monitors.append(monitor) }
    }

    func stop() {
        recorder.stop()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        for panel in [controls as NSPanel, outline] { panel.orderOut(nil); panel.close() }
    }
}
