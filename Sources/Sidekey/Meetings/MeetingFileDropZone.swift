import AppKit
import os.log

/// The island as a drop target for audio files.
///
/// When an audio or video file starts being dragged anywhere, a drop area
/// with two boxes appears under the island: "Transcribe" (the transcript
/// only) and "Note" (the transcript and the notes). The box under the file
/// lifts and pulses; on a drop the file is drawn up into the island, a check
/// mark ("Added") answers in that box, and the area follows the file into
/// the island.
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
    nonisolated private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "file-drop")

    /// The drop area under the island.
    nonisolated static let areaMinWidth: CGFloat = 340
    /// Between the two boxes.
    nonisolated static let boxGap: CGFloat = 10
    nonisolated static let areaSidePadding: CGFloat = 12
    nonisolated static let areaHeight: CGFloat = 84
    nonisolated static let areaGap: CGFloat = 8
    /// Clear room around the area inside the panel, so the "release now" lift
    /// and its ring are not cut off at the panel's edge.
    nonisolated static let motionMargin: CGFloat = 12
    /// How long the check mark stays after a drop.
    nonisolated static let acceptedDuration: Duration = .milliseconds(1_300)
    /// How long "Not added" stays after a drop that was not taken.
    nonisolated static let refusedDuration: Duration = .milliseconds(2_600)
    /// Above app windows, the menu bar and the Dock, below the island.
    ///
    /// It must stay at or below the level macOS drags at
    /// (`NSWindow.Level.dragging`, 500): a window above that level is never
    /// offered a drag, so it draws but a drop on it is lost (build 1855 put
    /// the area one above the island, at 1001, and no drop ever arrived). The
    /// island's own window (1000) is above the drag level too, so it does not
    /// take the drag away from the area under it.
    nonisolated static let panelLevel = NSWindow.Level.popUpMenu

    private let islandFrame: @MainActor () -> NSRect
    /// `false` while the island's eye is closed ("Hide Hover"): no
    /// area comes up for a drag and no drop is taken.
    private let isEnabled: @MainActor () -> Bool
    /// Why none of the dropped files can become a meeting (asked from their
    /// headers, without decoding), or `nil` when at least one can.
    private let refusal: @MainActor ([URL]) async -> MeetingAudioImportError?
    private let onDrop: @MainActor ([URL], MeetingFileImportMode) -> Bool
    private var answerTask: Task<Void, Never>?

    /// The drag destination. Made once and hosted by the panel, so the whole
    /// drop path can be driven from its `NSDraggingDestination` entry points.
    private(set) lazy var areaView = MeetingFileDropAreaView(
        isEnabled: { [weak self] in self?.isEnabled() ?? false },
        onDrop: { [weak self] in self?.dropped($0, mode: $1) ?? false },
        onEnd: { [weak self] in self?.dragSessionEnded() }
    )

    private var monitor: Any?
    private var watchTimer: Timer?
    private var panel: DropPanel?
    /// Counts showings, so a late end of an old dismissal never hides a new area.
    private var showGeneration = 0
    private var baselineChangeCount = 0
    private var hideTask: Task<Void, Never>?

    init(
        islandFrame: @escaping @MainActor () -> NSRect,
        isEnabled: @escaping @MainActor () -> Bool = { true },
        refusal: @escaping @MainActor ([URL]) async -> MeetingAudioImportError? = { _ in nil },
        onDrop: @escaping @MainActor ([URL], MeetingFileImportMode) -> Bool
    ) {
        self.islandFrame = islandFrame
        self.isEnabled = isEnabled
        self.refusal = refusal
        self.onDrop = onDrop
    }

    /// The panel's screen rectangle: the compact island itself and the drop
    /// area below it, centred on the island.
    nonisolated static func targetFrame(islandFrame: NSRect) -> NSRect {
        let width = max(areaMinWidth, islandFrame.width + areaSidePadding * 2) + motionMargin * 2
        return NSRect(
            x: islandFrame.midX - width / 2,
            y: islandFrame.minY - areaGap - areaHeight - motionMargin,
            width: width,
            height: islandFrame.height + areaGap + areaHeight + motionMargin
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

    /// Replace just the event handle. A wake must not dismiss an in-progress
    /// drag or the answer to a drop that was already accepted.
    func rearmAfterWake() {
        removeMouseMonitor()
        start()
    }

    private func removeMouseMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func stop() {
        removeMouseMonitor()
        stopWatching()
        hidePanel()
    }

    // MARK: - Watching one press

    /// The area is up for a drag that is still going on. An area that only
    /// shows its answer to the last drop does not block the next drag.
    private var areaBusyWithDrag: Bool {
        Self.areaBusyWithDrag(panelVisible: panel?.isVisible == true, settled: areaView.isSettled)
    }

    nonisolated static func areaBusyWithDrag(panelVisible: Bool, settled: Bool) -> Bool {
        panelVisible && !settled
    }

    private func mouseWentDown() {
        guard !areaBusyWithDrag else { return }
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
        guard !areaBusyWithDrag else { return }
        let pasteboard = NSPasteboard(name: .drag)
        guard Self.dragBegan(buttonDown: true, changeCount: pasteboard.changeCount,
                             baseline: baselineChangeCount) else { return }
        // One look per drag: this press is settled either way.
        baselineChangeCount = pasteboard.changeCount
        guard Self.showsArea(enabled: isEnabled(), audioFiles: Self.audioFiles(on: pasteboard).count) else { return }
        showPanel()
    }

    private func buttonReleased() {
        guard let panel, panel.isVisible, !areaView.isSettled else { return }
        // Released elsewhere: the area goes at once.
        guard panel.frame.contains(NSEvent.mouseLocation) else { return hidePanel() }
        // Released over the area: the drop is delivered around now. If it
        // never arrives, do not leave the area up.
        scheduleHide(after: .milliseconds(800))
    }

    /// Whether a drag brings the area up. With the eye closed the dragged
    /// files are not even counted in the log.
    nonisolated static func showsArea(enabled: Bool, audioFiles: Int) -> Bool {
        guard enabled else {
            os_log("drag ignored: the island's eye is closed", log: log, type: .info)
            return false
        }
        os_log("drag noticed (audio files: %{public}d)", log: log, type: .info, audioFiles)
        return audioFiles > 0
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
        let panel = self.panel ?? DropPanel(dropView: areaView)
        self.panel = panel
        showGeneration += 1
        areaView.reset()
        var frame = Self.targetFrame(islandFrame: islandFrame())
        let edge = IslandScreenResolver.currentDescriptor().edge
        if edge != nil {
            frame.size.height = Self.areaHeight + 2 * Self.motionMargin
        }
        EdgePopupCoordinator.shared.position(panel, for: .fileDrop, fallback: frame, padding: Self.motionMargin)
        if let edge {
            panel.alphaValue = 1
            EdgeWindowArrival.prepare(panel, from: edge.side, reduced: areaView.reduceMotion())
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        os_log("drop area shown", log: Self.log, type: .info)
    }

    /// A drop on the area. The drop itself is taken at once; the area
    /// answers "Added" only after the files' headers were looked at, so a
    /// file that cannot become a meeting (no sound, a container macOS does
    /// not read) is told so here and not five seconds later in the island.
    private func dropped(_ urls: [URL], mode: MeetingFileImportMode) -> Bool {
        guard isEnabled(), !urls.isEmpty else {
            os_log("drop not taken (files: %{public}d)", log: Self.log, type: .info, urls.count)
            return false
        }
        areaView.beginAnswer()
        let generation = showGeneration
        answerTask = Task { [weak self] in
            guard let self else { return }
            let reason = await self.refusal(urls)
            let accepted = reason == nil && self.onDrop(urls, mode)
            os_log("drop (files: %{public}d, box: %{public}@, accepted: %{public}d, refusal: %{public}@)",
                   log: Self.log, type: .info, urls.count, mode.rawValue, accepted ? 1 : 0,
                   reason.map { String(describing: $0) } ?? "none")
            // A new drag took the area meanwhile: its answer is not ours to draw.
            guard self.showGeneration == generation else { return }
            if accepted {
                self.areaView.playAccepted(mode)
                self.scheduleHide(after: Self.acceptedDuration, animated: true)
            } else {
                // Never silent: the area says the file was not taken, and why.
                self.areaView.phase = .refused(mode, reason ?? .notAudio)
                self.scheduleHide(after: Self.refusedDuration, animated: false)
            }
        }
        return true
    }

    /// Returns when the last drop has its answer in the area.
    func waitForAnswer() async {
        await answerTask?.value
    }

    private func dragSessionEnded() {
        guard !areaView.isSettled else { return }
        hidePanel()
    }

    private func scheduleHide(after delay: Duration, animated: Bool = false) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.hidePanel(animated: animated)
        }
    }

    private func hidePanel(animated: Bool = false) {
        hideTask?.cancel()
        hideTask = nil
        guard let panel, panel.isVisible else { return }
        guard animated else {
            panel.orderOut(nil)
            EdgePopupCoordinator.shared.remove(panel, for: .fileDrop)
            areaView.reset()
            return
        }
        let generation = showGeneration
        areaView.playDismiss { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            if let panel = self.panel {
                panel.orderOut(nil)
                EdgePopupCoordinator.shared.remove(panel, for: .fileDrop)
            }
            self.areaView.reset()
        }
    }
}

