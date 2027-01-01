import AppKit
import SwiftUI
import Combine

enum TranslationOutsideClickPolicy {
    static func shouldDismiss(isText: Bool, isVisible: Bool, clickInside: Bool,
                              menuTracking: Bool, modalInteraction: Bool) -> Bool {
        isText && isVisible && !clickInside && !menuTracking && !modalInteraction
    }
}

@MainActor
final class TranslationWindowController: NSObject, NSWindowDelegate {
    enum Mode: String, CaseIterable { case text = "Text", subtitles = "Subtitles" }
    final class Presentation: ObservableObject {
        @Published var mode: Mode
        @Published var edge: EdgeAnchor
        @Published var isTextPresented = false
        @Published var subtitleWindowKey = false
        @Published var subtitleReturnInside = true

        var open: (Mode) -> Void = { _ in }
        weak var inputEditor: TranslationInputEditor?

        @MainActor init(mode: Mode = .text) {
            self.mode = mode
            self.edge = IslandScreenResolver.currentDescriptor().edge
        }
    }
    let text: TextTranslationModel
    let subtitles: LiveSubtitleModel
    let presentation = Presentation()
    let subtitlePresentation = Presentation(mode: .subtitles)
    let edgePanels: EdgeTranslationPanels
    private let popups: EdgePopupCoordinator
    // A copy drag and a press on Stop belong to different windows.
    let hitTargets = SubtitleOverlayHitTargets()
    let subtitleHitTargets = SubtitleOverlayHitTargets()
    /// Click-to-copy of a translation and its "Copied ✓", shared with the Toolbox pane.
    let copier: PromptCopier
    /// The overlay caption's scroll position, fed by the panel's scroll events.
    let scroll = SubtitleCaptionScroll()
    /// Moves and resizes the subtitle overlay from the panel's own events.
    let frameTracker = SubtitleOverlayFrameTracker()
    /// The displays (identity and visible frame) and the island's visible
    /// frame, for placing the overlay (tests substitute them).
    var displays: () -> [SubtitleOverlayFrame.Display] = { NSScreen.screens.map(SubtitleOverlayFrame.Display.init) }
    var screens: [NSRect] { displays().map(\.frame) }
    var islandScreen: () -> NSRect = { IslandScreenResolver.currentVisibleFrame() }
    private var embedding: (id: UUID, mode: Mode)?
    var isEmbedded: Bool { embedding != nil }
    let textPanel: TranslationPanel
    let subtitlePanel: TranslationPanel
    private(set) var returnPanel: SubtitleReturnPanel?
    private var returnHitFrame: CGRect?
    private var preferences = Set<AnyCancellable>()
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    /// Offscreen fixtures supply their own clicks, independent of other apps.
    var monitorGlobalMouse = NSEvent.addGlobalMonitorForEvents(matching:handler:)
    private var menuObservers: [NSObjectProtocol] = []
    private var trackingMenus = 0
    /// Older releases autosaved both tools under the same name.
    // WHY: .project-docs/decisions/2026-11-21-compact-subtitle-overlay.md
    static let textWidthKey = "sidekey.translation.textPaletteWidth"
    static let edgeWidthKey = "sidekey.translation.edgePaletteWidth"
    static let defaultTextWidth: CGFloat = 560
    private let defaults: UserDefaults
    private var textWidth: CGFloat
    private var applyingLayout = false
    private var compactSubtitleSetup = false
    private var textHeight = EdgeTranslationLayout.editorSize.height
    private var pendingTextFit = false
    /// The user's chosen centre outlives temporary clamping at a screen edge.
    private var preferredTextCenter: NSPoint?
    private var fittedTextFrame: NSRect?

    var window: NSWindow { textPanel }
    var subtitleWindow: NSWindow { subtitlePanel }

    private func panel(for mode: Mode) -> TranslationPanel {
        mode == .text ? textPanel : subtitlePanel
    }

