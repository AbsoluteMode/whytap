import AppKit
import os.log

/// The island as a drop target for audio files.
///
/// When an audio or video file starts being dragged anywhere, a drop area
/// appears under the island ("Drop the recording here"); it lights up while the file is over
/// it, and a drop answers with a check mark ("Added") before the area goes.
/// The work itself then shows in the island's right band.
///
/// The island window stays out of it: it ignores the mouse except over its
/// rendered surfaces and hit-tests them by hand
/// (docs/decisions/2026-06-16-island-mouse-dead-zone.md). The area is a
/// separate panel that is on screen only while an audio file is being
/// dragged, so it can never take a click.
///
/// A drag is noticed from a global mouse-down (which carries no content and
/// needs no permission): while the button stays down a short timer watches
/// the drag pasteboard's change count. Mouse-dragged events are not relied
/// on: they are not dependable while another app's drag session runs. Of
/// what is dragged only the file URLs are read, to tell an audio file from
/// anything else; they are never logged or stored.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileDropZone {
    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "file-drop")

    /// The drop area under the island.
    nonisolated static let areaMinWidth: CGFloat = 300
    nonisolated static let areaSidePadding: CGFloat = 12
    nonisolated static let areaHeight: CGFloat = 84
    nonisolated static let areaGap: CGFloat = 8
    /// How long the check mark stays after a drop.
    nonisolated static let acceptedDuration: Duration = .milliseconds(1_300)

    private let islandFrame: @MainActor () -> NSRect
    private let onHover: @MainActor (Bool) -> Void
    private let onDrop: @MainActor ([URL]) -> Bool

    private var monitor: Any?
    private var watchTimer: Timer?
    private var panel: DropPanel?
    private var baselineChangeCount = 0
    private var hideTask: Task<Void, Never>?

    init(
        islandFrame: @escaping @MainActor () -> NSRect,
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool
    ) {
        self.islandFrame = islandFrame
        self.onHover = onHover
        self.onDrop = onDrop
    }

    /// The panel's screen rectangle: the compact island itself and the drop
    /// area below it, centred on the island.
    nonisolated static func targetFrame(islandFrame: NSRect) -> NSRect {
        let width = max(areaMinWidth, islandFrame.width + areaSidePadding * 2)
        return NSRect(
            x: islandFrame.midX - width / 2,
            y: islandFrame.minY - areaGap - areaHeight,
            width: width,
            height: islandFrame.height + areaGap + areaHeight
        )
    }

    /// Whether the watch should look at the drag: the button is still down
    /// and something was written to the drag pasteboard since it went down.
    nonisolated static func dragBegan(buttonDown: Bool, changeCount: Int, baseline: Int) -> Bool {
        buttonDown && changeCount != baseline
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseWentDown() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        stopWatching()
        hidePanel()
    }

    // MARK: - Watching one press

    private func mouseWentDown() {
        guard panel?.isVisible != true else { return }
        baselineChangeCount = NSPasteboard(name: .drag).changeCount
        watchTimer?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchTick() }
        }
        // `.common`: the tick must run while a menu or a drag holds the run loop.
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
    }

    private func watchTick() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            stopWatching()
            buttonReleased()
            return
        }
        guard panel?.isVisible != true else { return }
        let pasteboard = NSPasteboard(name: .drag)
        guard Self.dragBegan(buttonDown: true, changeCount: pasteboard.changeCount,
                             baseline: baselineChangeCount) else { return }
        // One look per drag: this press is settled either way.
        baselineChangeCount = pasteboard.changeCount
        let audio = Self.audioFiles(on: pasteboard)
        os_log("drag noticed (audio files: %{public}d)", log: Self.log, type: .info, audio.count)
        guard !audio.isEmpty else { return }
        showPanel()
    }

    private func buttonReleased() {
        guard let panel, panel.isVisible, !panel.dropView.isAccepted else { return }
        // Released elsewhere: the area goes at once.
        guard panel.frame.contains(NSEvent.mouseLocation) else { return hidePanel() }
        // Released over the area: the drop is delivered around now. If it
        // never arrives, do not leave the area up.
        scheduleHide(after: .milliseconds(800))
    }

    nonisolated static func audioFiles(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return MeetingFileImportController.audioFiles(in: urls)
    }

    // MARK: - The area

    private func showPanel() {
        hideTask?.cancel()
        let panel = self.panel ?? DropPanel(
            onHover: { [weak self] in self?.hoverChanged($0) },
            onDrop: { [weak self] in self?.dropped($0) ?? false },
            onEnd: { [weak self] in self?.dragSessionEnded() }
        )
        self.panel = panel
        panel.dropView.phase = .waiting
        panel.setFrame(Self.targetFrame(islandFrame: islandFrame()), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        os_log("drop area shown", log: Self.log, type: .info)
    }

    private func hoverChanged(_ hovering: Bool) {
        os_log("audio file %{public}@ the drop area", log: Self.log, type: .info, hovering ? "entered" : "left")
        onHover(hovering)
    }

    private func dropped(_ urls: [URL]) -> Bool {
        let accepted = onDrop(urls)
        os_log("drop (files: %{public}d, accepted: %{public}d)", log: Self.log, type: .info,
               urls.count, accepted ? 1 : 0)
        if accepted {
            panel?.dropView.phase = .accepted
            scheduleHide(after: Self.acceptedDuration)
        }
        return accepted
    }

    private func dragSessionEnded() {
        guard panel?.dropView.isAccepted != true else { return }
        hidePanel()
    }

    private func scheduleHide(after delay: Duration) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.hidePanel()
        }
    }

    private func hidePanel() {
        hideTask?.cancel()
        hideTask = nil
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        panel.dropView.phase = .waiting
        onHover(false)
    }
}