/// Under the island's level, never key. On screen only while an audio or video file is dragged.
private final class DropPanel: NSPanel {
    init(dropView: MeetingFileDropAreaView) {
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
        // Set after `isFloatingPanel`, which resets the level.
        level = MeetingFileDropZone.panelLevel
        contentView = dropView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The island sits in the menu bar band; keep AppKit from pushing the
    // panel below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The drag destination for the whole panel, with the two boxes in it: the
/// left half takes a file for "Transcribe", the right half for "Note" (the
/// island's own rectangle above each box counts for that box).
///
/// Motion follows the island's springs (`IslandHoverReorderMotion`). "You
/// can let go now": the box under the file lifts and a ring breathes out of
/// it. The release: a file chip is drawn from the pointer up into the
/// island, the check mark pops into the box with one green ring, and at the
/// end the area itself is taken up into the island. With Reduce Motion
/// nothing moves: the drawn states change and the area fades.
final class MeetingFileDropAreaView: NSView {
    enum Phase: Equatable {
        case waiting
        case targeted(MeetingFileImportMode)
        case accepted(MeetingFileImportMode)
        case refused(MeetingFileImportMode, MeetingAudioImportError)
    }

    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "file-drop")

    var phase: Phase = .waiting {
        didSet { if phase != oldValue { applyPhase() } }
    }
    /// A drop was answered (taken or not): the area stays for its answer and
    /// the end of the drag session must not hide it.
    var isSettled: Bool {
        if intakeInProgress || answering { return true }
        switch phase {
        case .accepted, .refused: return true
        case .waiting, .targeted: return false
        }
    }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
        didSet { boxes.values.forEach { $0.reduceMotion = reduceMotion } }
    }