    init(textModel: TextTranslationModel? = nil, subtitleModel: LiveSubtitleModel? = nil,
         defaults: UserDefaults = .standard,
         pasteboard: NSPasteboard = .general, popups: EdgePopupCoordinator? = nil,
         openSettings: @escaping (AIFeature) -> Void,
         activityChanged: @escaping (Bool) -> Void) {
        self.popups = popups ?? .shared
        edgePanels = EdgeTranslationPanels(popups: popups)
        copier = TranslationView.makeCopier(pasteboard: pasteboard)
        text = textModel ?? TextTranslationModel()
        subtitles = subtitleModel ?? LiveSubtitleModel()
        self.defaults = defaults
        let storedWidth = defaults.double(forKey: Self.textWidthKey)
        textWidth = storedWidth >= 360 ? CGFloat(storedWidth) : Self.defaultTextWidth
        textPanel = TranslationPanel(size: EdgeTranslationLayout.editorSize)
        subtitlePanel = TranslationPanel(size: Self.subtitleSize)
        super.init()
        preferences = TranslationPreferences(defaults: defaults).bind(text: text, subtitles: subtitles)
        configure(.text, openSettings: openSettings)
        configure(.subtitles, openSettings: openSettings)
        // Read the previous width once. Registering an autosave name
        // would persist every temporary displacement by another panel.
        textPanel.setFrameUsingName("WhytapTranslationCompact")
        adoptTextWidth(restoredFrame: textPanel.frame)
        textPanel.delegate = self
        subtitlePanel.delegate = self
        subtitlePanel.frameTracker = frameTracker
        subtitlePanel.scroll = scroll
        frameTracker.hitTargets = subtitleHitTargets
        frameTracker.screens = { [weak self] in self?.screens ?? [] }
        frameTracker.didFinish = { [weak self] frame in self?.rememberSubtitleFrame(frame) }
        if let content = subtitlePanel.contentView { frameTracker.install(on: content) }
        let publish = { [weak self] in
            guard let self else { return }
            activityChanged(self.isEmbedded || self.textPanel.isVisible || self.subtitlePanel.isVisible
                            || self.text.isTranslating || self.subtitles.phase.isActive)
        }
        text.onActivityChange = publish
        subtitles.onActivityChange = { [weak self] in
            if let self, self.subtitles.phase == .connecting, self.subtitlePanel.isVisible,
               self.compactSubtitleSetup {
                self.placeSubtitles()
                self.updateSubtitleReturn()
                self.edgePanels.moved(self.subtitlePanel, mode: .subtitles)
            }
            publish()
        }
        scroll.$anchor.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] reading in self?.updateSubtitleReturn(reading: reading) }
            .store(in: &preferences)
        self.popups.$subtitleObstacles
            .sink { [weak self] frames in self?.updateSubtitleReturn(obstacles: frames) }
            .store(in: &preferences)
        edgePanels.onDismiss = { [weak self] mode in self?.dismiss(mode) }
        edgePanels.screenForFrame = { [weak self] frame in
            guard let self else { return nil }
            return SubtitleOverlayFrame.screen(for: frame, among: self.screens) ?? self.islandScreen()
        }
        edgePanels.isTrackingCaptions = { [weak self] in self?.frameTracker.isTracking == true }
        edgePanels.didReflow = { [weak self] in
            guard let self else { return }
            self.fittedTextFrame = self.textPanel.frame
            self.updateSubtitleReturn()
        }
        for name in [IslandScreenResolver.selectionDidChangeNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshEdgeLayout() }
                .store(in: &preferences)
        }
    }

    private func configure(_ mode: Mode, openSettings: @escaping (AIFeature) -> Void) {
        let isText = mode == .text
        let panel = panel(for: mode)
        let state = isText ? presentation : subtitlePresentation
        let targets = isText ? hitTargets : subtitleHitTargets
        state.open = { [weak self] in self?.show($0) }
        panel.title = isText ? "Whytap Translate" : "Whytap Subtitles"
        // A shared window shadow would fill the transparent space between the rows.
        panel.hasShadow = false
        panel.becomesKeyOnlyIfNeeded = !isText
        panel.minSize = isText ? NSSize(width: Self.minimumWidth, height: EdgeTranslationLayout.editorSize.height)
                               : SubtitleOverlayFrame.minimumSize
        panel.hitTargets = targets
        let host = FirstClickHostingView(rootView: TranslationView(
            text: text, subtitles: subtitles, presentation: state,
            openSettings: { [weak self] feature in
                self?.dismiss(mode)
                openSettings(feature)
            },
            close: { [weak self] in self?.dismiss(mode) },
            hitTargets: targets,
            copier: copier,
            scroll: scroll,
            fitPalette: { [weak self] height in
                self?.textHeight = height
                self?.fitTextPalette()
            }
        ))
        // The controller owns both minimums, including compact Edge frames.
        host.sizingOptions = []
        panel.contentView = host
        host.wantsLayer = true
        if isText {
            targets.copyCornerRadius = EdgeTranslationLayout.rowRadius
            panel.contentView?.layer?.masksToBounds = true
        }
    }

    func show(_ mode: Mode) {
        let panel = panel(for: mode)
        let opening = !panel.isVisible
        resize(for: mode)
        if mode == .text { prepareTextInput() }
        edgePanels.willShow(panel, mode: mode, opening: opening)
        switch mode {
        case .text:
            if textPanel.alphaValue > 0 { textPanel.makeKeyAndOrderFront(nil) }
            else { textPanel.orderFrontRegardless() }
            presentation.inputEditor?.updateInsertionPointStateAndRestartTimer(true)
            installOutsideClickMonitors()
        case .subtitles:
            // Leave focus on the call, the video or the Translate editor.
            subtitlePanel.orderFrontRegardless()
            if opening, textPanel.isVisible,
               !edgePanels.manualText, textPanel.frame.intersects(subtitlePanel.frame) {
                // A restored subtitle window owns its saved position.
                fitTextPalette()
            }
        }
        updateSubtitleReturn()
        text.onActivityChange?()
    }

    /// The hit area belongs to a child panel only when the whole button fits
    /// beside this particular display's caption. No transparent window spans
    /// the gap or enlarges the resize margin.
    private func updateSubtitleReturn(reading: Bool? = nil, obstacles: [CGRect]? = nil, opening: Bool = false) {
        guard opening || subtitlePanel.isVisible else { return }
        guard subtitlePanel.alphaValue > 0 else {
            returnPanel?.detach()
            popups.reserveSubtitleArrow(nil)
            return
        }
        let frame = subtitlePanel.frame
        let island = islandScreen()
        let visible = SubtitleOverlayFrame.screen(for: frame, among: screens) ?? island
        var occupied = obstacles ?? popups.subtitleObstacles
        occupied.append(subtitlePresentation.edge.inputLayout(in: island).ring)
        if textPanel.isVisible, textPanel.alphaValue > 0 { occupied.append(textPanel.frame) }
        let outside = SubtitleReturnLayout.outside(panel: frame, visible: visible, occupied: occupied)
        let hitFrame = outside ?? SubtitleReturnLayout.inside(panel: frame)
        if hitFrame != returnHitFrame {
            returnPanel?.targets.cancelPress()
            if subtitleHitTargets.pressed == .latest { subtitleHitTargets.cancelPress() }
            returnHitFrame = hitFrame
        }
        if subtitlePresentation.subtitleReturnInside != (outside == nil) {
            subtitlePresentation.subtitleReturnInside = outside == nil
        }
        guard !opening, let outside, reading ?? !scroll.isFollowing else {
            if returnPanel?.parent != nil { returnPanel?.detach() }
            popups.reserveSubtitleArrow(nil)
            return
        }
        let button = returnPanel ?? SubtitleReturnPanel(scroll: scroll)
        returnPanel = button
        if button.frame != outside { button.setFrame(outside, display: true) }
        if button.parent == nil { subtitlePanel.addChildWindow(button, ordered: .above) }
        if !button.isVisible { button.orderFrontRegardless() }
        popups.reserveSubtitleArrow(button.isVisible ? button.frame : nil)
    }

    /// Mount the native editor before AppKit can dispatch the first keystroke.
    /// Reopening after Tab to the result also needs an explicit responder.
    func prepareTextInput() {
        presentation.isTextPresented = true
        textPanel.animationBehavior = .none
        textPanel.contentView?.layoutSubtreeIfNeeded()
        guard let editor = presentation.inputEditor, editor.window === textPanel else { return }
        textPanel.initialFirstResponder = editor
        textPanel.makeFirstResponder(editor)
    }

    /// A move or resize by the user is the overlay's place from now on.
    private func rememberSubtitleFrame(_ frame: NSRect) {
        SubtitleOverlayFrame.save(frame, among: displays(), to: defaults)
        edgePanels.moved(subtitlePanel, mode: .subtitles, manual: true)
    }

    /// The second press only closes the window owned by this shortcut.
    func toggle(_ mode: Mode) {
        if panel(for: mode).isVisible { dismiss(mode) }
        else { show(mode) }
    }

    // WHY: .project-docs/decisions/2026-11-21-compact-subtitle-overlay.md
    static let subtitleSize = SubtitleOverlayFrame.defaultSize
    static let minimumWidth: CGFloat = 360

    func resize(for mode: Mode) {
        switch mode {
        case .text:
            presentation.edge = edgePanels.anchor
            applyTextFrame(textFrame(opening: !textPanel.isVisible))
        case .subtitles:
            subtitlePresentation.edge = edgePanels.anchor
            frameTracker.isEnabled = true
            if !subtitlePanel.isVisible {
                placeSubtitles()
                updateSubtitleReturn(opening: true)
            }
        }
    }

    func refreshEdgeLayout() {
        guard textPanel.isVisible || subtitlePanel.isVisible else { return }
        let anchor = edgePanels.anchor
        presentation.edge = anchor
        subtitlePresentation.edge = anchor
        if subtitlePanel.isVisible, !frameTracker.isTracking, !subtitlePanel.inLiveResize {
            // Automatic editors will be repositioned after the captions.
            placeSubtitles(avoidingText: textPanel.inLiveResize || edgePanels.manualText)
            edgePanels.moved(subtitlePanel, mode: .subtitles)
        }
        if textPanel.isVisible, !textPanel.inLiveResize {
            applyTextFrame(textFrame(opening: !edgePanels.manualText))
        }
        updateSubtitleReturn()
    }

    private func placeSubtitles(avoidingText: Bool = true) {
        let saved = SubtitleOverlayFrame.load(from: defaults)
        var proposed = SubtitleOverlayFrame.restored(saved: saved, displays: displays(), fallback: islandScreen())
        var minimum = SubtitleOverlayFrame.minimumSize
        compactSubtitleSetup = saved == nil
            && subtitles.phase == .idle && subtitles.lines.isEmpty && subtitles.issue == nil
        if saved == nil {
            proposed.size = EdgeTranslationLayout.captionSize(setup: compactSubtitleSetup)
            minimum.height = min(minimum.height, proposed.height)
        }
        let screen = saved == nil ? islandScreen() : SubtitleOverlayFrame.screen(for: proposed, among: screens) ?? islandScreen()
        let avoidEditor = avoidingText && (saved == nil || edgePanels.manualText || textPanel.inLiveResize)
        let frame = edgePanels.frame(for: .subtitles, proposed: proposed, opening: true, screen: screen,
                                     other: avoidEditor && textPanel.isVisible ? textPanel.frame : nil,
                                     restored: saved != nil)
        subtitlePanel.minSize = minimum
        subtitlePanel.setFrame(frame, display: subtitlePanel.isVisible)
    }

    private func applyTextFrame(_ frame: NSRect) {
        applyingLayout = true
        textPanel.setFrame(frame, display: textPanel.isVisible)
        fittedTextFrame = textPanel.frame
        applyingLayout = false
        if textPanel.isVisible { edgePanels.moved(textPanel, mode: .text) }
    }

    private func textFrame(opening: Bool) -> NSRect {
        let current = textPanel.frame
        let display = opening ? nil : SubtitleOverlayFrame.screen(for: current, among: screens)
        let screen = display ?? islandScreen()
        if display == nil {
            preferredTextCenter = nil
        } else if current != fittedTextFrame {
            // Only a move or resize outside our layout picks a new centre.
            // Compare AppKit's actual frames so pixel rounding cannot drift.
            preferredTextCenter = NSPoint(x: current.midX, y: current.midY)
        }
        let anchor = preferredTextCenter ?? NSPoint(x: screen.midX, y: screen.midY)
        let visible = screen.insetBy(dx: 16, dy: 24)
        let width = max(textPanel.minSize.width, min(edgeWidth, visible.width))
        let height = max(textPanel.minSize.height, min(textHeight, visible.height))
        let x = min(max(anchor.x - width / 2, visible.minX), visible.maxX - width)
        let y = min(max(anchor.y - height / 2, visible.minY), visible.maxY - height)
        let proposed = NSRect(x: x, y: y, width: width, height: height)
        return edgePanels.frame(for: .text, proposed: proposed, opening: opening, screen: screen,
                                other: subtitlePanel.isVisible ? subtitlePanel.frame : nil, restored: false)
    }

    /// A live resize owns the frame until mouse-up.
    private func fitTextPalette() {
        guard presentation.isTextPresented, !applyingLayout else { return }
        guard !textPanel.inLiveResize else { pendingTextFit = true; return }
        let frame = textFrame(opening: false)
        if frame != textPanel.frame { applyTextFrame(frame) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard !edgePanels.isReflowing else { return }
        updateSubtitleReturn()
        if notification.object as? NSWindow === textPanel { fitTextPalette() }
    }

    private func installOutsideClickMonitors() {
        guard localMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleMouseDown(at: event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation,
                                  in: event.window)
            return event // Let the clicked window receive its original click.
        }
        globalMouseMonitor = monitorGlobalMouse(mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMouseDown(at: NSEvent.mouseLocation, in: nil) }
        }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackingMenus += 1 }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trackingMenus = max(0, self.trackingMenus - 1)
                }
            }
        ]
    }

    func handleMouseDown(at point: NSPoint, in eventWindow: NSWindow?) {
        // The user can reach the other tool or scroll its captions mid-request.
        if eventWindow === subtitlePanel || eventWindow is SubtitleReturnPanel || eventWindow is EdgeFanPanel { return }
        guard TranslationOutsideClickPolicy.shouldDismiss(
            isText: true, isVisible: textPanel.isVisible,
            clickInside: eventWindow === textPanel || textPanel.frame.contains(point),
            menuTracking: trackingMenus > 0,
            modalInteraction: NSApp.modalWindow != nil || textPanel.attachedSheet != nil
        ) else { return }
        dismiss(.text)
    }

    private func removeOutsideClickMonitors() {
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        localMouseMonitor = nil; globalMouseMonitor = nil
        menuObservers.forEach(NotificationCenter.default.removeObserver)
        menuObservers = []; trackingMenus = 0
    }

    func dismiss(_ mode: Mode) {
        let panel = panel(for: mode)
        switch mode {
        case .text:
            hitTargets.cancelPress()
            presentation.isTextPresented = false
            removeOutsideClickMonitors()
        case .subtitles:
            returnPanel?.detach()
            popups.reserveSubtitleArrow(nil)
            subtitleHitTargets.cancelPress()
            frameTracker.isEnabled = false
        }
        panel.orderOut(nil)
        edgePanels.hidden(panel, mode: mode)
        if mode == .text { updateSubtitleReturn() }
        cancel(mode)
    }

    @discardableResult
    func beginEmbedding(_ mode: Mode) -> UUID {
        let id = UUID()
        let previous = embedding?.mode
        embedding = (id, mode)
        // SwiftUI can present the new pane before the old pane disappears.
        if let previous, previous != mode, !panel(for: previous).isVisible { cancel(previous) }
        text.onActivityChange?()
        return id
    }

    @discardableResult
    func endEmbedding(_ id: UUID? = nil) -> Task<Void, Never>? {
        guard let current = embedding, id == nil || id == current.id else { return nil }
        embedding = nil
        // A visible text editor cannot own an invisible audio session.
        let cleanup = panel(for: current.mode).isVisible ? nil : cancel(current.mode)
        text.onActivityChange?()
        return cleanup
    }

    @discardableResult
    private func cancel(_ mode: Mode) -> Task<Void, Never>? {
        switch mode {
        case .text: text.cancel(); return nil
        case .subtitles: return subtitles.cancel()
        }
    }

    /// App-wide cancellation on sleep and quit.
    @discardableResult
    func cancel() -> Task<Void, Never> { text.cancel(); return subtitles.cancel() }

    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === subtitlePanel { subtitlePresentation.subtitleWindowKey = true }
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === subtitlePanel { subtitlePresentation.subtitleWindowKey = false }
    }

    func windowWillClose(_ notification: Notification) {
        dismiss(notification.object as? NSWindow === subtitlePanel ? .subtitles : .text)
    }

    func windowDidMove(_ notification: Notification) {
        guard !edgePanels.isReflowing else { return }
        updateSubtitleReturn()
        if notification.object as? NSWindow === subtitlePanel, frameTracker.isTracking {
            edgePanels.moved(subtitlePanel, mode: .subtitles)
        }
        guard !applyingLayout, notification.object as? NSWindow === textPanel,
              textPanel.isVisible, !textPanel.inLiveResize, textPanel.frame != fittedTextFrame else { return }
        preferredTextCenter = NSPoint(x: textPanel.frame.midX, y: textPanel.frame.midY)
        edgePanels.moved(textPanel, mode: .text, manual: true)
    }

    /// A user's resize of the text palette is its new width.
    func windowDidResize(_ notification: Notification) {
        guard !edgePanels.isReflowing else { return }
        updateSubtitleReturn()
        if notification.object as? NSWindow === subtitlePanel, frameTracker.isTracking {
            edgePanels.moved(subtitlePanel, mode: .subtitles)
        }
        guard !applyingLayout, notification.object as? NSWindow === textPanel,
              textPanel.frame != fittedTextFrame else { return }
        rememberTextWidth(textPanel.frame.width)
        if textPanel.isVisible {
            preferredTextCenter = NSPoint(x: textPanel.frame.midX, y: textPanel.frame.midY)
            edgePanels.moved(textPanel, mode: .text, manual: true)
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if notification.object as? NSWindow === subtitlePanel {
            if !frameTracker.isTracking { rememberSubtitleFrame(subtitlePanel.frame) }
        } else {
            if pendingTextFit {
                pendingTextFit = false
                fitTextPalette()
            }
            edgePanels.moved(textPanel, mode: .text)
        }
    }

    /// Once per Mac: until this version stores the palette width, the shared
    /// autosaved frame belonged to the previous version, whose text palette
    /// used it too. Keep that width unless the frame is a subtitles window
    /// (the old window is at least 340 pt tall, this version's overlay 190 pt),
    /// then store the width so later launches never read the shared frame.
    private func adoptTextWidth(restoredFrame frame: NSRect) {
        guard defaults.object(forKey: Self.textWidthKey) == nil else { return }
        let isSubtitlesFrame = frame.height >= 340 || abs(frame.height - Self.subtitleSize.height) < 0.5
        if !isSubtitlesFrame, frame.width >= 360 { textWidth = frame.width }
        defaults.set(Double(textWidth), forKey: Self.textWidthKey)
    }

    private var edgeWidth: CGFloat {
        let stored = CGFloat(defaults.double(forKey: Self.edgeWidthKey))
        if stored >= Self.minimumWidth { return stored }
        // The old palette persisted its default even without a user resize.
        return textWidth == Self.defaultTextWidth ? EdgeTranslationLayout.editorSize.width : textWidth
    }

    private func rememberTextWidth(_ width: CGFloat) {
        if width >= Self.minimumWidth, abs(width - edgeWidth) >= 0.5 {
            defaults.set(Double(width), forKey: Self.edgeWidthKey)
        }
    }

    deinit {
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        menuObservers.forEach(NotificationCenter.default.removeObserver)
    }
}

