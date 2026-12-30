import AppKit
import SwiftUI

enum IslandAgentComposerOutsideClickPolicy {
    enum Press { case wait, dismiss, drag }

    static func outsidePress(buttonDown: Bool, dragCountChanged: Bool) -> Press {
        if dragCountChanged { return .drag }
        return buttonDown ? .wait : .dismiss
    }

    static func shouldCancel(composerVisible: Bool, clickInComposerPanel: Bool) -> Bool {
        composerVisible && !clickInComposerPanel
    }
}

@MainActor
final class IslandAgentComposerPanel: NSPanel {
    private static let textHorizontalInset: CGFloat = 14
    private static let textVerticalInset: CGFloat = 7
    private static let fontSize: CGFloat = 12

    private let rootView = AgentComposerDropTarget(frame: .zero)
    let attachments = AgentComposerAttachments()
    private let strip = AgentAttachmentStrip()
    private var field = NSRect.zero
    private var visibleArea = NSRect.zero
    private var ring = NSRect.zero
    private var picker: NSOpenPanel?
    private var outsidePress: Timer?
    private var submitFiles: ((String, [AgentAttachment]) -> Void)?
    var onLayoutChange: (() -> Void)?
    var occupiedFrames: [CGRect] {
        guard isVisible else { return [] }
        return attachments.items.isEmpty ? [frame] : [frame, strip.frame]
    }
    var acceptsAttachments: Bool { submitFiles != nil }

    private var edgeBackdrop: NSHostingView<EdgePanelSurface>?
    private let placeholderLabel = AgentComposerPlaceholder(labelWithString: IslandAgentWingView.composerPlaceholder)
    private let scrollView = NSScrollView(frame: .zero)
    private let textView = IslandAgentComposerTextView(frame: .zero)