    /// The file chip on its way into the island (`nil` when nothing moves).
    private(set) var intakeLayer: CALayer?
    private var intakeInProgress = false
    /// A drop was taken and its files are being looked at.
    private var answering = false
    /// The audio files of the drag in progress, counted once per drag: the
    /// pasteboard and the files' types are not read again on every move.
    private var counted: (sequence: Int, count: Int)?
    private var motionGeneration = 0
    /// Where the last drop landed, in view coordinates.
    private var dropPoint: NSPoint?

    private let boxes: [MeetingFileImportMode: MeetingFileDropBoxView]
    private let isEnabled: @MainActor () -> Bool
    private let onDrop: @MainActor ([URL], MeetingFileImportMode) -> Bool
    private let onEnd: @MainActor () -> Void

    init(
        isEnabled: @escaping @MainActor () -> Bool = { true },
        onDrop: @escaping @MainActor ([URL], MeetingFileImportMode) -> Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
        self.isEnabled = isEnabled
        self.onDrop = onDrop
        self.onEnd = onEnd
        boxes = [.transcript: MeetingFileDropBoxView(mode: .transcript), .notes: MeetingFileDropBoxView(mode: .notes)]
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        addSubview(box(.transcript))
        addSubview(box(.notes))
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            "Put an audio or video file in Transcribe for its transcript, or in Note for the transcript and notes")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func box(_ mode: MeetingFileImportMode) -> MeetingFileDropBoxView { boxes[mode]! }

