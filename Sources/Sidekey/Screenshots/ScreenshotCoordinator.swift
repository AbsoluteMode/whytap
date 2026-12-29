import AppKit
import ScreenCaptureKit
import os.log

enum ScreenshotCaptureConfiguration {
    enum Failure: Error { case displayUnavailable }

    static func validateDisplays(_ screens: [CGDirectDisplayID], available: Set<CGDirectDisplayID>) throws {
        guard !screens.isEmpty, !screens.contains(0), Set(screens).isSubset(of: available) else {
            throw Failure.displayUnavailable
        }
    }

    @MainActor
    static func excludedWindowIDs(in windows: [NSWindow]) -> Set<CGWindowID> {
        let overlays = windows.compactMap { window -> CGWindowID? in
            guard window.isVisible else { return nil }
            let protectedPin = (window as? ScreenshotPinPanel)?.refreshProtection() == true
            guard protectedPin || ScreenshotEditInk.isEditPanel(window) else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        }
        return protectedCaseWindowIDs(in: windows).union(overlays)
    }

    /// Inspect existing banners without instantiating the island or an alert.
    @MainActor
    static func protectedCaseWindowIDs(in windows: [NSWindow]) -> Set<CGWindowID> {
        Set(windows.compactMap { window in
            guard window is CaseHistoryAlertPanel, window.isVisible, window.sharingType == .none else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        })
    }

    /// ScreenCaptureKit's filter describes points; its scale supplies the source pixels.
    // WHY: .project-docs/decisions/2026-10-20-screenshot-toolbar.md
    static func make(contentRect: CGRect, pointPixelScale: Float) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int((contentRect.width * CGFloat(pointPixelScale)).rounded())
        configuration.height = Int((contentRect.height * CGFloat(pointPixelScale)).rounded())
        configuration.captureResolution = .best
        configuration.showsCursor = false
        configuration.scalesToFit = false
        return configuration
    }
}

// Keep both explicit Shot capture paths together. The scrolling editor
// requests individual stills only after the user chooses Scroll.
extension ScreenshotScrollCrop {
    @MainActor
    func capture(displayID: CGDirectDisplayID, excluding panels: [NSPanel]) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotCaptureConfiguration.Failure.displayUnavailable
        }
        let excluded = ScreenshotCaptureConfiguration.excludedWindowIDs(in: NSApp.windows)
            .union(panels.compactMap { CGWindowID(exactly: $0.windowNumber) })
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excluded.contains($0.windowID) })
        let config = ScreenshotCaptureConfiguration.make(contentRect: capturePoints, pointPixelScale: filter.pointPixelScale)
        config.sourceRect = capturePoints
        config.width = Int(capturePixels.width)
        config.height = Int(capturePixels.height)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard image.width == config.width, image.height == config.height,
              let exact = image.cropping(to: localPixels) else { throw ScreenshotImageError.rendering }
        return exact
    }
}

@MainActor
final class ScreenshotCapturePanel: NSPanel {
    // Keep the opaque canvas below both bars even when it becomes key again.
    // WHY: docs/decisions/2026-12-29-shot-toolbar.md
    static let toolbarLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    static let auxiliaryLevel = NSWindow.Level(rawValue: toolbarLevel.rawValue + 1)

    func showBar(above owner: NSWindow, at frame: CGRect) {
        // Ordering out a child can detach it. Restore the relationship before showing it again.
        if parent !== owner { owner.addChildWindow(self, ordered: .above) }
        if level != Self.toolbarLevel { level = Self.toolbarLevel }
        if self.frame != frame { setFrame(frame, display: true) }
        // isVisible also includes windows covered by another window.
        orderFrontRegardless()
    }

