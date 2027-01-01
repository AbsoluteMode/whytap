import SwiftUI

/// One live snapshot drives Overview and each function's repair actions.
// WHY: .project-docs/decisions/2026-12-28-settings-overview.md
@MainActor
struct SettingsFeaturesView: View {
    @ObservedObject var selection: SettingsWindowSelection
    @ObservedObject var models: APIAndModelsViewModel
    @ObservedObject var permissions: PermissionsSettingsViewModel
    @ObservedObject private var onDevice: OnDeviceSpeechModelController
    @ObservedObject private var hotkeys: HotkeyPreferences
    private let environment: FeaturesEnvironment
    /// Bumped when a switch or Drop's mode changes outside this view.
    @State private var externalChange = 0

    init(selection: SettingsWindowSelection, models: APIAndModelsViewModel,
         permissions: PermissionsSettingsViewModel, environment: FeaturesEnvironment) {
        self.selection = selection
        self.models = models
        self.permissions = permissions
        self.environment = environment
        self.onDevice = environment.onDevice
        self.hotkeys = environment.hotkeys
    }

    static let contentWidth: CGFloat = 760

    private func snapshot(includeModelPickerDetails: Bool) -> FeatureSetupSnapshot {
        _ = externalChange
        return .live(models: models, permissions: permissions, environment: environment,
                     includeModelPickerDetails: includeModelPickerDetails)
    }

    var body: some View {
        let screen = selection.shownFeature.flatMap { feature in
            FeatureCatalog.info(for: feature).place == .screen ? feature : nil
        }
        let snapshot = snapshot(includeModelPickerDetails: screen != nil)
        Group {
            if screen == .drop {
                DropFeatureView(snapshot: snapshot, selection: selection, models: models,
                                permissions: permissions, environment: environment)
            } else if let feature = screen {
                FeatureScreens(feature: feature,
                               context: FeatureScreenContext(snapshot: snapshot, selection: selection, models: models,
                                                             permissions: permissions, environment: environment))
            } else {
                SettingsOverview(snapshot: snapshot, configuration: hotkeys.configuration, open: selection.visit)
            }
        }
        .id(selection.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            // Monitor's files are read, not polled: Settings never connects to servers.
            await environment.monitor.reloadFiles()
            await models.onAppear()
            if environment.supportsOnDevice { await onDevice.refresh() }
        }
        .onAppear {
            permissions.refresh(restartRecoveryPolling: false)
            // Calendar's status: macOS access and the calendar list now (no
            // prompt, no events), as the Calendars card checks them.
            // WHY: .project-docs/decisions/2026-11-26-every-feature-in-features.md
            environment.calendarConnections.prepareMacCalendars()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh(restartRecoveryPolling: false)
            environment.calendarConnections.prepareMacCalendars()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sidekeyCapabilityFlagsChanged)) { _ in
            externalChange += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .sidekeyDropModeChanged)) { _ in
            externalChange += 1
        }
        // The first sound a capture hears turns System audio into Allowed.
        .onReceive(NotificationCenter.default.publisher(for: SystemAudioAccess.didChange)) { _ in
            externalChange += 1
        }
        // WHY: .project-docs/decisions/2026-11-25-settings-features-refresh.md
        .onReceive(environment.snapshotCountChanges) { _ in externalChange += 1 }
        .onReceive(BrightnessKeys.shared.objectWillChange) { _ in
            guard selection.shownFeature == .display else { return }
            DispatchQueue.main.async { externalChange += 1 }
        }
        .onReceive(environment.layoutSwitch.$isEnabled.dropFirst()) { _ in
            DispatchQueue.main.async { externalChange += 1 }
        }
        .onReceive(AgentProviderStore.shared.objectWillChange) { _ in
            // The Agent counts as on only while its native provider is connected.
            DispatchQueue.main.async { externalChange += 1 }
        }
    }
}

/// The screen of each feature that has one, other than Drop: the template
/// with the feature's own settings. A new screen is one case here and its
/// `place: .screen` in the catalog.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
@MainActor
struct FeatureScreens: View {
    let feature: AppFeature
    let context: FeatureScreenContext

    private func integrationLink(_ section: IntegrationSection, detail: String) -> some View {
        MacCard {
            SettingsLink(title: section.searchTitle, symbol: section.symbol, detail: detail) {
                context.selection.follow(.integration(section))
            }
        }
    }