    private var submitHandler: (String) -> Void = { _ in }
    private var cancelHandler: () -> Void = {}
    private var textChangedHandler: (String) -> Void = { _ in }
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [
            // macOS 13+: lets a high-level (`.screenSaver`) overlay appear
            // inside ANOTHER app's full-screen Space. Without it these
            // surfaces vanish over a foreign fullscreen window (e.g. Dia /
            // Chromium); the history strip avoids this only by sitting at the
            // lower `.statusBar` level, where `.canJoinAllSpaces` alone suffices.
            // WHY: docs/decisions/2026-06-24-overlay-foreign-fullscreen.md
            .canJoinAllApplications,
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false

        configureRootView()
        configureTextView()
        configureScrollView()
        attachments.onChange = { [weak self] in self?.refreshAttachments() }
        strip.remove = { [weak self] id in
            guard let self else { return }
            attachments.remove(id)
            makeFirstResponder(textView)
        }
        configurePlaceholder()
        contentView = rootView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(
        frame targetFrame: NSRect,
        ring: NSRect, visibleArea: NSRect,
        submitFiles: ((String, [AgentAttachment]) -> Void)?,
        placeholder: String = IslandAgentWingView.composerPlaceholder,
        submit: @escaping (String) -> Void,
        cancel: @escaping () -> Void,
        textChanged: @escaping (String) -> Void = { _ in }
    ) {
        setUpAttachments(at: targetFrame, ring: ring, visibleArea: visibleArea, submitFiles: submitFiles)
        submitHandler = submit
        cancelHandler = cancel
        textChangedHandler = textChanged
        setPlaceholder(placeholder)
        textView.string = ""
        scrollView.contentView.scroll(to: .zero)
        textChanged("")
        placeholderLabel.isHidden = false
        setFrame(targetFrame, display: false)
        layoutComposerSubviews()
        EdgeWindowArrival.prepare(self, from: IslandScreenResolver.currentDescriptor().edge.side,
                                  backdrop: edgeBackdrop)

        // Same overlay pattern as the old bottom-centre AgentPanel: stay
        // non-activating so the panel joins the current full-screen Space
        // instead of pulling Whytap into a different Space.
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
        onLayoutChange?()
        installOutsideClickMonitors()
        focusTextView()
    }

    func reposition(to targetFrame: NSRect, ring: NSRect, visibleArea: NSRect) {
        guard isVisible, field != targetFrame || self.ring != ring || self.visibleArea != visibleArea else { return }
        self.field = targetFrame
        self.ring = ring
        self.visibleArea = visibleArea
        refreshAttachments()
    }

    func hide() {
        removeOutsideClickMonitors()
        let open = picker
        picker = nil
        open?.cancel(nil)
        submitFiles = nil
        rootView.receive = nil
        textView.attachmentTarget = nil
        textView.chooseFile = nil
        attachments.clear()
        if isKeyWindow {
            resignKey()
        }
        let wasVisible = isVisible
        orderOut(nil)
        textView.string = ""
        textChangedHandler("")
        placeholderLabel.isHidden = false
        if wasVisible { onLayoutChange?() }
    }

    override func close() {
        hide()
    }

    deinit {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func configureRootView() {
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        rootView.autoresizingMask = [.width, .height]
        rootView.addSubview(scrollView)
        rootView.addSubview(placeholderLabel)
    }

    private func configureTextView() {
        textView.onAttachmentCommand = { [weak self] command in self?.strip.handle(command) ?? false }
        textView.onEditorClick = { [weak self] in self?.strip.clearFocus() }
        textView.onSubmit = { [weak self] text in
            guard self?.picker == nil else { return }
            guard let files = self?.attachments.submission else {
                self?.strip.revealError()
                return
            }
            guard let self else { return }
            let submit = submitHandler
            let sendFiles = submitFiles
            // M4: the user submitted the agent text composer (Return). Emit
            // the control click — never the typed `text` (no content/PII).
            hide()
            if files.isEmpty { submit(text) } else { sendFiles?(text, files) }
        }
        textView.onCancel = { [weak self] in
            self?.cancelAndHide()
        }
        textView.onTextChanged = { [weak self] in
            guard let self else { return }
            strip.clearFocus()
            placeholderLabel.isHidden = !textView.string.isEmpty
            textChangedHandler(textView.string)
        }

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = NSColor.white.withAlphaComponent(0.92)
        // AppKit redraws only its own insertion rect on each blink.
        textView.insertionPointColor = NSColor(white: 1, alpha: 0.88)
        textView.font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        textView.alignment = .left
        textView.textContainerInset = NSSize(width: 0, height: Self.textVerticalInset)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.maximumNumberOfLines = 1
        textView.textContainer?.lineBreakMode = .byClipping
        // Single-line field that scrolls horizontally to follow the caret.
        // The container must NOT track the view width: width-tracking clamps
        // the line to the visible width, so an overflowing query gets its tail
        // clipped (first chars pinned) instead of scrolling. Free width +
        // horizontal resize lets the line extend and the enclosing scroll view
        // reveal the caret end.
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.heightTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = [.height]
        textView.typingAttributes = [
            .font: textView.font as Any,
            .foregroundColor: textView.textColor as Any,
        ]
    }

    private func configureScrollView() {
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        // Clip the document view to the field: at the composing cap the line
        // scrolls, and the off-screen head/tail must not paint past the field
        // (onto the placeholder, the capsule edge, or the desktop).
        scrollView.contentView.clipsToBounds = true
        scrollView.autoresizingMask = [.width, .height]
        scrollView.documentView = textView
    }

    private func setPlaceholder(_ text: String) {
        placeholderLabel.stringValue = text
        textView.setAccessibilityLabel(text)
        textView.setAccessibilityPlaceholderValue(text)
    }

    private func configurePlaceholder() {
        setPlaceholder(placeholderLabel.stringValue)
        placeholderLabel.setAccessibilityElement(false)
        placeholderLabel.font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        placeholderLabel.textColor = NSColor.white.withAlphaComponent(0.42)
        placeholderLabel.backgroundColor = .clear
        placeholderLabel.isBordered = false
        placeholderLabel.isEditable = false
        placeholderLabel.isSelectable = false
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.autoresizingMask = [.width, .height]
    }

    private func focusTextView() {
        DispatchQueue.main.async { [weak self] in
            guard let self, isVisible else { return }
            makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
    }

    private func layoutComposerSubviews() {
        let bounds = NSRect(origin: .zero, size: frame.size)
        rootView.frame = bounds

        // Share the speech strip's glass while keeping AppKit in charge
        // of the field editor, selection, horizontal scroll and caret.
        let backdrop = edgeBackdrop ?? NSHostingView(rootView: EdgePanelSurface(capsule: true))
        if edgeBackdrop == nil {
            backdrop.sizingOptions = []
            rootView.addSubview(backdrop, positioned: .below, relativeTo: scrollView)
            edgeBackdrop = backdrop
        }
        backdrop.frame = bounds
        // The text system uses a flipped document and the label lives in
        // its unflipped sibling. Center the actual line in both systems.
        let line = ceil(textView.layoutManager?.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: Self.fontSize))
                        ?? placeholderLabel.intrinsicContentSize.height)
        let inset = max(0, floor((bounds.height - line) / 2))
        textView.textContainerInset = NSSize(width: 0, height: inset)
        let textFrame = bounds.insetBy(dx: Self.textHorizontalInset, dy: 0)
        scrollView.frame = textFrame

        // The text view is the scroll view's document view: pin its height to
        // the visible (clip) height so it stays single-line, keep the container
        // width unbounded so the line can extend and scroll the caret into view.
        let contentHeight = scrollView.contentSize.height
        textView.minSize = NSSize(width: acceptsAttachments ? scrollView.contentSize.width : 0, height: contentHeight)
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: contentHeight
        )
        var docFrame = textView.frame
        docFrame.origin = .zero
        docFrame.size.height = contentHeight
        docFrame.size.width = max(docFrame.size.width, scrollView.contentSize.width)
        textView.frame = docFrame

        let height = ceil(placeholderLabel.intrinsicContentSize.height)
        placeholderLabel.frame = NSRect(x: textFrame.minX - 2, y: floor(textFrame.midY - height / 2),
                                        width: textFrame.width, height: height)
    }