    // MARK: Layout

    /// The two boxes' rectangle: the bottom of the panel, inside its margin.
    private var areaRect: NSRect {
        let margin = MeetingFileDropZone.motionMargin
        return NSRect(x: margin, y: margin, width: max(0, bounds.width - margin * 2),
                      height: MeetingFileDropZone.areaHeight)
    }

    func boxFrame(_ mode: MeetingFileImportMode) -> NSRect {
        let area = areaRect
        let width = max(0, (area.width - MeetingFileDropZone.boxGap) / 2)
        let x = mode == .transcript ? area.minX : area.maxX - width
        return NSRect(x: x, y: area.minY, width: width, height: area.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        for mode in MeetingFileImportMode.allCases { box(mode).frame = boxFrame(mode) }
    }

    /// The box a file at `point` (view coordinates) is for: the left half is
    /// Transcribe, the right half is Note.
    func mode(at point: NSPoint) -> MeetingFileImportMode {
        point.x < bounds.midX ? .transcript : .notes
    }

    private func applyPhase() {
        if case .refused = phase { answering = false }
        for mode in MeetingFileImportMode.allCases {
            let state: MeetingFileDropBoxView.State
            switch phase {
            case .waiting: state = .waiting
            case .targeted(let target): state = target == mode ? .targeted : .waiting
            case .accepted(let taken): state = taken == mode ? .accepted : .dimmed
            case .refused(let dropped, let reason):
                state = dropped == mode ? .refused : .dimmed
                box(mode).refusal = reason
            }
            box(mode).state = state
        }
    }

    // MARK: Motion

    /// How long the file chip travels before the check mark shows.
    static let intakeDuration: TimeInterval = 0.26
    static let dismissDuration: TimeInterval = 0.24

    /// The middle of the island's rectangle at the top of the panel.
    private var islandPoint: NSPoint {
        if let window = window as? DropPanel {
            let screen = IslandScreenResolver.currentDescriptor()
            if let edge = screen.edge {
                let orb = window.convertPoint(fromScreen: edge.orbCenter(in: screen.visibleFrame))
                return NSPoint(x: min(bounds.maxX, max(0, orb.x)), y: min(bounds.maxY, max(0, orb.y)))
            }
        }
        let islandHeight = max(0, bounds.height - MeetingFileDropZone.areaHeight - MeetingFileDropZone.areaGap
            - MeetingFileDropZone.motionMargin)
        return NSPoint(x: bounds.midX, y: bounds.maxY - islandHeight / 2)
    }

    /// A Core Animation spring from SwiftUI's `response` / `dampingFraction`.
    static func spring(_ keyPath: String, response: Double, dampingFraction: Double) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = pow(2 * .pi / response, 2)
        animation.damping = 4 * .pi * dampingFraction / response
        animation.duration = animation.settlingDuration
        return animation
    }

    /// `scale` around `point` (a layer-backed view's anchor is its origin).
    static func scale(_ scale: CGFloat, around point: NSPoint) -> CATransform3D {
        var transform = CATransform3DMakeTranslation(point.x, point.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -point.x, -point.y, 0)
    }

    /// Back to the waiting area, with nothing in motion.
    func reset() {
        motionGeneration += 1
        intakeInProgress = false
        answering = false
        counted = nil
        dropPoint = nil
        intakeLayer?.removeFromSuperlayer()
        intakeLayer = nil
        layer?.removeAllAnimations()
        layer?.opacity = 1
        phase = .waiting
        boxes.values.forEach { $0.resetMotion() }
    }