/// Above the island, never key. On screen only while an audio file is dragged.
private final class DropPanel: NSPanel {
    let dropView: MeetingFileDropAreaView

    init(
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
        dropView = MeetingFileDropAreaView(onHover: onHover, onDrop: onDrop, onEnd: onEnd)
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        collectionBehavior = [
            .canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary,
        ]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isReleasedWhenClosed = false
        // Set explicitly: a transparent window that never sets this lets the
        // pointer (and a drag) fall through its clear pixels.
        ignoresMouseEvents = false
        appearance = NSAppearance(named: .darkAqua)
        // One above the island (`.screenSaver`), set after `isFloatingPanel`,
        // which resets the level.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        contentView = dropView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The island sits in the menu bar band; keep AppKit from pushing the
    // panel below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Draws the drop area and is the drag destination for the whole panel (the
/// island's own rectangle above the area takes the drop too).
final class MeetingFileDropAreaView: NSView {
    enum Phase { case waiting, targeted, accepted }

    var phase: Phase = .waiting {
        didSet { if phase != oldValue { needsDisplay = true } }
    }
    var isAccepted: Bool { phase == .accepted }

    private let onHover: @MainActor (Bool) -> Void
    private let onDrop: @MainActor ([URL]) -> Bool
    private let onEnd: @MainActor () -> Void

    init(
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
        self.onHover = onHover
        self.onDrop = onDrop
        self.onEnd = onEnd
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drop an audio or video file here to make meeting notes")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Drawing

    private var areaRect: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: MeetingFileDropZone.areaHeight).insetBy(dx: 2, dy: 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: areaRect, xRadius: 18, yRadius: 18)
        NSColor.black.withAlphaComponent(0.9).setFill()
        plate.fill()
        switch phase {
        case .waiting:
            NSColor.white.withAlphaComponent(0.38).setStroke()
            plate.lineWidth = 1.5
            plate.setLineDash([6, 5], count: 2, phase: 0)
        case .targeted:
            NSColor.white.setStroke()
            plate.lineWidth = 2
        case .accepted:
            NSColor.systemGreen.setStroke()
            plate.lineWidth = 2
        }
        plate.stroke()

        let symbol: String, title: String, detail: String
        switch phase {
        case .waiting:
            (symbol, title, detail) = ("waveform.badge.plus", "Drop the recording here", "Audio or video: Whytap makes meeting notes")
        case .targeted:
            (symbol, title, detail) = ("arrow.down.circle.fill", "Release to add", "Audio or video: Whytap makes meeting notes")
        case .accepted:
            (symbol, title, detail) = ("checkmark.circle.fill", "Added", "The notes will be in Meeting Notes")
        }
        // Palette: the glyph inside a filled circle first, then the circle.
        let palette: [NSColor]
        switch phase {
        case .waiting: palette = [.white]
        case .targeted: palette = [.black, .white]
        case .accepted: palette = [.white, .systemGreen]
        }
        let iconSide: CGFloat = 30
        let iconRect = NSRect(x: areaRect.minX + 20, y: areaRect.midY - iconSide / 2, width: iconSide, height: iconSide)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 24, weight: .semibold).applying(.init(paletteColors: palette))) {
            let fit = min(iconSide / image.size.width, iconSide / image.size.height)
            let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: NSRect(x: iconRect.midX - size.width / 2, y: iconRect.midY - size.height / 2,
                                  width: size.width, height: size.height))
        }
        let textX = iconRect.maxX + 14
        let textWidth = areaRect.maxX - textX - 14
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white, .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: areaRect.midY + 1, width: textWidth, height: 20))
        NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.62), .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: areaRect.midY - 18, width: textWidth, height: 16))
    }

    // MARK: Drag destination

    private func audioFiles(_ sender: any NSDraggingInfo) -> [URL] {
        MeetingFileDropZone.audioFiles(on: sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !audioFiles(sender).isEmpty else { return [] }
        phase = .targeted
        onHover(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        audioFiles(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if phase == .targeted { phase = .waiting }
        onHover(false)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !audioFiles(sender).isEmpty
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDrop(audioFiles(sender))
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onEnd()
    }
}