    func setUpAttachments(at frame: NSRect, ring: NSRect, visibleArea: NSRect,
                          submitFiles: ((String, [AgentAttachment]) -> Void)?) {
        field = frame
        self.ring = ring
        self.visibleArea = visibleArea
        self.submitFiles = submitFiles
        // Like MeetingFileDropZone, the destination must be below the
        // system dragging level. The nonactivating panel still owns focus.
        level = acceptsAttachments ? .popUpMenu : .screenSaver
        guard acceptsAttachments else { return }
        rootView.receive = { [weak self] sources in
            guard let self, acceptsAttachments else { return }
            outsidePress?.invalidate()
            attachments.add(sources)
            if isVisible { makeKey() }
            makeFirstResponder(textView)
        }
        textView.attachmentTarget = rootView
        textView.chooseFile = { [weak self] in self?.chooseAttachments() }
    }

    private func refreshAttachments() {
        guard !field.isEmpty else { return }
        let items = attachments.items
        let target = items.isEmpty ? field : AgentAttachmentStrip.adjustedField(field, in: visibleArea)
        if frame != target {
            setFrame(target, display: false)
            layoutComposerSubviews()
        }
        strip.update(items, field: target, ring: ring, in: visibleArea)
        if items.isEmpty {
            if strip.parent === self { removeChildWindow(strip) }
            if strip.isVisible { strip.orderOut(nil) }
        } else if isVisible, strip.parent == nil {
            strip.level = level
            strip.collectionBehavior = collectionBehavior
            addChildWindow(strip, ordered: .above)
        }
        onLayoutChange?()
    }

    private func chooseAttachments() {
        guard isVisible, acceptsAttachments, picker == nil else { return }
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        open.prompt = "Attach"
        picker = open
        removeOutsideClickMonitors()
        open.beginSheetModal(for: self) { [weak self, weak open] response in
            guard let self, let open, self.picker === open else { return }
            self.picker = nil
            guard self.isVisible else { return }
            self.installOutsideClickMonitors()
            self.finishFileChoice(response == .OK ? open.urls : [])
        }
    }

    func finishFileChoice(_ urls: [URL]) {
        guard acceptsAttachments else { return }
        if isVisible { makeKey() }
        makeFirstResponder(textView)
        attachments.add(urls.map(AgentAttachmentSource.file))
    }