/// The subtitle overlay never takes keyboard focus, so it is not the key
/// window when the user reaches for Stop or ×. Without this, AppKit spends
/// that first click making the panel key and the button never sees it.
// WHY: .project-docs/decisions/2026-11-23-subtitle-steady-overlay.md
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class TranslationPanel: NSPanel {
    convenience init(size: NSSize) {
        self.init(contentRect: NSRect(origin: .zero, size: size),
                  styleMask: [.borderless, .resizable, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        appearance = NSAppearance(named: .darkAqua)
    }

    var hitTargets: SubtitleOverlayHitTargets?
    var frameTracker: SubtitleOverlayFrameTracker?
    var scroll: SubtitleCaptionScroll?
    override var canBecomeKey: Bool { alphaValue > 0 }

    // The overlay's buttons take their click here, where it always arrives,
    // not through the first-mouse bridge that can drop it. The rest of the
    // subtitle box moves the overlay, its edges resize it, and a scroll
    // scrolls its caption.
    // WHY: .project-docs/decisions/2026-11-23-subtitle-pairs-close-speed.md
    // WHY: .project-docs/decisions/2026-11-25-subtitle-overlay-move-resize-scroll.md
    override func sendEvent(_ event: NSEvent) {
        if frameTracker?.isTracking == true, frameTracker?.handle(event, in: self) == true { return }
        if let hitTargets, hitTargets.handle(event, in: self) { return }
        if let frameTracker, frameTracker.handle(event, in: self) { return }
        if event.type == .scrollWheel, frameTracker?.isEnabled == true, let scroll {
            scroll.scroll(with: event)
            return
        }
        super.sendEvent(event)
    }
    override func cancelOperation(_ sender: Any?) { close() }
}