    var body: some View {
        switch feature {
        case .agent:
            ScrollViewReader { reader in
                SwitchFeatureScreen(feature: .agent, context: context) {
                    AgentFeatureSettings(settings: context.environment.agentSettings,
                                         models: context.models, onAddKey: context.selection.showAPIKeys,
                                         showModel: !context.snapshot.agentOn || context.snapshot.agentModelReady)
                    if AgentSourcesGate.isEnabled {
                        integrationLink(.connectors, detail: "Choose which services Ask Whytap can use.")
                    }
                }
                // The setup action can originate on this very screen, above the model picker.
                .onReceive(context.selection.$focusedFeature) { target in
                    guard target == .agent else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard context.selection.focusedFeature == .agent,
                              context.selection.shownFeature == .agent else { return }
                        reader.scrollTo(AIFeature.agent, anchor: .top)
                        context.selection.focusedFeature = nil
                    }
                }
            }
        case .meetings:
            SwitchFeatureScreen(feature: .meetings, context: context) {
                MeetingsFeatureSettings(notifications: context.environment.meetingNotifications,
                                        openNotes: { context.selection.follow(.tab(.notes)) })
            }
        case .googleSearch:
            SwitchFeatureScreen(feature: .googleSearch, context: context) { EmptyView() }
        case .layoutSwitch:
            SwitchFeatureScreen(feature: .layoutSwitch, context: context) {
                LayoutSwitchSettings(controller: context.environment.layoutSwitch)
            }
        case .hover:
            HoverFeatureView(context: context)
        case .notify:
            NotifyFeatureView(context: context)
        case .monitor:
            MonitorFeatureView(context: context)
        case .translateSubtitles:
            TranslationSettings(context: context)
        case .screenshots:
            FeatureScreenView(feature: feature, context: context) {
                CapturePractice(context: context)
                MacCard {
                    ScreenshotProtectionRow(privacyPreferences: context.environment.capturePrivacy,
                                            screenshotProtectionChanged: context.environment.applyCapturePrivacy)
                }
                SettingsSection(title: "How to hide private details") {
                    Text("Select the area first. Use Redact to cover private details before copying the screenshot.")
                        .font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                        .padding(.horizontal, 6)
                }
            }
        // WHY: .project-docs/decisions/2026-11-26-every-feature-in-features.md
        case .history:
            FeatureScreenView(feature: feature, context: context) {
                HistoryPractice()
                IslandToolActions(rows: [
                    .init(title: "Your history", subtitle: "Paste a copied item, dictation or answer into the active app.",
                          button: "Open History") { context.environment.openHoverPanel(.history) },
                ])
            }
        case .display:
            FeatureScreenView(feature: feature, context: context) {
                BrightnessPractice()
                IslandToolActions(rows: [
                    .init(title: "Adjust brightness", subtitle: "Use the slider in Edge.",
                          button: "Open slider") { context.environment.openHoverPanel(.brightness) },
                ])
                VStack(alignment: .leading, spacing: 0) {
                    MacGroupTitle(title: "Settings")
                    DisplayBrightnessSettings()
                }
            }
        case .calendar:
            FeatureScreenView(feature: feature, context: context) {
                IslandToolActions(rows: [
                    .init(title: "Today", subtitle: CalendarAvailability.isOpen
                              ? "See today’s events in Edge." : CalendarAvailability.message,
                          button: "Open Calendar", isEnabled: CalendarAvailability.isOpen) {
                        context.environment.openHoverPanel(.calendar)
                    },
                ])
                integrationLink(.calendars, detail: "Manage calendars shown in Edge.")
            }
        case .todo:
            FeatureScreenView(feature: feature, context: context) {
                TaskPractice()
                IslandToolActions(rows: [
                    .init(title: "Your tasks", subtitle: "Opens To Do in the island.",
                          button: "Open To Do") { context.environment.openHoverPanel(.tasks) },
                ])
                integrationLink(.todo, detail: "Choose which services to check for new tasks.")
                MacCard {
                    SettingsLink(title: "Notifications", symbol: "bell", detail: "Choose a sound for task updates.") {
                        context.selection.follow(.feature(.notify))
                    }
                }
            }
        case .caseVault:
            FeatureScreenView(feature: feature, context: context) {
                CaseFeatureSettings(protection: context.environment.caseProtect) {
                    context.environment.openHoverPanel(.caseVault)
                }
                MacCard {
                    SettingsLink(title: "Plugins", symbol: IntegrationSection.plugins.symbol,
                                 detail: "Manage access to Whytap for Claude Code and Codex.") {
                        context.selection.follow(.integration(.plugins))
                    }
                    MacRowSeparator()
                    SettingsLink(title: "API keys & servers", symbol: "key.horizontal",
                                 detail: "For dictation, translation and Ask Whytap.") {
                        context.selection.showAPIKeys()
                    }
                }
            }
        case .drop:
            // Drawn by DropFeatureView; never reached.
            EmptyView()
        }
    }
}

@MainActor
struct CaseFeatureSettings: View {
    @ObservedObject var protection: CaseProtectSettings
    let openCase: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                MacRow(title: "Your keys", subtitle: "Group keys by project and choose which commands need approval.") {
                    MacButton(title: "Open Case", action: openCase).fixedSize()
                        .accessibilityLabel("Open Case")
                }
                MacRowSeparator()
                MacRow(title: "Case Protect",
                       subtitle: "While Case is unlocked, warn me if a saved key appears in local AI chats. No connection needed.") {
                    MacSwitch(isOn: $protection.isEnabled, size: .compact, label: "Case Protect")
                }
            }
        }
    }
}

/// An island tool's screen: the buttons that open or start it.
struct IslandToolActions: View {
    struct Row: Identifiable {
        let title: String
        let subtitle: String
        let button: String
        var isEnabled = true
        let action: () -> Void
        var id: String { title }
    }

    let rows: [Row]

    static func translation(open: @escaping (TranslationWindowController.Mode) -> Void) -> Self {
        Self(rows: [
            .init(title: "Translate", subtitle: "Type or paste text in the translation window.",
                  button: "Try Translate") { open(.text) },
            .init(title: "Subtitles", subtitle: "Start live subtitles for what your Mac is playing.",
                  button: "Try Subtitles") { open(.subtitles) },
        ])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { MacRowSeparator() }
                    MacRow(title: row.title, subtitle: row.subtitle) {
                        MacButton(title: row.button, isEnabled: row.isEnabled, action: row.action)
                            .fixedSize()
                            .accessibilityLabel(row.button)
                    }
                }
            }
        }
    }
}

/// Keep a feature recognizable in the list, its header and its shortcut rows.
// WHY: docs/decisions/2026-12-29-settings-icons.md
struct FeatureIcon: View {
    enum Size { case row, header }

    let feature: AppFeature
    let size: Size

    var body: some View {
        SettingsIconView(icon: feature.settingsIcon, size: size == .row ? 22 : 26, fallback: feature.symbol)
            .foregroundStyle(MacSettingsTheme.text2)
    }
}