    // A press in Finder can be the beginning of a drop. Check only the
    // drag board's change count, never its contents or the general board.
    private func outsidePressBegan(_ type: NSEvent.EventType) {
        guard isVisible, picker == nil else { return }
        outsidePress?.invalidate()
        guard acceptsAttachments, type == .leftMouseDown else { cancelAndHide(); return }
        let initial = NSPasteboard(name: .drag).changeCount
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let action = IslandAgentComposerOutsideClickPolicy.outsidePress(
                    buttonDown: NSEvent.pressedMouseButtons & 1 != 0,
                    dragCountChanged: NSPasteboard(name: .drag).changeCount != initial)
                guard action != .wait else { return }
                timer.invalidate()
                if action == .dismiss { self.cancelAndHide() }
            }
        }
        outsidePress = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func installOutsideClickMonitors() {
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                MainActor.assumeIsolated { self?.outsidePressBegan(event.type) }
            }
        }

        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self else { return event }
                let clickInComposer = event.window === self || event.window === strip
                if IslandAgentComposerOutsideClickPolicy.shouldCancel(
                    composerVisible: isVisible,
                    clickInComposerPanel: clickInComposer
                ) {
                    outsidePressBegan(event.type)
                }
                return event
            }
        }
    }

    private func removeOutsideClickMonitors() {
        outsidePress?.invalidate()
        outsidePress = nil
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    private func cancelAndHide() {
        guard isVisible else { return }
        let cancel = cancelHandler
        hide()
        cancel()
    }

    #if DEBUG
    var attachmentStripForTesting: AgentAttachmentStrip { strip }

    var composerTextViewForTesting: NSTextView { textView }

    var composerPlaceholderForTesting: NSTextField { placeholderLabel }

    func layoutForTesting(width: CGFloat, height: CGFloat) {
        setFrame(NSRect(x: 0, y: 0, width: width, height: height), display: false)
        layoutComposerSubviews()
    }

    func setSubmitHandlerForTesting(_ submit: @escaping (String) -> Void) {
        submitHandler = submit
    }
    #endif
}

@MainActor
final class IslandAgentComposerTextView: NSTextView {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onTextChanged: (() -> Void)?

    weak var attachmentTarget: AgentComposerDropTarget? {
        didSet {
            // AppKit adds to the registered types. Drop the previous Agent
            // types before reusing the plain editor for Google.
            unregisterDraggedTypes()
            updateDragTypeRegistration()
        }
    }
    var chooseFile: (() -> Void)?
    var onAttachmentCommand: ((Selector) -> Bool)?
    var onEditorClick: (() -> Void)?

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        attachmentTarget == nil ? super.readablePasteboardTypes :
            AgentAttachmentSource.types + super.readablePasteboardTypes
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        attachmentTarget == nil ? super.acceptableDragTypes :
            AgentAttachmentSource.types + super.acceptableDragTypes
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if AgentAttachmentSource.types.contains(type), let attachmentTarget {
            return attachmentTarget.accept(pboard)
        }
        return super.readSelection(from: pboard, type: type)
    }

    override func dragOperation(for dragInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        if let attachmentTarget, AgentAttachmentSource.accepts(dragInfo.draggingPasteboard) {
            return attachmentTarget.operation(dragInfo)
        }
        return super.dragOperation(for: dragInfo, type: type)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let attachmentTarget, AgentAttachmentSource.accepts(sender.draggingPasteboard) {
            defer { cleanUpAfterDragOperation() }
            return attachmentTarget.performDragOperation(sender)
        }
        return super.performDragOperation(sender)
    }

    override func cleanUpAfterDragOperation() {
        attachmentTarget?.reset()
        super.cleanUpAfterDragOperation()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuIncludingAttachments(super.menu(for: event))
    }

    func menuIncludingAttachments(_ menu: NSMenu?) -> NSMenu? {
        guard chooseFile != nil else { return menu }
        let result = menu?.copy() as? NSMenu ?? NSMenu()
        if result.indexOfItem(withTarget: self, andAction: #selector(attach)) == -1 {
            if !result.items.isEmpty { result.insertItem(.separator(), at: 0) }
            result.insertItem(withTitle: "Attach File…", action: #selector(attach),
                              keyEquivalent: "", at: 0).target = self
        }
        return result
    }

    @objc private func attach() { chooseFile?() }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(attach) { return chooseFile != nil }
        return super.validateMenuItem(menuItem)
    }

    override func mouseDown(with event: NSEvent) {
        onEditorClick?()
        super.mouseDown(with: event)
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if SwitchLocalEditor.active?.handle(event, in: self) == true { return }
        super.keyDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChanged?()
    }

    override func doCommand(by commandSelector: Selector) {
        if !hasMarkedText(), onAttachmentCommand?(commandSelector) == true { return }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?(string.replacingOccurrences(of: "\n", with: " "))
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
        default:
            super.doCommand(by: commandSelector)
        }
    }
}