    /// A drop was taken and is being checked: the area stays as it is until
    /// `playAccepted` or a refusal.
    func beginAnswer() { answering = true }

    /// The drop was taken: the file goes into the island, then the check
    /// mark lands in the box it was put in.
    func playAccepted(_ mode: MeetingFileImportMode) {
        answering = false
        guard !reduceMotion(), let layer else {
            phase = .accepted(mode)
            return
        }
        motionGeneration += 1
        let generation = motionGeneration
        intakeInProgress = true
        let frame = boxFrame(mode)
        let from = dropPoint ?? NSPoint(x: frame.midX, y: frame.midY)
        let target = islandPoint

        let chip = CALayer()
        chip.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        chip.position = target
        chip.zPosition = 10
        chip.opacity = 0
        chip.contentsScale = window?.backingScaleFactor ?? 2
        chip.contents = Self.chipImage()
        layer.addSublayer(chip)
        intakeLayer = chip

        // The island's "land" spring, then gone inside the island.
        let move = Self.spring("position", response: 0.34, dampingFraction: 0.9)
        move.fromValue = NSValue(point: from)
        move.toValue = NSValue(point: target)
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.3
        shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.65, 1]
        let group = CAAnimationGroup()
        group.animations = [move, shrink, fade]
        group.duration = Self.intakeDuration
        chip.add(group, forKey: "intake")

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.intakeDuration) { [weak self] in
            guard let self, self.motionGeneration == generation else { return }
            self.intakeLayer?.removeFromSuperlayer()
            self.intakeLayer = nil
            self.intakeInProgress = false
            self.phase = .accepted(mode)
            self.box(mode).playLanded()
        }
    }

    /// The answered area leaves: up into the island, or a plain fade with
    /// Reduce Motion. `completion` runs once, on the main thread.
    func playDismiss(completion: @escaping @MainActor () -> Void) {
        guard let layer else { return completion() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        var animations: [CAAnimation] = [fade]
        if !reduceMotion() {
            let rise = CABasicAnimation(keyPath: "transform")
            rise.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            rise.toValue = NSValue(caTransform3D: Self.scale(0.35, around: islandPoint))
            animations.append(rise)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = Self.dismissDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "dismiss")
        CATransaction.commit()
    }

    /// A small white tile with a waveform: the file on its way in.
    private static func chipImage() -> NSImage {
        NSImage(size: NSSize(width: 36, height: 36), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10).fill()
            if let glyph = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold).applying(.init(paletteColors: [.black]))) {
                glyph.draw(in: NSRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2,
                                      width: glyph.size.width, height: glyph.size.height))
            }
            return true
        }
    }

    // MARK: Drag destination

    private func audioFiles(_ sender: any NSDraggingInfo) -> [URL] {
        MeetingFileDropZone.audioFiles(on: sender.draggingPasteboard)
    }

    private func audioCount(_ sender: any NSDraggingInfo) -> Int {
        let sequence = sender.draggingSequenceNumber
        if let counted, counted.sequence == sequence { return counted.count }
        let count = audioFiles(sender).count
        counted = (sequence, count)
        return count
    }

    private func mode(of sender: any NSDraggingInfo) -> MeetingFileImportMode {
        mode(at: convert(sender.draggingLocation, from: nil))
    }

    /// Every step is logged (counts only, never names or paths): a drop that
    /// does not arrive must be traceable in the owner's log.
    private func trace(_ step: StaticString, _ count: Int) {
        os_log(step, log: Self.log, type: .info, count)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEnabled() else { return [] }
        let count = audioCount(sender)
        trace("drag entered the drop area (audio files: %{public}d)", count)
        guard count > 0 else { return [] }
        if !isSettled { phase = .targeted(mode(of: sender)) }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEnabled(), audioCount(sender) > 0 else { return [] }
        // The file moved to the other box.
        if !isSettled { phase = .targeted(mode(of: sender)) }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        trace("drag left the drop area (%{public}d)", 0)
        if case .targeted = phase, !isSettled { phase = .waiting }
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEnabled() else { return false }
        let count = audioCount(sender)
        trace("drop offered (audio files: %{public}d)", count)
        return count > 0
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEnabled() else { return false }
        dropPoint = convert(sender.draggingLocation, from: nil)
        let files = audioFiles(sender)
        trace("drop performed (audio files: %{public}d)", files.count)
        return onDrop(files, mode(of: sender))
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        trace("drag session ended (%{public}d)", 0)
        onEnd()
    }
}

