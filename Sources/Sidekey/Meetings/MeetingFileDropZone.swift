import AppKit

/// The island as a drop target for audio files.
///
/// The island window itself stays out of it: it ignores the mouse except over
/// its rendered surfaces and hit-tests them by hand
/// (docs/decisions/2026-06-16-island-mouse-dead-zone.md). So a separate
/// transparent panel covers the island only while a system drag is in
/// progress, and is gone otherwise: it can never take a click.
///
/// A drag is noticed without reading what is dragged: a global mouse monitor
/// (no content, no permission) sees the drag pasteboard's change count move.
/// The dragged items are read only by AppKit's destination callbacks, once the
/// pointer is over the island.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileDropZone {
    /// How far the target reaches beyond the compact island.
    nonisolated static let sideOutset: CGFloat = 12
    nonisolated static let bottomOutset: CGFloat = 18

    private let islandFrame: @MainActor () -> NSRect
    private let onHover: @MainActor (Bool) -> Void
    private let onDrop: @MainActor ([URL]) -> Bool

    private var monitor: Any?
    private var panel: DropPanel?
    private var seenChangeCount = NSPasteboard(name: .drag).changeCount
    private var lastCheck = Date.distantPast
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

    /// The screen rectangle that takes drops: the compact island and a margin
    /// below and beside it, flush with the top of the screen.
    nonisolated static func targetFrame(islandFrame: NSRect) -> NSRect {
        NSRect(
            x: islandFrame.minX - sideOutset,
            y: islandFrame.minY - bottomOutset,
            width: islandFrame.width + sideOutset * 2,
            height: islandFrame.height + bottomOutset
        )
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated {
                if type == .leftMouseUp { self?.dragEnded() } else { self?.dragMoved() }
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hideTask?.cancel()
        hidePanel()
    }

    private func dragMoved() {
        guard panel?.isVisible != true else { return }
        let now = Date()
        guard now.timeIntervalSince(lastCheck) >= 0.08 else { return }
        lastCheck = now
        // A new drag session wrote the drag pasteboard since the last mouse-up.
        guard NSPasteboard(name: .drag).changeCount != seenChangeCount else { return }
        showPanel()
    }

    private func dragEnded() {
        seenChangeCount = NSPasteboard(name: .drag).changeCount
        guard let panel, panel.isVisible else { return }
        // Released elsewhere: the panel goes at once and takes no click.
        guard panel.frame.contains(NSEvent.mouseLocation) else { return hidePanel() }
        // The drop itself is delivered to the panel around this mouse-up:
        // leave it up briefly so `performDragOperation` still has its window.
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.hidePanel()
        }
    }

    private func showPanel() {
        hideTask?.cancel()
        let panel = self.panel ?? DropPanel(
            onHover: { [weak self] in self?.onHover($0) },
            onDrop: { [weak self] in self?.onDrop($0) ?? false },
            onEnd: { [weak self] in self?.hidePanel() }
        )
        self.panel = panel
        panel.setFrame(Self.targetFrame(islandFrame: islandFrame()), display: false)
        panel.orderFrontRegardless()
    }

    private func hidePanel() {
        hideTask = nil
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        onHover(false)
    }
}

/// Transparent, above the island, never key. On screen only during a drag.
private final class DropPanel: NSPanel {
    init(
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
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
        // One above the island (`.screenSaver`), set after `isFloatingPanel`,
        // which resets the level.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        contentView = DropView(onHover: onHover, onDrop: onDrop, onEnd: onEnd)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The island sits in the menu bar band; keep AppKit from pushing the
    // panel below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class DropView: NSView {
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func audioFiles(_ sender: any NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return MeetingFileImportController.audioFiles(in: urls)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !audioFiles(sender).isEmpty else { return [] }
        onHover(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        audioFiles(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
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