    weak var keyboardCanvas: ScreenshotCanvas?
    var onAdvanceFocus: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleEditorKey(with: event) { return }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleEditorKey(with: event) { return true }
        return super.performKeyEquivalent(with: event)
    }
    private func handleEditorKey(with event: NSEvent) -> Bool {
        if firstResponder is ScreenshotInlineTextView { return false }
        if firstResponder is ScreenshotTextMoveHandle {
            return keyboardCanvas?.performKeyEquivalent(with: event) ?? false
        }
        if event.keyCode == 48 && event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            onAdvanceFocus?(event.modifierFlags.contains(.shift)); return true
        }
        guard !(firstResponder is NSTextView), let keyboardCanvas else { return false }
        if keyboardCanvas.performKeyEquivalent(with: event) { return true }
        if ScreenshotArrow(keyCode: event.keyCode) != nil, event.modifierFlags.intersection([.command, .control]).isEmpty {
            keyboardCanvas.keyDown(with: event); return true
        }
        return false
    }
    override func keyDown(with event: NSEvent) { keyboardCanvas?.keyDown(with: event) }
    override func cancelOperation(_ sender: Any?) { keyboardCanvas?.cancelOperation(sender) }
}

/// System observation and focus are injectable so generated-fixture tests stay
/// independent of the user's actual Space/display changes and foreground app.
@MainActor
struct ScreenshotCaptureEnvironment {
    let applicationNotifications: NotificationCenter
    let workspaceNotifications: NotificationCenter
    let frontmostApplication: () -> NSRunningApplication?
    var publishPNG: @MainActor (Data) -> Bool = { ScreenshotPNGExport.commit($0, to: .general) }

    static var system: Self {
        Self(applicationNotifications: .default, workspaceNotifications: NSWorkspace.shared.notificationCenter,
             frontmostApplication: { NSWorkspace.shared.frontmostApplication })
    }
}