/// One box of the drop area: "Transcribe" or "Note". Draws itself and carries
/// its own motion; the area above it is the drag destination.
final class MeetingFileDropBoxView: NSView {
    enum State { case waiting, targeted, accepted, dimmed, refused }

    let mode: MeetingFileImportMode
    var state: State = .waiting {
        didSet {
            guard state != oldValue else { return }
            needsDisplay = true
            alphaValue = state == .dimmed ? 0.35 : 1
            if state == .targeted { startReadyMotion() } else if oldValue == .targeted { stopReadyMotion() }
        }
    }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Why the file put in this box was not taken (drawn in `.refused`).
    var refusal: MeetingAudioImportError = .notAudio {
        didSet { if refusal != oldValue { needsDisplay = true } }
    }
    /// The lift of the box under the file: this many points on each side,
    /// whatever the box's width (a percent lift of a wide box reached the
    /// other box).
    static let liftPoints: CGFloat = 3
    var liftScale: CGFloat { 1 + 2 * Self.liftPoints / max(bounds.width, 1) }
    /// The ring that breathes out of the box while a drop will be taken.
    private(set) var readyRing: CAShapeLayer?
    var isLifted: Bool { layer?.animation(forKey: "ready") != nil }

    init(mode: MeetingFileImportMode) {
        self.mode = mode
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String {
        switch state {
        case .accepted: return "Added"
        case .refused: return "Not added"
        case .waiting, .targeted, .dimmed: return mode == .transcript ? "Transcribe" : "Note"
        }
    }

    var detail: String {
        switch state {
        case .accepted: return "See Meeting Notes"
        case .refused:
            switch refusal {
            case .notAudio: return "Audio or video only"
            case .unreadable: return "Can't read the file"
            case .noAudio: return "File has no sound"
            case .tooLong: return "File is too long"
            case .unavailable: return "Meeting Notes is off"
            }
        case .waiting, .targeted, .dimmed: return mode == .transcript ? "Transcript only" : "Transcript + notes"
        }
    }

    private var symbol: String {
        switch state {
        case .accepted: return "checkmark.circle.fill"
        case .refused: return "exclamationmark.circle.fill"
        case .waiting, .targeted, .dimmed: return mode == .transcript ? "text.quote" : "note.text"
        }
    }

    // MARK: Motion

    private var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }
    private var plateRect: NSRect { bounds.insetBy(dx: 2, dy: 2) }

    /// How far a ring goes out of the box, the same on every side. A ring
    /// scaled in percent grew far more in width than in height and was cut
    /// off at the panel's edge (build 1857). With the lift it stays inside
    /// `MeetingFileDropZone.motionMargin`.
    static let ringSpread: CGFloat = 5

    private func ringPath(spread: CGFloat) -> CGPath {
        CGPath(roundedRect: plateRect.insetBy(dx: -spread, dy: -spread),
               cornerWidth: 18 + spread, cornerHeight: 18 + spread, transform: nil)
    }

    /// A ring that goes out of the box by `ringSpread` and fades.
    private func ringMotion(duration: TimeInterval, opacity: Float, repeats: Bool) -> CAAnimationGroup {
        let grow = CABasicAnimation(keyPath: "path")
        grow.fromValue = ringPath(spread: 0)
        grow.toValue = ringPath(spread: Self.ringSpread)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = duration
        group.repeatCount = repeats ? .infinity : 0
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return group
    }

    private func makeRing(color: NSColor) -> CAShapeLayer {
        let ring = CAShapeLayer()
        ring.frame = bounds
        ring.path = ringPath(spread: 0)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 2
        ring.opacity = 0
        return ring
    }

