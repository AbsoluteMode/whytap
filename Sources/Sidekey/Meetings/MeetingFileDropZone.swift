import AppKit
import os.log

/// The island as a drop target for audio files.
///
/// When an audio or video file starts being dragged anywhere, a drop area
/// appears under the island ("Drop the recording here"); it lights up while the file is over
/// it; on a drop the file is drawn up into the island, a check mark ("Added")
/// answers, and the area follows the file into the island.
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
    /// Clear room around the area inside the panel, so the "release now" lift
    /// and its ring are not cut off at the panel's edge.
    nonisolated static let motionMargin: CGFloat = 12
    /// How long the check mark stays after a drop.
    nonisolated static let acceptedDuration: Duration = .milliseconds(1_300)
    /// How long "Not added" stays after a drop that was not taken.
    nonisolated static let refusedDuration: Duration = .milliseconds(1_800)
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
    /// `false` while the island's eye is closed ("Hide Hover and Music"): no
    /// area comes up for a drag and no drop is taken.
    private let isEnabled: @MainActor () -> Bool
    private let onHover: @MainActor (Bool) -> Void
    private let onDrop: @MainActor ([URL]) -> Bool

    /// The drag destination. Made once and hosted by the panel, so the whole
    /// drop path can be driven from its `NSDraggingDestination` entry points.
    private(set) lazy var areaView = MeetingFileDropAreaView(
        isEnabled: { [weak self] in self?.isEnabled() ?? false },
        onHover: { [weak self] in self?.hoverChanged($0) },
        onDrop: { [weak self] in self?.dropped($0) ?? false },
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
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool
    ) {
        self.islandFrame = islandFrame
        self.isEnabled = isEnabled
        self.onHover = onHover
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
        onHover(hovering)
    }

    private func dropped(_ urls: [URL]) -> Bool {
        let accepted = isEnabled() && onDrop(urls)
        os_log("drop (files: %{public}d, accepted: %{public}d)", log: Self.log, type: .info,
               urls.count, accepted ? 1 : 0)
        if accepted {
            areaView.playAccepted()
            scheduleHide(after: Self.acceptedDuration, animated: true)
        } else {
            // Never silent: the area says the file was not taken.
            areaView.phase = .refused
            scheduleHide(after: Self.refusedDuration, animated: false)
        }
        return accepted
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
        onHover(false)
        guard animated else {
            panel.orderOut(nil)
            areaView.reset()
            return
        }
        let generation = showGeneration
        areaView.playDismiss { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            self.panel?.orderOut(nil)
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

/// Draws the drop area and is the drag destination for the whole panel (the
/// island's own rectangle above the area takes the drop too).
///
/// Motion follows the island's springs (`IslandHoverReorderMotion`): on a
/// drop a file chip is drawn from the pointer up into the island, the check
/// mark pops in, and at the end the area itself is taken up into the island.
/// With Reduce Motion nothing moves: the check mark replaces the hint and the
/// area fades.
final class MeetingFileDropAreaView: NSView {
    enum Phase { case waiting, targeted, accepted, refused }

    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "file-drop")

    var phase: Phase = .waiting {
        didSet {
            guard phase != oldValue else { return }
            needsDisplay = true
            if phase == .targeted { startReadyMotion() } else if oldValue == .targeted { stopReadyMotion() }
        }
    }
    /// A drop was answered (taken or not): the area stays for its answer and
    /// the end of the drag session must not hide it.
    var isSettled: Bool { intakeInProgress || phase == .accepted || phase == .refused }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The file chip on its way into the island (`nil` when nothing moves).
    private(set) var intakeLayer: CALayer?
    private var intakeInProgress = false
    private var motionGeneration = 0
    /// Where the last drop landed, in view coordinates.
    private var dropPoint: NSPoint?

    private let isEnabled: @MainActor () -> Bool
    private let onHover: @MainActor (Bool) -> Void
    private let onDrop: @MainActor ([URL]) -> Bool
    private let onEnd: @MainActor () -> Void

    init(
        isEnabled: @escaping @MainActor () -> Bool = { true },
        onHover: @escaping @MainActor (Bool) -> Void,
        onDrop: @escaping @MainActor ([URL]) -> Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
        self.isEnabled = isEnabled
        self.onHover = onHover
        self.onDrop = onDrop
        self.onEnd = onEnd
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drop an audio or video file here to make meeting notes")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Motion

    /// How long the file chip travels before the check mark shows.
    static let intakeDuration: TimeInterval = 0.26
    static let dismissDuration: TimeInterval = 0.24

    /// The middle of the island's rectangle at the top of the panel.
    private var islandPoint: NSPoint {
        let islandHeight = max(0, bounds.height - MeetingFileDropZone.areaHeight - MeetingFileDropZone.areaGap
            - MeetingFileDropZone.motionMargin)
        return NSPoint(x: bounds.midX, y: bounds.maxY - islandHeight / 2)
    }

    /// A Core Animation spring from SwiftUI's `response` / `dampingFraction`.
    private static func spring(_ keyPath: String, response: Double, dampingFraction: Double) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = pow(2 * .pi / response, 2)
        animation.damping = 4 * .pi * dampingFraction / response
        animation.duration = animation.settlingDuration
        return animation
    }

    /// `scale` around `point` (a layer-backed view's anchor is its origin).
    private static func scale(_ scale: CGFloat, around point: NSPoint) -> CATransform3D {
        var transform = CATransform3DMakeTranslation(point.x, point.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -point.x, -point.y, 0)
    }

    /// The ring that breathes out of the area while a drop will be taken.
    private(set) var readyRing: CAShapeLayer?

    private var areaCenter: NSPoint { NSPoint(x: areaRect.midX, y: areaRect.midY) }

    private func makeRing(color: NSColor) -> CAShapeLayer {
        let ring = CAShapeLayer()
        ring.bounds = CGRect(origin: .zero, size: areaRect.size)
        ring.position = areaCenter
        ring.path = CGPath(roundedRect: ring.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 2
        ring.opacity = 0
        return ring
    }

    /// "You can let go now": the area lifts toward the pointer on the
    /// island's "lift" spring and a ring keeps breathing out of it. With
    /// Reduce Motion only the drawn state changes (solid border, "Release to add").
    private func startReadyMotion() {
        guard !reduceMotion(), let layer, readyRing == nil else { return }
        let lift = Self.spring("transform", response: 0.24, dampingFraction: 0.82)
        lift.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        lift.toValue = NSValue(caTransform3D: Self.scale(1.035, around: areaCenter))
        lift.fillMode = .forwards
        lift.isRemovedOnCompletion = false
        layer.add(lift, forKey: "ready")

        let ring = makeRing(color: .white)
        layer.addSublayer(ring)
        readyRing = ring
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = 1.07
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.75
        fade.toValue = 0
        let breath = CAAnimationGroup()
        breath.animations = [grow, fade]
        breath.duration = 1.1
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(breath, forKey: "breath")
    }

    private func stopReadyMotion() {
        readyRing?.removeFromSuperlayer()
        readyRing = nil
        guard let layer, layer.animation(forKey: "ready") != nil else { return }
        layer.removeAnimation(forKey: "ready")
        guard !reduceMotion() else { return }
        // Settles back on the island's "land" spring.
        let land = Self.spring("transform", response: 0.34, dampingFraction: 0.9)
        land.fromValue = NSValue(caTransform3D: Self.scale(1.035, around: areaCenter))
        land.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(land, forKey: "land")
    }

    /// One ring going out as the check mark lands.
    private func playBurst() {
        guard let layer else { return }
        let ring = makeRing(color: .systemGreen)
        layer.addSublayer(ring)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = 1.09
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let burst = CAAnimationGroup()
        burst.animations = [grow, fade]
        burst.duration = 0.55
        burst.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(burst, forKey: "burst")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ring.removeFromSuperlayer() }
    }

    /// Back to the waiting area, with nothing in motion.
    func reset() {
        motionGeneration += 1
        intakeInProgress = false
        dropPoint = nil
        intakeLayer?.removeFromSuperlayer()
        intakeLayer = nil
        layer?.removeAllAnimations()
        layer?.opacity = 1
        phase = .waiting
    }

    /// The drop was taken: the file goes into the island, then the check mark.
    func playAccepted() {
        guard !reduceMotion(), let layer else {
            phase = .accepted
            return
        }
        motionGeneration += 1
        let generation = motionGeneration
        intakeInProgress = true
        stopReadyMotion()
        let from = dropPoint ?? NSPoint(x: areaRect.midX, y: areaRect.midY)
        let target = islandPoint

        let chip = CALayer()
        chip.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        chip.position = target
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
            self.phase = .accepted
            // The check mark pops in on the island's "lift" spring.
            let center = NSPoint(x: self.areaRect.midX, y: self.areaRect.midY)
            let pop = Self.spring("transform", response: 0.24, dampingFraction: 0.62)
            pop.fromValue = NSValue(caTransform3D: Self.scale(0.94, around: center))
            pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            self.layer?.add(pop, forKey: "pop")
            self.playBurst()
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

    // MARK: Drawing

    private var areaRect: NSRect {
        let margin = MeetingFileDropZone.motionMargin
        return NSRect(x: margin, y: margin, width: bounds.width - margin * 2,
                      height: MeetingFileDropZone.areaHeight).insetBy(dx: 2, dy: 2)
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
        case .refused:
            NSColor.systemOrange.setStroke()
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
        case .refused:
            (symbol, title, detail) = ("exclamationmark.circle.fill", "Not added", "Whytap takes audio and video files")
        }
        // Palette: the glyph inside a filled circle first, then the circle.
        let palette: [NSColor]
        switch phase {
        case .waiting: palette = [.white]
        case .targeted: palette = [.black, .white]
        case .accepted: palette = [.white, .systemGreen]
        case .refused: palette = [.black, .systemOrange]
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

    /// Every step is logged (counts only, never names or paths): a drop that
    /// does not arrive must be traceable in the owner's log.
    private func trace(_ step: StaticString, _ count: Int) {
        os_log(step, log: Self.log, type: .info, count)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEnabled() else { return [] }
        let count = audioFiles(sender).count
        trace("drag entered the drop area (audio files: %{public}d)", count)
        guard count > 0 else { return [] }
        if !isSettled { phase = .targeted }
        onHover(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isEnabled() && !audioFiles(sender).isEmpty ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        trace("drag left the drop area (%{public}d)", 0)
        if phase == .targeted { phase = .waiting }
        onHover(false)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEnabled() else { return false }
        let count = audioFiles(sender).count
        trace("drop offered (audio files: %{public}d)", count)
        return count > 0
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEnabled() else { return false }
        dropPoint = convert(sender.draggingLocation, from: nil)
        let files = audioFiles(sender)
        trace("drop performed (audio files: %{public}d)", files.count)
        return onDrop(files)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        trace("drag session ended (%{public}d)", 0)
        onEnd()
    }
}
