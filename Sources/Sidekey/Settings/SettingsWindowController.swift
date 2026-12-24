import AppKit
import Combine
import SwiftUI
import UserNotifications

/// Owns the Settings `NSWindow`. Reuses the same window across activations —
/// `show()` brings the existing window to front instead of constructing a
/// new one each time.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let didStartVisit = Notification.Name("SettingsWindowController.didStartVisit")
    private var activationObservation: AnyCancellable?
    private var previousApp: NSRunningApplication?
    private var returnObservation: AnyCancellable?
    private var returningTo: NSRunningApplication?

    /// A Drop hotkey can arrive between the close button and macOS
    /// completing the activation. Only that handoff can supply a target.
    var pendingDropRecipient: AutoPasteEngine.RememberedTarget? {
        guard let app = returningTo, !app.isTerminated, !app.isHidden,
              let name = app.localizedName, canFinishReturn else { return nil }
        return .init(pid: app.processIdentifier, name: name)
    }

    private var canFinishReturn: Bool {
        activationObservation == nil && Self.shouldReturnFocus(
            isFrontmost: NSApp.isActive && NSWorkspace.shared.frontmostApplication == .current,
            hasModalWindow: NSApp.modalWindow != nil,
            windows: NSApp.windows.filter { $0 !== self.window }
        )
    }

    private func endReturn() {
        returningTo = nil
        returnObservation = nil
    }

    private let permissionsViewModel: PermissionsSettingsViewModel
    private let apiAndModelsViewModel: APIAndModelsViewModel
    let selection = SettingsWindowSelection()
    private let agentModeViewModel: AgentModeViewModel
    private var toolboxDeps = ToolboxDeps()
    /// Deps threaded into the Other tab via `configureOtherDeps(...)`.
    /// Capability seeds are live getters so `SettingsOtherView` reads the
    /// current value on every appear (a static seed would go stale on revisit).
    private var otherVolumeDuckConfig = VolumeDuckConfig()
    private var agentEnabled: () -> Bool = { false }
    private var otherMeetingsEnabled: () -> Bool = { false }
    private var otherGoogleEnabled: () -> Bool = { false }
    private var onAgentToggle: (Bool) -> Void = { _ in }
    private var otherOnMeetingsToggle: (Bool) -> Void = { _ in }
    private var otherOnGoogleToggle: (Bool) -> Void = { _ in }
    private let privacyPreferences: PrivacyPreferences
    private let screenshotProtectionChanged: (Bool) -> Void

    var selectedTab: SettingsWindowTab {
        selection.selectedTab
    }

    init(
        privacyPreferences: PrivacyPreferences? = nil,
        screenshotProtectionChanged: @escaping (Bool) -> Void = { _ in },
        notesControllerProvider: @escaping () -> MeetingsContentController? = { nil }
    ) {
        let permissionsViewModel = PermissionsSettingsViewModel(onComplete: {}, autoComplete: false)
        let apiAndModelsViewModel = APIAndModelsViewModel()
        // Created at launch and kept for the app's life; the window opens later.
        apiAndModelsViewModel.setPresented(false)
        self.permissionsViewModel = permissionsViewModel
        self.apiAndModelsViewModel = apiAndModelsViewModel
        self.privacyPreferences = privacyPreferences ?? .shared
        self.screenshotProtectionChanged = screenshotProtectionChanged

        let store = AgentProviderStore.shared
        let agentModeViewModel = AgentModeViewModel(
            store: store,
            probe: { id in
                switch id {
                case .claude:
                    return await ClaudeCodeProvider().probe()
                case .codex:
                    return await CodexProvider().probe()
                case .opencode, .native:
                    return await NativeAgentProvider().probe()
                }
            },
            notify: { notice in
                Self.postLocalNotification(for: notice)
            }
        )
        self.agentModeViewModel = agentModeViewModel

        selection.notesControllerProvider = { notesControllerProvider() }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Whytap Settings"
        // Keep the controller as the source of truth — destroying the
        // window on close would invalidate the `@ObservedObject` binding
        // and force a fresh fetch on every reopen.
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.closeButton)?.isEnabled = true
        SidekeyWindowChrome.configureHoverOverlayPolicy(window)
        SidekeyWindowChrome.configure(window)
        // SidekeyWindowChrome.configure sets isMovableByWindowBackground=true
        // for chromeless windows, but Settings has drag-and-drop catalog
        // tiles — without this override any drag gesture moves the window
        // instead of starting the tile drag.
        window.isMovableByWindowBackground = false

        super.init(window: window)
        window.delegate = self
        refreshRootView()
    }

    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController only supports programmatic init.")
    }

    /// Bring the window forward and refresh the selected tab.
    func show(tab: SettingsWindowTab = .apiAndModels, feature: AIFeature? = nil) {
        endReturn()
        rememberPreviousApp(NSWorkspace.shared.frontmostApplication)
        if activationObservation == nil {
            // Settings can stay open while the user works in a different app.
            activationObservation = NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didActivateApplicationNotification)
                .sink { [weak self] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    self?.rememberPreviousApp(app)
                }
        }
        if window?.isVisible != true {
            NotificationCenter.default.post(name: Self.didStartVisit, object: self)
        }
        // Up to date before the window draws its first frame.
        apiAndModelsViewModel.setPresented(true)
        if let feature {
            selection.focus(feature)
        } else {
            selection.select(tab)
        }
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            SidekeyWindowChrome.centerOnMainScreen(window)
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
            SidekeyWindowChrome.centerOnMainScreen(window)
            SidekeyWindowChrome.centerOnMainScreenAfterNextLayout(window)
        }
        Task { await loadIfNeeded(tab: selection.selectedTab) }
    }

    func windowWillClose(_ notification: Notification) {
        toolboxDeps.endToolSessions()
        // WHY: .project-docs/decisions/2026-11-27-settings-models-recompute-while-hidden.md
        apiAndModelsViewModel.setPresented(false)
        activationObservation = nil
        let target = previousApp
        previousApp = nil
        guard NSApp.isActive, let target else { return }

        // WHY: docs/decisions/2026-12-24-settings-return-focus.md
        returningTo = target
        let center = NotificationCenter.default
        returnObservation = center.publisher(for: NSApplication.didResignActiveNotification)
            .merge(with: center.publisher(for: NSWindow.didBecomeKeyNotification))
            .first()
            .sink { [weak self] _ in self?.endReturn() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.returningTo == target else { return }
            guard self.canFinishReturn, !target.isTerminated, !target.isHidden else {
                self.endReturn()
                return
            }
            NSApp.yieldActivation(to: target)
            if !target.activate(options: []) { self.endReturn() }
        }
    }

    private func rememberPreviousApp(_ app: NSRunningApplication?) {
        guard let app, app != .current else { return }
        previousApp = app
    }

    static func shouldReturnFocus(isFrontmost: Bool, hasModalWindow: Bool, windows: [NSWindow]) -> Bool {
        isFrontmost && !hasModalWindow && !windows.contains { window in
            guard window.isVisible, !window.isMiniaturized else { return false }
            return window.isKeyWindow || (window.canBecomeKey && !window.styleMask.contains(.nonactivatingPanel))
        }
    }

    func configure(toolboxDeps: ToolboxDeps) {
        self.toolboxDeps = toolboxDeps
        refreshRootView()
    }

    /// Wire the Other-tab (volume-duck + capability toggles) into the Settings
    /// shell. The capability seeds are read live via getters at view-appear
    /// time (not here), so revisiting the tab always reflects the current
    /// flag value. The toggle closures route live flips back to the cache.
    func configureOtherDeps(
        onAgentToggle: @escaping (Bool) -> Void,
        onMeetingsToggle: @escaping (Bool) -> Void,
        onGoogleToggle: @escaping (Bool) -> Void
    ) {
        self.otherVolumeDuckConfig = VolumeDuckConfig()
        self.agentEnabled = { UserPreferencesCache.shared.currentAgentEnabled }
        self.otherMeetingsEnabled = { UserPreferencesCache.shared.currentMeetingsEnabled }
        self.otherGoogleEnabled = { UserPreferencesCache.shared.currentGoogleEnabled }
        self.onAgentToggle = onAgentToggle
        self.otherOnMeetingsToggle = onMeetingsToggle
        self.otherOnGoogleToggle = onGoogleToggle
        refreshRootView()
    }

    /// True while a note is open for editing in the Meetings tab.
    var isEditingNote: Bool { selection.notesController?.isEditingNote == true }

    func selectNoteMeeting(id: UUID) {
        selection.select(.notes)
        selection.ensureNotesController()?.selectMeeting(id: id)
    }

    private static func postLocalNotification(for notice: AgentConnectNotice) {
        let content = UNMutableNotificationContent()
        switch notice {
        case .connected(let id):
            content.title = "\(Self.label(id)) connected"
            content.body = "Your agent is active. Right-Cmd to invoke."
        case .notInstalled(let id):
            content.title = "\(Self.label(id)) not found"
            content.body = Self.installHint(id)
        case .notLoggedIn(let id):
            content.title = "\(Self.label(id)) not logged in"
            content.body = Self.loginHint(id)
        case .billing(let id):
            content.title = "\(Self.label(id)) billing issue"
            content.body = id == .claude
                ? "Your Claude credit is exhausted. Top up or connect your own API key."
                : "Your OpenAI credit is exhausted. Check your ChatGPT plan or API billing."
        case .failed(let id, let message):
            content.title = "\(Self.label(id)) connection failed"
            content.body = message
        }
        let request = UNNotificationRequest(
            identifier: "agent.connect.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private static func label(_ id: CLIProviderID) -> String {
        switch id {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .native: return "Whytap Agent"
        }
    }

    private static func installHint(_ id: CLIProviderID) -> String {
        switch id {
        case .claude:
            return "Install Claude Code, sign in, then press Connect again. See docs.claude.com/claude-code."
        case .codex:
            return "Install Codex, run `codex login`, then press Connect again. See developers.openai.com/codex."
        case .native:
            return "Whytap Agent is included in the app. Choose a model in Keys & models."
        case .opencode:
            return "Install OpenCode, then turn on Agent in Settings → Features → Agent."
        }
    }

    private static func loginHint(_ id: CLIProviderID) -> String {
        switch id {
        case .claude:
            return "Open a terminal, run `claude`, log in, then press Connect again."
        case .codex:
            return "Open a terminal, run `codex login`, sign in, then press Connect again."
        case .native:
            return "Add the selected provider’s key in Settings → Keys & models, then connect."
        case .opencode:
            return "Add your OpenRouter key in Settings → Keys & models, then press Connect."
        }
    }

    private func makeRootView() -> SettingsWindowView {
        SettingsWindowView(
            permissionsViewModel: permissionsViewModel,
            apiAndModelsViewModel: apiAndModelsViewModel,
            selection: selection,
            agentModeViewModel: agentModeViewModel,
            toolboxDeps: toolboxDeps,
            agentEnabled: agentEnabled,
            onAgentToggle: onAgentToggle,
            otherVolumeDuckConfig: otherVolumeDuckConfig,
            otherMeetingsEnabled: otherMeetingsEnabled,
            otherGoogleEnabled: otherGoogleEnabled,
            otherOnMeetingsToggle: otherOnMeetingsToggle,
            otherOnGoogleToggle: otherOnGoogleToggle,
            privacyPreferences: privacyPreferences,
            screenshotProtectionChanged: screenshotProtectionChanged
        )
    }

    private func refreshRootView() {
        guard let window else { return }
        if let hosting = window.contentViewController as? NSHostingController<SettingsWindowView> {
            hosting.rootView = makeRootView()
        } else {
            window.contentViewController = NSHostingController(rootView: makeRootView())
        }
    }

    private func loadIfNeeded(tab: SettingsWindowTab) async {
        switch tab {
        case .features:
            // The Features views refresh their own models and permissions.
            break
        case .apiAndModels:
            await apiAndModelsViewModel.onAppear()
        case .hotkeys:
            break
        case .permissions:
            permissionsViewModel.refresh()
        case .notes:
            selection.ensureNotesController()?.refreshOnShow()
        case .agentMode, .notifications:
            break
        case .toolbox:
            break
        case .integrations:
            break
        case .backup:
            break
        case .other:
            break
        }
    }

}