    /// "You can let go now": the box lifts toward the pointer on the island's
    /// "lift" spring and a ring keeps breathing out of it. With Reduce Motion
    /// only the drawn state changes (solid border, bright title).
    private func startReadyMotion() {
        guard !reduceMotion(), let layer, readyRing == nil else { return }
        let lift = MeetingFileDropAreaView.spring("transform", response: 0.24, dampingFraction: 0.82)
        lift.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        lift.toValue = NSValue(caTransform3D: MeetingFileDropAreaView.scale(liftScale, around: center))
        lift.fillMode = .forwards
        lift.isRemovedOnCompletion = false
        layer.add(lift, forKey: "ready")

        let ring = makeRing(color: .white)
        layer.addSublayer(ring)
        readyRing = ring
        // Slow and faint: a breath, not a flicker.
        ring.add(ringMotion(duration: 1.6, opacity: 0.55, repeats: true), forKey: "breath")
    }

    private func stopReadyMotion() {
        readyRing?.removeFromSuperlayer()
        readyRing = nil
        guard let layer, layer.animation(forKey: "ready") != nil else { return }
        layer.removeAnimation(forKey: "ready")
        guard !reduceMotion() else { return }
        // Settles back on the island's "land" spring.
        let land = MeetingFileDropAreaView.spring("transform", response: 0.34, dampingFraction: 0.9)
        land.fromValue = NSValue(caTransform3D: MeetingFileDropAreaView.scale(liftScale, around: center))
        land.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(land, forKey: "land")
    }

    /// The check mark lands: a pop and one green ring going out.
    func playLanded() {
        guard !reduceMotion(), let layer else { return }
        let pop = MeetingFileDropAreaView.spring("transform", response: 0.24, dampingFraction: 0.62)
        pop.fromValue = NSValue(caTransform3D: MeetingFileDropAreaView.scale(0.93, around: center))
        pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(pop, forKey: "pop")
        let ring = makeRing(color: .systemGreen)
        layer.addSublayer(ring)
        ring.add(ringMotion(duration: 0.55, opacity: 0.9, repeats: false), forKey: "burst")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ring.removeFromSuperlayer() }
    }

    func resetMotion() {
        readyRing?.removeFromSuperlayer()
        readyRing = nil
        layer?.removeAllAnimations()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let rect = plateRect
        let plate = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
        NSColor.black.withAlphaComponent(0.9).setFill()
        plate.fill()
        // Palette: the glyph inside a filled circle first, then the circle.
        let palette: [NSColor]
        switch state {
        case .waiting, .dimmed:
            NSColor.white.withAlphaComponent(0.38).setStroke()
            plate.lineWidth = 1.5
            plate.setLineDash([6, 5], count: 2, phase: 0)
            palette = [.white.withAlphaComponent(0.8)]
        case .targeted:
            NSColor.white.setStroke()
            plate.lineWidth = 2
            palette = [.white]
        case .accepted:
            NSColor.systemGreen.setStroke()
            plate.lineWidth = 2
            palette = [.white, .systemGreen]
        case .refused:
            NSColor.systemOrange.setStroke()
            plate.lineWidth = 2
            palette = [.black, .systemOrange]
        }
        plate.stroke()

        let iconSide: CGFloat = 26
        let iconRect = NSRect(x: rect.minX + 14, y: rect.midY - iconSide / 2, width: iconSide, height: iconSide)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 21, weight: .semibold).applying(.init(paletteColors: palette))) {
            let fit = min(iconSide / image.size.width, iconSide / image.size.height)
            let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: NSRect(x: iconRect.midX - size.width / 2, y: iconRect.midY - size.height / 2,
                                  width: size.width, height: size.height))
        }
        let textX = iconRect.maxX + 10
        let textWidth = rect.maxX - textX - 8
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(state == .waiting || state == .dimmed ? 0.9 : 1),
            .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: rect.midY + 1, width: textWidth, height: 20))
        NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.62), .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: rect.midY - 18, width: textWidth, height: 16))
    }
}
