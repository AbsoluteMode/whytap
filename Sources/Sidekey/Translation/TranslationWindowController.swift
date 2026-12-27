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
        @Published var edge: EdgeAnchor?
        @Published var isTextPresented = false

        var open: (Mode) -> Void = { _ in }
        weak var inputEditor: TranslationInputEditor?

        init(mode: Mode = .text) { self.mode = mode }
    }
    let text: TextTranslationModel
    let subtitles: LiveSubtitleModel
    let presentation = Presentation()
    let subtitlePresentation = Presentation(mode: .subtitles)
    let edgePanels = EdgeTranslationPanels()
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
    private var textHeight = TranslationPaletteLayout.compactHeight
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
         pasteboard: NSPasteboard = .general,
         openSettings: @escaping (AIFeature) -> Void,
         activityChanged: @escaping (Bool) -> Void) {
        copier = TranslationView.makeCopier(pasteboard: pasteboard)
        text = textModel ?? TextTranslationModel()
        subtitles = subtitleModel ?? LiveSubtitleModel()
        self.defaults = defaults
        let storedWidth = defaults.double(forKey: Self.textWidthKey)
        textWidth = storedWidth >= 360 ? CGFloat(storedWidth) : Self.defaultTextWidth
        textPanel = TranslationPanel(size: NSSize(width: Self.defaultTextWidth,
                                                 height: TranslationPaletteLayout.compactHeight))
        subtitlePanel = TranslationPanel(size: Self.subtitleSize)
        super.init()
        preferences = TranslationPreferences(defaults: defaults).bind(text: text, subtitles: subtitles)
        configure(.text, openSettings: openSettings)
        configure(.subtitles, openSettings: openSettings)
        // Only the text palette still uses this legacy autosave name.
        textPanel.setFrameAutosaveName("WhytapTranslationCompact")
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
                self.edgePanels.moved(self.subtitlePanel, mode: .subtitles)
            }
            publish()
        }
        edgePanels.onDismiss = { [weak self] mode in self?.dismiss(mode) }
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
        panel.hasShadow = isText
        panel.becomesKeyOnlyIfNeeded = !isText
        panel.minSize = isText ? NSSize(width: Self.minimumWidth, height: 120) : SubtitleOverlayFrame.minimumSize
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
        // Subtitles draw their own shadow inside the transparent panel.
        if isText {
            panel.contentView?.layer?.cornerRadius = 16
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
            textPanel.makeKeyAndOrderFront(nil)
            presentation.inputEditor?.updateInsertionPointStateAndRestartTimer(true)
            installOutsideClickMonitors()
        case .subtitles:
            // Leave focus on the call, the video or the Translate editor.
            subtitlePanel.orderFrontRegardless()
        }
        text.onActivityChange?()
    }

    /// Mount the native editor before AppKit can dispatch the first keystroke.
    /// Reopening after Tab to the result also needs an explicit responder.
    func prepareTextInput() {
        presentation.isTextPresented = true
        textPanel.animationBehavior = presentation.edge == nil ? .default : .none
        textPanel.contentView?.layoutSubtreeIfNeeded()
        guard let editor = presentation.inputEditor, editor.window === textPanel else { return }
        textPanel.initialFirstResponder = editor
        textPanel.makeFirstResponder(editor)
    }

    /// The subtitle overlay's frame for this launch and these displays.
    func subtitleFrame() -> NSRect {
        SubtitleOverlayFrame.restored(saved: SubtitleOverlayFrame.load(from: defaults), displays: displays(),
                                      fallback: islandScreen())
    }

    /// A move or resize by the user is the overlay's place from now on.
    private func rememberSubtitleFrame(_ frame: NSRect) {
        SubtitleOverlayFrame.save(frame, among: displays(), to: defaults)
        edgePanels.moved(subtitlePanel, mode: .subtitles)
    }

    /// The second press only closes the window owned by this shortcut.
    func toggle(_ mode: Mode, readSelection: () -> String? = { nil }) {
        if panel(for: mode).isVisible {
            dismiss(mode)
            return
        }
        // Capture before focus changes. Use the native editor synchronously so
        // the first keystroke or Drop continues at the end of the new draft.
        let selection = mode == .text ? readSelection() : nil
        show(mode)
        guard let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let editor = presentation.inputEditor, editor.window === textPanel else {
            text.input = selection
            return
        }
        editor.insertText(selection, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }

    // WHY: .project-docs/decisions/2026-11-21-compact-subtitle-overlay.md
    static let subtitleSize = SubtitleOverlayFrame.defaultSize
    static let minimumWidth: CGFloat = 360

    func resize(for mode: Mode) {
        switch mode {
        case .text:
            setTextAnchor(edgePanels.anchor)
            applyTextFrame(textFrame(opening: !textPanel.isVisible))
        case .subtitles:
            subtitlePresentation.edge = edgePanels.anchor
            frameTracker.isEnabled = true
            if !subtitlePanel.isVisible { placeSubtitles() }
        }
    }

    func refreshEdgeLayout() {
        guard textPanel.isVisible || subtitlePanel.isVisible else { return }
        let anchor = edgePanels.anchor
        guard anchor != nil || presentation.edge != nil || subtitlePresentation.edge != nil else { return }
        setTextAnchor(anchor)
        subtitlePresentation.edge = anchor
        if subtitlePanel.isVisible, !frameTracker.isTracking, !subtitlePanel.inLiveResize {
            // The editor will be placed next. Do not treat its old frame as occupied.
            placeSubtitles(avoidingText: textPanel.inLiveResize)
            edgePanels.moved(subtitlePanel, mode: .subtitles)
        }
        if textPanel.isVisible, !textPanel.inLiveResize {
            applyTextFrame(textFrame(opening: true))
        }
    }

    private func setTextAnchor(_ anchor: EdgeAnchor?) {
        let changedMode = (presentation.edge == nil) != (anchor == nil)
        presentation.edge = anchor
        guard changedMode else { return }
        let compact = EdgeTranslationLayout.editorSize.height
        // A shared window shadow would fill the transparent space between Edge rows.
        textPanel.hasShadow = anchor == nil
        hitTargets.copyCornerRadius = anchor == nil ? 0 : EdgeTranslationLayout.rowRadius
        textPanel.contentView?.layer?.cornerRadius = anchor == nil ? 16 : 0
        textHeight = anchor == nil ? TranslationPaletteLayout.compactHeight : compact
        applyingLayout = true
        textPanel.minSize = NSSize(width: Self.minimumWidth, height: anchor == nil ? 120 : compact)
        applyingLayout = false
    }

    private func placeSubtitles(avoidingText: Bool = true) {
        let saved = SubtitleOverlayFrame.load(from: defaults)
        var proposed = SubtitleOverlayFrame.restored(saved: saved, displays: displays(), fallback: islandScreen())
        var minimum = SubtitleOverlayFrame.minimumSize
        compactSubtitleSetup = subtitlePresentation.edge != nil && saved == nil
            && subtitles.phase == .idle && subtitles.lines.isEmpty && subtitles.issue == nil
        if subtitlePresentation.edge != nil, saved == nil {
            proposed.size = EdgeTranslationLayout.captionSize(setup: compactSubtitleSetup)
            minimum.height = min(minimum.height, proposed.height)
        }
        let screen = saved == nil ? islandScreen() : SubtitleOverlayFrame.screen(for: proposed, among: screens) ?? islandScreen()
        let frame = edgePanels.frame(for: .subtitles, proposed: proposed, opening: true, screen: screen,
                                     other: avoidingText && textPanel.isVisible ? textPanel.frame : nil,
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
        let desiredWidth = presentation.edge == nil ? textWidth : edgeWidth
        let width = max(textPanel.minSize.width, min(desiredWidth, visible.width))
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
        if eventWindow === subtitlePanel || eventWindow is EdgeFanPanel { return }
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
            subtitleHitTargets.cancelPress()
            frameTracker.isEnabled = false
        }
        panel.orderOut(nil)
        edgePanels.hidden(panel, mode: mode)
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

    func windowWillClose(_ notification: Notification) {
        dismiss(notification.object as? NSWindow === subtitlePanel ? .subtitles : .text)
    }

    func windowDidMove(_ notification: Notification) {
        guard !applyingLayout, notification.object as? NSWindow === textPanel,
              textPanel.isVisible, !textPanel.inLiveResize, textPanel.frame != fittedTextFrame else { return }
        edgePanels.moved(textPanel, mode: .text, manual: true)
    }

    /// A user's resize of the text palette is its new width.
    func windowDidResize(_ notification: Notification) {
        guard !applyingLayout, notification.object as? NSWindow === textPanel else { return }
        rememberTextWidth(textPanel.frame.width)
        if textPanel.isVisible { edgePanels.moved(textPanel, mode: .text) }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if notification.object as? NSWindow === subtitlePanel {
            if !frameTracker.isTracking { rememberSubtitleFrame(subtitlePanel.frame) }
        } else if pendingTextFit {
            pendingTextFit = false
            fitTextPalette()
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
        if presentation.edge != nil {
            if width >= Self.minimumWidth, abs(width - edgeWidth) >= 0.5 {
                defaults.set(Double(width), forKey: Self.edgeWidthKey)
            }
            return
        }
        guard width >= 360, abs(width - textWidth) >= 0.5 else { return }
        textWidth = width
        defaults.set(Double(width), forKey: Self.textWidthKey)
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
    override var canBecomeKey: Bool { true }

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