/// One in-memory capture session. Files are written only on explicit Download.
@MainActor
final class ScreenshotCoordinator: NSObject {
    private var windows: [ScreenshotCapturePanel] = []
    private(set) var pins: [ScreenshotPinPanel] = []
    private var toolbarPanel: ScreenshotCapturePanel?
    private var settingsPanel: ScreenshotCapturePanel?
    private var toolbar: ScreenshotToolbar?
    private weak var selectedCanvas: ScreenshotCanvas?
    private var task: Task<Void, Never>?
    private var captureDeadlineTask: Task<Void, Never>?
    private var generation: UUID?
    private var previousApp: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []
    private let environment: ScreenshotCaptureEnvironment
    private var copyWaitReason: String?
    private var copyAfterProcessing = false
    private let activityChanged: (Bool) -> Void
    private let preparationChanged: (Bool) -> Void
    private var preparing = false
    private var requestedDisplayPoint: CGPoint?
    private(set) var fullDisplayHint: ScreenshotKeycapHostingView<ScreenshotFullDisplayHint>?
    private var scrolling: ScreenshotScrollSession?
    private let captureOverride: (() async throws -> [(NSScreen, CGImage)])?
    private let captureTimeout: Duration
    private let captureFailure: (String) -> Void
    private var displayLayout: [ScreenshotDisplayLayout] = []
    private let permissionGate: ScreenshotPermissionGate
    private let permissionHelp: () -> Void
    private var permissionHelpVisible = false
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "Screenshot")
    var isActive: Bool { generation != nil }

    init(activityChanged: @escaping (Bool) -> Void, preparationChanged: @escaping (Bool) -> Void = { _ in },
         captureOverride: (() async throws -> [(NSScreen, CGImage)])? = nil,
         captureTimeout: Duration = .seconds(10), captureFailure: ((String) -> Void)? = nil,
         environment: ScreenshotCaptureEnvironment? = nil,
         permissionGate: ScreenshotPermissionGate? = nil, permissionHelp: (() -> Void)? = nil) {
        self.activityChanged = activityChanged; self.preparationChanged = preparationChanged; self.captureOverride = captureOverride
        self.captureTimeout = captureTimeout
        // Injected captures stand in for the system and never ask macOS.
        self.permissionGate = permissionGate ?? (captureOverride == nil ? ScreenshotPermissionGate() : .granted)
        self.permissionHelp = permissionHelp ?? Self.showPermissionHelp
        self.environment = environment ?? .system
        self.captureFailure = captureFailure ?? { message in
            let alert = NSAlert(); alert.messageText = "Screenshot unavailable"
            alert.informativeText = message; alert.addButton(withTitle: "OK"); alert.runModal()
        }
        super.init()
        observers.append(self.environment.applicationNotifications.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.displayLayout != Self.currentDisplayLayout() else { return }
                self.cancel(restoreFocus: false, reason: "display_changed")
            }
        })
        observers.append(self.environment.workspaceNotifications.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel(restoreFocus: false, reason: "space_changed") }
        })
    }
    deinit {
        for observer in observers {
            environment.applicationNotifications.removeObserver(observer)
            environment.workspaceNotifications.removeObserver(observer)
        }
    }

    func start(fullDisplay: Bool = false, shortcut: HotkeyShortcut? = nil) {
        guard !isActive else {
            if fullDisplay && selectedCanvas == nil {
                if preparing { requestedDisplayPoint = NSEvent.mouseLocation }
                else { selectDisplay(at: NSEvent.mouseLocation) }
                return
            }
            os_log("screenshot_start ignored_already_active", log: Self.log, type: .info)
            return
        }
        // One window per press: the first press without access only asks macOS;
        // Whytap's help never opens beside the system dialog.
        // WHY: .project-docs/decisions/2026-11-22-shot-single-permission-prompt.md
        switch permissionGate.step() {
        case .capture:
            break
        case .requestOnly:
            // ScreenRecordingAccess.requestOnce() has already asked macOS.
            os_log("screenshot_permission request", log: Self.log, type: .info)
            return
        case .ignoreRepeat:
            os_log("screenshot_permission ignored_repeat", log: Self.log, type: .info)
            return
        case .showHelp:
            guard !permissionHelpVisible else { return }
            os_log("screenshot_permission help", log: Self.log, type: .info)
            permissionHelpVisible = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.permissionHelpVisible = false }
                self.permissionHelp()
            }
            return
        }
        requestedDisplayPoint = fullDisplay ? NSEvent.mouseLocation : nil
        previousApp = environment.frontmostApplication()
        // Freeze Edit before the shortcut can change focus or its animation ends.
        let ink = captureOverride == nil ? ScreenshotEditInk.capture(in: NSApp.windows,
            protected: PrivacyPreferences.shared.screenshotProtectionEnabled) : nil
        let token = UUID(); generation = token; activityChanged(true)
        setPreparing(true)
        displayLayout = Self.currentDisplayLayout()
        os_log("screenshot_capture begin", log: Self.log, type: .info)
        task = Task { [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            do {
                var snapshots: [(NSScreen, CGImage)] = []
                if let captureOverride = self.captureOverride {
                    self.startCaptureDeadline(token: token)
                    snapshots = try await captureOverride()
                } else {
                    self.startCaptureDeadline(token: token)
                    // Freeze the visible screen before ordering editor windows or releasing
                    // Hover. Include Whytap's own visible surfaces, like Apple's area capture.
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    try Task.checkCancellation()
                    guard self.generation == token else { return }
                    let screens = NSScreen.screens
                    let ids = screens.map { ScreenshotDisplayLayout(screen: $0).id }
                    try ScreenshotCaptureConfiguration.validateDisplays(ids, available: Set(content.displays.map(\.displayID)))
                    let protected = ScreenshotCaptureConfiguration.excludedWindowIDs(in: NSApp.windows)
                    let excluded = protected.isEmpty ? [] : content.windows.filter { protected.contains($0.windowID) }
                    for (screen, id) in zip(screens, ids) {
                        guard let display = content.displays.first(where: { $0.displayID == id }) else {
                            throw ScreenshotCaptureConfiguration.Failure.displayUnavailable
                        }
                        let filter = SCContentFilter(display: display, excludingWindows: excluded)
                        let config = ScreenshotCaptureConfiguration.make(contentRect: filter.contentRect, pointPixelScale: filter.pointPixelScale)
                        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        try Task.checkCancellation()
                        guard self.generation == token else { return }
                        let frame: CGImage
                        if let ink, !PrivacyPreferences.shared.screenshotProtectionEnabled {
                            frame = try await ink.applying(to: image, screen: screen.frame)
                            try Task.checkCancellation()
                            guard self.generation == token else { return }
                        } else { frame = image }
                        snapshots.append((screen, frame))
                    }
                }
                guard !snapshots.isEmpty, self.displayLayout == Self.currentDisplayLayout() else {
                    throw ScreenshotCaptureConfiguration.Failure.displayUnavailable
                }
                guard self.generation == token else { return }
                self.captureDeadlineTask?.cancel(); self.captureDeadlineTask = nil
                self.present(snapshots, shortcut: shortcut)
                self.setPreparing(false)
                os_log("screenshot_capture presented", log: Self.log, type: .info)
            } catch {
                guard self.generation == token else { return }
                self.cancel(reason: "capture_failed")
                if error is ScreenshotCaptureConfiguration.Failure {
                    self.captureFailure("A display is unavailable. Check the display connection and try again.")
                } else if (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.Code.userDeclined.rawValue {
                    self.captureFailure("Check Screen Recording access for Whytap in System Settings, then try again.")
                } else {
                    self.captureFailure("Couldn’t capture the screen. Try taking the screenshot again.")
                }
            }
        }
    }

    private func startCaptureDeadline(token: UUID) {
        let timeout = captureTimeout
        captureDeadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.generation == token, self.windows.isEmpty else { return }
            self.cancel(reason: "capture_timeout")
            self.captureFailure("The screen capture took too long. Press your Screenshot shortcut again to retry.")
        }
    }

    private func setPreparing(_ value: Bool) {
        guard preparing != value else { return }
        preparing = value; preparationChanged(value)
    }

    private static func currentDisplayLayout() -> [ScreenshotDisplayLayout] {
        NSScreen.screens.map { ScreenshotDisplayLayout(screen: $0) }
    }

    private static func showPermissionHelp() {
        let alert = NSAlert(); alert.messageText = "Allow screenshots"
        alert.informativeText = "Enable Whytap in System Settings → Privacy & Security → Screen & System Audio Recording. If macOS asks you to reopen Whytap, finish your current work first."
        alert.addButton(withTitle: "Open System Settings"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }

    private func present(_ snapshots: [(NSScreen, CGImage)], shortcut: HotkeyShortcut?) {
        for (screen, image) in snapshots {
            let window = ScreenshotCapturePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.level = .screenSaver; window.backgroundColor = .black
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let canvas = ScreenshotCanvas(image: image, size: screen.frame.size)
            window.keyboardCanvas = canvas
            window.onAdvanceFocus = { [weak self] backwards in self?.advanceFocus(backwards: backwards) }
            window.contentView = canvas
            connect(canvas)
            windows.append(window); window.orderFrontRegardless()
        }
        let underPointer = windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? windows.first
        underPointer?.makeKey(); underPointer?.makeFirstResponder(underPointer?.contentView)
        if let point = requestedDisplayPoint {
            requestedDisplayPoint = nil
            selectDisplay(at: point)
        } else if let shortcut, let canvas = underPointer?.keyboardCanvas {
            let hint = ScreenshotKeycapHostingView(rootView: ScreenshotFullDisplayHint(shortcut: shortcut))
            let size = hint.fittingSize
            hint.frame = CGRect(x: canvas.bounds.midX - size.width / 2, y: min(48, canvas.bounds.height / 8),
                                width: size.width, height: size.height).integral
            canvas.addSubview(hint)
            canvas.setAccessibilityHelp(hint.rootView.spokenHint + ". " + ScreenshotCanvas.selectionHelp)
            fullDisplayHint = hint
        }
    }

    private func dismissFullDisplayHint() {
        guard let hint = fullDisplayHint else { return }
        hint.superview?.setAccessibilityHelp(ScreenshotCanvas.selectionHelp)
        hint.removeFromSuperview()
        fullDisplayHint = nil
    }

    // A second hotkey press can land either side of the asynchronous capture.
    // Use the first frozen frame. Never overwrite a gesture on another display.
    private func selectDisplay(at point: CGPoint) {
        guard selectedCanvas == nil, scrolling == nil,
              let panel = Self.displayPanel(in: windows, at: point), let canvas = panel.keyboardCanvas else { return }
        dismissFullDisplayHint()
        panel.makeKey()
        panel.makeFirstResponder(canvas)
        canvas.selectEntireDisplay()
    }

    static func displayPanel(in windows: [ScreenshotCapturePanel], at point: CGPoint) -> ScreenshotCapturePanel? {
        guard windows.allSatisfy({ $0.keyboardCanvas?.isAwaitingSelection == true }) else { return nil }
        return windows.first(where: { $0.frame.contains(point) }) ?? windows.first
    }

    private func connect(_ canvas: ScreenshotCanvas) {
        canvas.onSelectionStart = { [weak self] in self?.dismissFullDisplayHint() }
        canvas.onSelection = { [weak self, weak canvas] in
            guard let self, let canvas, !canvas.selection.isEmpty else {
                self?.settingsPanel?.orderOut(nil); self?.toolbarPanel?.orderOut(nil); return
            }
            if self.selectedCanvas == nil {
                self.selectedCanvas = canvas
                Self.releaseOtherDisplays(&self.windows, keeping: canvas.window)
                self.createToolbar(for: canvas)
            } else {
                self.positionToolbar()
            }
        }
        canvas.onChange = { [weak self] in self?.toolbar?.refresh() }
        canvas.onCommand = { [weak self] command in self?.perform(command) }
        canvas.onBlur = { [weak self, weak canvas] rect, mode in
            guard let canvas else { return }; self?.redact(rect, mode: mode, canvas: canvas)
        }
    }

    /// Undo stays on the selected display. Drop other canvases and their backing
    /// images as soon as their windows become unreachable to the user.
    static func releaseOtherDisplays(_ windows: inout [ScreenshotCapturePanel], keeping selected: NSWindow?) {
        guard let selected, windows.contains(where: { $0 === selected }) else { return }
        windows.removeAll { panel in
            guard panel !== selected else { return false }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
            return true
        }
    }

    private func createToolbar(for canvas: ScreenshotCanvas) {
        guard toolbarPanel == nil, canvas.window != nil else { return }
        let toolbar = ScreenshotToolbar(canvas: canvas)
        let panel = ScreenshotCapturePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.contentView = toolbar
        panel.keyboardCanvas = canvas; panel.hidesOnDeactivate = false
        panel.onAdvanceFocus = { [weak self] backwards in self?.advanceFocus(backwards: backwards) }
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        toolbar.onCommand = { [weak self] command in self?.perform(command) }
        toolbar.onLayout = { [weak self] in self?.positionToolbar() }
        self.toolbar = toolbar; toolbarPanel = panel
        let settings = ScreenshotCapturePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false; settings.isOpaque = false; settings.backgroundColor = .clear; settings.hasShadow = true
        settings.contentView = toolbar.toolSettings
        settings.keyboardCanvas = canvas; settings.hidesOnDeactivate = false
        settings.onAdvanceFocus = { [weak self] backwards in self?.advanceFocus(backwards: backwards) }
        settings.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        settingsPanel = settings
        positionToolbar()
    }

    private func positionToolbar() {
        guard let canvas = selectedCanvas, let parent = canvas.window, let panel = toolbarPanel, let toolbar else { return }
        guard !canvas.selection.isEmpty else {
            ScreenshotHoverHint.shared.hide(); settingsPanel?.orderOut(nil); panel.orderOut(nil); return
        }
        toolbar.configure(availableWidth: parent.frame.width)
        let size = toolbar.fittingSize, safeTop = parent.screen?.safeAreaInsets.top ?? 0
        let frame: CGRect
        if let preview = parent.contentView as? ScreenshotLongPreview {
            frame = CGRect(x: parent.frame.midX - size.width / 2, y: parent.frame.maxY - safeTop - 8 - size.height,
                           width: size.width, height: size.height).integral
            let accessory = toolbar.toolSettings.isHidden ? 0 : toolbar.toolSettings.fittingSize.height + 6
            preview.layoutForToolbar(topInset: parent.frame.maxY - frame.minY + accessory + 8)
        } else {
            frame = ScreenshotGeometry.toolbarFrame(selection: parent.convertToScreen(canvas.selection), screen: parent.frame,
                size: CGSize(width: max(240, size.width), height: max(43, size.height)), safeAreaTop: safeTop)
        }
        panel.showBar(above: parent, at: frame)
        if let settingsPanel {
            if toolbar.toolSettings.isHidden { settingsPanel.orderOut(nil) }
            else {
                let frame = ScreenshotGeometry.toolSettingsFrame(toolbar: frame, selection: parent.convertToScreen(canvas.selection), screen: parent.frame,
                                                                   size: toolbar.toolSettings.fittingSize, safeAreaTop: safeTop)
                settingsPanel.showBar(above: panel, at: frame)
            }
        }
    }

    private func advanceFocus(backwards: Bool) {
        guard let toolbar else { return }
        var controls = toolbar.focusableControls + toolbar.toolSettings.focusableControls
        if let handle = selectedCanvas?.textHandle, !handle.isHidden, handle.isEnabled { controls.append(handle) }
        guard !controls.isEmpty else { return }
        let current = controls.firstIndex { control in
            guard control.window?.isKeyWindow == true else { return false }
            let responder = control.window?.firstResponder
            if responder === control { return true }
            if let editor = (control as? NSTextField)?.currentEditor() { return editor === responder }
            return false
        }
        let index = current.map { ($0 + (backwards ? -1 : 1) + controls.count) % controls.count } ?? (backwards ? controls.count - 1 : 0)
        let target = controls[index]
        target.window?.makeKey(); target.window?.makeFirstResponder(target)
    }

    func cancel(restoreFocus: Bool = true, reason: StaticString = "user_or_finished") {
        if isActive { os_log("screenshot_cancel reason=%{public}@", log: Self.log, type: .info, String(describing: reason)) }
        generation = nil; task?.cancel(); task = nil
        captureDeadlineTask?.cancel(); captureDeadlineTask = nil
        setPreparing(false)
        requestedDisplayPoint = nil
        dismissFullDisplayHint()
        scrolling?.stop(); scrolling = nil
        copyWaitReason = nil; copyAfterProcessing = false
        closeToolbar()
        selectedCanvas = nil
        for window in windows { window.orderOut(nil); window.close() }; windows.removeAll()
        activityChanged(false)
        let target = previousApp; previousApp = nil
        if restoreFocus, target?.processIdentifier != ProcessInfo.processInfo.processIdentifier { target?.activate(options: []) }
    }

    private func closeToolbar() {
        toolbar?.closeAuxiliaryWindows(); ScreenshotHoverHint.shared.hide()
        if let settingsPanel { settingsPanel.parent?.removeChildWindow(settingsPanel); settingsPanel.orderOut(nil); settingsPanel.close() }
        settingsPanel = nil
        if let toolbarPanel { toolbarPanel.parent?.removeChildWindow(toolbarPanel); toolbarPanel.orderOut(nil); toolbarPanel.close() }
        toolbarPanel = nil; toolbar = nil
    }

    private func report(_ text: String, canvas: ScreenshotCanvas) { canvas.message = text; canvas.needsDisplay = true }

    private func redact(_ rect: CGRect, mode: ScreenshotBlurMode, canvas: ScreenshotCanvas) {
        guard !canvas.busy, let token = generation else { return }
        let points = [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)]
        if mode == .entireArea {
            canvas.commit(ScreenshotAnnotation(tool: .blur, points: points))
            report("Area redacted · ⌘Z Undo", canvas: canvas)
            return
        }
        let source = canvas.source, size = canvas.documentSize, annotations = canvas.annotations
        canvas.busyMessage = "Finding text on this Mac… · Return: copy when ready · Esc: cancel capture"
        canvas.busy = true; copyWaitReason = "redaction"
        task = Task { [weak self, weak canvas] in
            do {
                let worker = Task.detached(priority: .userInitiated) { () throws -> [CGRect] in
                    try Task.checkCancellation()
                    let image = try ScreenshotRenderer.image(source: source, size: size, annotations: annotations, crop: rect)
                    let boxes = try await ScreenshotTextDetector.boxes(image)
                    try Task.checkCancellation()
                    let masks = try ScreenshotRenderer.redactionRects(in: image, boxes: boxes, crop: rect, size: size, source: source)
                    return masks
                }
                let masks = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard let self, let canvas, self.generation == token, !Task.isCancelled else { return }
                canvas.commit(ScreenshotAnnotation(tool: .blur, points: points, redactions: masks))
                canvas.busy = false; self.copyWaitReason = nil
                self.report("Text redacted · Check for missed details · ⌘Z Undo", canvas: canvas)
                if self.copyAfterProcessing { self.copyAfterProcessing = false; self.perform(.copy) }
            } catch {
                guard let self, let canvas, self.generation == token else { return }
                canvas.busy = false; self.copyWaitReason = nil; self.copyAfterProcessing = false
                self.report(error is ScreenshotImageError ? error.localizedDescription : "Text detection failed. Try Entire area, or try again.", canvas: canvas)
            }
        }
    }

    func perform(_ command: ScreenshotCommand) {
        if case .cancel = command { cancel(); return }
        guard scrolling == nil, let canvas = selectedCanvas, canvas.canExportSelection else { return }
        if canvas.busy {
            if case .copy = command, let reason = copyWaitReason {
                copyAfterProcessing = true
                canvas.busyMessage = "Copying when \(reason) finishes… · Esc: cancel capture"
                report(canvas.busyMessage, canvas: canvas)
            }
            return
        }
        canvas.finishTextEditing()
        switch command {
        case .scroll: beginScrolling(canvas)
        case .copy: export(canvas, download: false)
        case .copyText: copyText(canvas)
        case .pin: pin(canvas)
        case .download: export(canvas, download: true)
        case .cancel: break
        }
    }

    private func beginScrolling(_ canvas: ScreenshotCanvas) {
        guard canvas.canStartScrolling, let token = generation, let parent = canvas.window as? ScreenshotCapturePanel,
              let screen = parent.screen else { return }
        let sourceSize = CGSize(width: canvas.source.width, height: canvas.source.height)
        guard let crop = try? ScreenshotScrollCrop(selection: canvas.selection, display: parent.frame, imageSize: sourceSize),
              let first = canvas.source.cropping(to: crop.pixels) else {
            report("Select a larger scrolling area.", canvas: canvas)
            return
        }
        let scale = sourceSize.width / canvas.documentSize.width
        let session = ScreenshotScrollSession(screen: screen, crop: crop) { [weak self, weak parent, weak canvas] result in
            guard let self, let parent, let canvas, self.generation == token else { return }
            self.scrolling?.stop()
            self.scrolling = nil
            switch result {
            case .finished(let image):
                let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
                let document = ScreenshotCanvas(image: image, size: size, isLongCapture: true)
                document.selection = document.bounds
                self.connect(document)
                self.selectedCanvas = document
                parent.keyboardCanvas = document
                parent.contentView = ScreenshotLongPreview(canvas: document, size: parent.frame.size)
            case .cancelled: break
            case .failed: self.report("Couldn’t capture the scroll. Check the area and try again.", canvas: canvas)
            }
            parent.orderFrontRegardless()
            parent.makeKey()
            parent.makeFirstResponder(parent.keyboardCanvas)
            if let current = parent.keyboardCanvas { self.createToolbar(for: current) }
        }
        scrolling = session
        closeToolbar()
        parent.orderOut(nil)
        session.start(first: first)
    }

    // The pin owns only the edited crop. Closing the capture restores keyboard routing
    // and focus, while the floating reference stays available across applications.
    // WHY: docs/decisions/2026-12-29-shot-pin.md
    private func pin(_ canvas: ScreenshotCanvas) {
        guard let token = generation, let window = canvas.window else { return }
        let source = canvas.source, size = canvas.documentSize, annotations = canvas.annotations, crop = canvas.selection
        let anchor = window.convertToScreen(canvas.convert(crop, to: nil))
        let screen = window.screen?.visibleFrame ?? window.frame
        canvas.busyMessage = "Pinning selection… · Esc: cancel capture"
        canvas.busy = true
        task = Task { [weak self, weak canvas] in
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try ScreenshotRenderer.image(source: source, size: size, annotations: annotations,
                                                        crop: crop, independentStorage: true)
                }
                let image = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                  onCancel: { worker.cancel() })
                guard let self, let canvas, self.generation == token, !Task.isCancelled else { return }
                let panel = ScreenshotPinPanel(image: image, selection: anchor, screen: screen, longCapture: canvas.isLongCapture)
                panel.onClose = { [weak self] closed in self?.pins.removeAll { $0 === closed } }
                self.pins.append(panel)
                self.cancel()
                panel.orderFrontRegardless()
            } catch {
                guard let self, let canvas, self.generation == token, !Task.isCancelled else { return }
                canvas.busy = false
                self.report("Couldn’t pin this screenshot. Try a smaller selection.", canvas: canvas)
            }
        }
    }

    private func export(_ canvas: ScreenshotCanvas, download: Bool) {
        guard let token = generation else { return }
        let source = canvas.source, size = canvas.documentSize, annotations = canvas.annotations, crop = canvas.selection
        let publish = environment.publishPNG
        canvas.busyMessage = download ? "Downloading to Downloads…" : "Preparing clipboard…"
        copyWaitReason = download ? "Download" : nil
        canvas.busy = true
        task = Task { [weak self, weak canvas] in
            let result = await ScreenshotPNGExport.perform(download: download, prepare: {
                let image = try ScreenshotRenderer.image(source: source, size: size, annotations: annotations, crop: crop)
                try Task.checkCancellation()
                return try ScreenshotDownload.png(image, scale: CGFloat(source.width) / size.width)
            }, copyRequested: { self?.copyAfterProcessing == true }, isCurrent: { self?.generation == token }, publish: publish)
            guard let self, let canvas, self.generation == token, !Task.isCancelled else { return }
            canvas.busy = false; self.copyWaitReason = nil; self.copyAfterProcessing = false
            switch result {
            case .copied: self.cancel()
            case .saved(let url, let copyFailed):
                let message = "Downloaded to Downloads as “\(url.lastPathComponent)”"
                    + (copyFailed ? " · Couldn’t copy the image. Try copying again." : "")
                self.report(message, canvas: canvas)
                NSAccessibility.post(element: canvas, notification: .announcementRequested,
                                     userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            case .failed(let message): self.report(message, canvas: canvas)
            case .discarded: break
            }
        }
    }

    private func copyText(_ canvas: ScreenshotCanvas) {
        guard let token = generation else { return }
        let source = canvas.source, size = canvas.documentSize, annotations = canvas.annotations, crop = canvas.selection
        canvas.busyMessage = "Reading text on this Mac… · Esc: cancel capture"
        copyWaitReason = nil; copyAfterProcessing = false
        canvas.busy = true
        task = Task { [weak self, weak canvas] in
            let result = await ScreenshotTextCopy.perform(source: source, size: size, annotations: annotations, crop: crop,
                                                          isCurrent: { [weak self] in self?.generation == token })
            guard let self, let canvas, self.generation == token, !Task.isCancelled else { return }
            canvas.busy = false
            switch result {
            case .copied: self.cancel()
            case .empty:
                self.report("No readable text or numbers found. Adjust the selection or copy the image.", canvas: canvas)
            case .failed:
                self.report("Couldn’t copy text. Try again or copy the image.", canvas: canvas)
            case .discarded: break
            }
        }
    }
}
