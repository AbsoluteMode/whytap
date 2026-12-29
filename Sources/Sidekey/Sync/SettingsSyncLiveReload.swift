import Foundation

/// Shows settings that arrived from another Mac without a relaunch. Most
/// preferences are read from UserDefaults on every use; the stores below keep
/// their own copy and reload it here. Credentials are read on every request
/// but a synced key can invalidate checks made using the previous key.
// WHY: .project-docs/decisions/2026-11-20-settings-sync.md
@MainActor
enum SettingsSyncLiveReload {
    static let providerKeyChanged = Notification.Name("whytap.sync.providerKeyChanged")

    static func invalidateProviderChecks(_ names: Set<String>, routing: AIRoutingStore,
                                         checks: ModelCheckStore, statuses: KeyStatusStore, catalogs: ModelCatalogStore) {
        let servers = routing.state.servers.map { ProviderAccount.server($0.id) }
        for account in ProviderAccount.builtIn + servers {
            guard let name = account.keychainAccount(in: routing), names.contains(name) else { continue }
            let features = AIFeature.routableCases.filter { routing.route(for: $0)?.account == account }
            checks.forget(account, features: features)
            statuses.forget(account)
            catalogs.forget(account)
            NotificationCenter.default.post(name: providerKeyChanged, object: routing, userInfo: ["account": account])
        }
    }

    static func reload(items: Set<String>, defaults: UserDefaults = .standard,
                       layoutSwitch: LayoutSwitchController? = nil, vocabulary: VocabularyCache = .shared,
                       hoverStore: HoverLayoutStore? = nil) {
        // The Tavily key decides the Agent's search and the Models → Search row.
        let accounts = Set(items.compactMap(SettingsSyncItem.secretAccount))
        if accounts.contains(TavilySearch.keychainAccount) {
            NotificationCenter.default.post(name: .whytapTavilyKeyChanged, object: nil)
        }
        let keys = Set(items.compactMap(SettingsSyncItem.preferenceKey))
        if keys.contains(ConfigBackupRegistry.aiRoutingKey) { AIRoutingStore.shared.reloadFromDefaults() }
        if !accounts.isEmpty {
            invalidateProviderChecks(accounts, routing: .shared, checks: .shared, statuses: .shared, catalogs: .shared)
        }
        guard !keys.isEmpty else { return }
        if keys.contains(AgentSettingsStore.webSearchChoiceKey) { AgentSettingsStore.shared.reloadWebSearchChoice() }
        // A synced harness on a Mac without that CLI says "not installed" at the turn; never the other CLI.
        if keys.contains(AgentProviderStore.key) { AgentProviderStore.shared.reload() }
        if keys.contains(where: { $0.hasPrefix("hotkeys.") }) { HotkeyPreferences.shared.reloadFromDefaults() }
        if !keys.isDisjoint(with: [LayoutSwitchController.exceptionsKey, LayoutSwitchController.alwaysKey,
                                   LayoutSwitchController.flipShortcutKey]) {
            (layoutSwitch ?? .shared).reloadSyncedPreferences()
        }
        if keys.contains(VocabularyCache.defaultsKey) { vocabulary.notifyChange() }
        if keys.contains(HoverLayoutStore.defaultsKey) || keys.contains(HoverLayoutStore.edgeKey) {
            (hoverStore ?? .shared).reloadFromDefaults()
        }
        if keys.contains(TaskStatusNotifications.enabledKey) { TaskStatusNotifications.shared.reloadFromDefaults() }
        if keys.contains("notifications.sourceSounds") { NotificationSoundSettings.shared.reloadFromDefaults() }
        if keys.contains(BrightnessKeys.defaultsKey) {
            BrightnessKeys.shared.setEnabled(defaults.bool(forKey: BrightnessKeys.defaultsKey))
        }
        if keys.contains("sidekey.preferences.hideHelpers") || keys.contains("sidekey.preferences.hideIslandHoverWidgets") {
            DisplayPreferences.shared.reloadFromDefaults()
        }
        if keys.contains(PrivacyPreferences.screenshotProtectionKey) {
            NotificationCenter.default.post(name: PrivacyPreferences.screenshotProtectionDidSync, object: defaults)
        }
        if keys.contains("sidekey.preferences.transcriptionMode") {
            NotificationCenter.default.post(name: .sidekeyDropModeChanged, object: nil)
        }
        if keys.contains(where: { ["sidekey.preferences.agentEnabled", "sidekey.preferences.meetingsEnabled",
                                    "sidekey.preferences.googleEnabled"].contains($0) }) {
            NotificationCenter.default.post(name: .sidekeyCapabilityFlagsChanged, object: nil)
        }
        if keys.contains(IslandIdlePreferences.isEnabledDefaultsKey) {
            NotificationCenter.default.post(name: IslandIdlePreferences.didChangeNotification, object: nil)
        }
    }
}
