import AppKit
import SwiftUI

// WHY: .project-docs/decisions/2026-12-30-settings-integrations.md
enum IntegrationSection: String, CaseIterable {
    case connectors = "Connectors"
    case plugins = "Plugins"
    case calendars = "Calendars"
    case todo = "To Do"
    case backup = "Backup"

    static let available = allCases.filter { $0 != .connectors || AgentSourcesGate.isEnabled }
    static let defaultSection = available.first ?? .plugins
    static let serviceNames = ConnectorService.allCases.map(\.title).joined(separator: ", ")

    var searchTitle: String {
        switch self {
        case .connectors, .plugins: rawValue
        case .backup: SettingsWindowTab.backup.title
        case .calendars: "Calendars on this Mac"
        case .todo: "To Do services"
        }
    }

    var aliases: String {
        switch self {
        case .connectors:
            "ask whytap agent add connector custom mcp server folder mail почта коннекторы телеграм " + Self.serviceNames
        case .plugins: "coding tools plugin claude code codex whycode mcp app access плагины кодекс"
        case .calendars: "apple calendar internet accounts outlook календари учетные записи"
        case .todo: "tasks to-do connectors checks task services задачи сервисы"
        case .backup: "github repository token restore transfer recovery code move to another mac резервная копия восстановление перенос синхронизация"
        }
    }

    var symbol: String {
        switch self {
        case .connectors: "link"
        case .plugins: "puzzlepiece.extension"
        case .calendars: "calendar"
        case .todo: "checklist"
        case .backup: "externaldrive.badge.timemachine"
        }
    }
}

struct IntegrationHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct IntegrationPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .padding(.bottom, 16)
        }
        .focusable(false)
    }
}

@MainActor
struct SettingsIntegrationsView: View {
    @ObservedObject var selection: SettingsWindowSelection
    var environment: FeaturesEnvironment?
    var codingTools: CodingToolsAccess?
    var backup: BackupViewModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(SettingsWindowTab.integrations.title)
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            MacSegmented(items: IntegrationSection.available.map { .init(value: $0, label: $0.rawValue) },
                         selection: $selection.integrationSection)
            section.id(selection.integrationSection)
        }
        .foregroundStyle(MacSettingsTheme.text)
        .frame(maxWidth: SettingsFeaturesView.contentWidth, alignment: .topLeading)
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Each section owns its loading work. Showing the Agent never asks a
    /// coding client for services or checks the backup account.
    @ViewBuilder private var section: some View {
        switch selection.integrationSection {
        case .connectors:
            IntegrationPage {
                AgentIntegrations(settings: environment?.agentSettings ?? .shared, sources: environment?.agentSources)
            }
        case .plugins:
            IntegrationPage {
                HarnessAccessSettingsSection(tools: codingTools ?? .shared)
                MacCard {
                    SettingsLink(title: "Case", symbol: "key", detail: "Open Connect to choose which projects can use saved keys.") {
                        selection.follow(.feature(.caseVault))
                    }
                }
            }
        case .calendars:
            IntegrationPage {
                SettingsCalendarIntegrationsView(connections: environment?.calendarConnections ?? .shared)
            }
        case .todo:
            IntegrationPage {
                TodoConnectorsSection(model: environment?.todoConnectors ?? FeaturesEnvironment.sharedTodoConnectors,
                                      copyText: environment?.copyText ?? FeaturesEnvironment.copyToClipboard)
            }
        case .backup:
            SettingsBackupView(model: backup ?? .shared)
        }
    }
}

@MainActor
private struct AgentIntegrations: View {
    @ObservedObject var settings: AgentSettingsStore
    let sources: SourcesController?

    var body: some View {
        if AgentSourcesGate.isEnabled {
            AgentSourcesSection(controller: sources ?? SourcesController.shared,
                                allowActions: settings.allowActions, bypassMode: settings.bypassMode)
        }
    }
}

@MainActor
struct GitHubBackupIntegration: View {
    @ObservedObject var model: BackupViewModel
    @State private var showToken = false
    @State private var token = ""

    var body: some View {
        MacCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    GitHubConnectionLabel(model: model)
                    Spacer()
                    if model.canUseGitHubBackup {
                        IntegrationAction(title: "Check connection", enabled: !model.isBusy) {
                            Task { await model.checkGitHubConnection() }
                        }
                        IntegrationAction(title: "Disconnect",
                                  enabled: !model.isBusy && !model.hasPendingMaintenance && !model.needsRestart) {
                            model.disconnectGitHub()
                        }
                    } else {
                        if !showToken {
                            IntegrationAction(title: "Use access token", enabled: !model.isBusy) { showToken = true }
                        }
                        IntegrationAction(title: "Connect GitHub", primary: !showToken, enabled: !model.isBusy) {
                            Task {
                                await model.connectExistingGitHub()
                                if !model.canUseGitHubBackup { showToken = true }
                            }
                        }
                    }
                }
                if model.canUseGitHubBackup {
                    Text(model.destinationName.replacingOccurrences(of: "GitHub · ", with: ""))
                        .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                } else if showToken {
                    MacField(placeholder: "GitHub access token", text: $token, isSecure: true)
                        .modifier(ConnectorFieldFeedback())
                        .accessibilityLabel("GitHub access token")
                        .onSubmit { connectToken() }
                    HStack {
                        IntegrationLink(title: "Create token", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Whytap%20Backup")!)
                            .font(.system(size: 12))
                        Spacer()
                        IntegrationAction(title: "Connect", primary: true,
                                  enabled: !model.isBusy && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                            connectToken()
                        }
                    }
                }
                if let error = model.githubConnectionError {
                    Text(error).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(14)
        }
        .onChange(of: model.canUseGitHubBackup) { _, connected in
            if connected { token = ""; showToken = false }
        }
        .onDisappear { token = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in token = "" }
    }

    private func connectToken() {
        guard !model.isBusy, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let value = token; token = ""
        Task { await model.connectGitHub(token: value) }
    }
}

@MainActor
struct GitHubConnectionLabel: View {
    @ObservedObject var model: BackupViewModel

    private var title: String {
        switch model.githubConnectionState {
        case .disconnected: return "GitHub · Not connected"
        case .checking: return "GitHub · Checking…"
        case .connected: return "GitHub · Connected"
        case .needsAttention: return "GitHub · Reconnect"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if model.githubConnectionState == .checking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.canUseGitHubBackup ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.canUseGitHubBackup ? MacSettingsTheme.green : MacSettingsTheme.text2)
            }
            Text(title).font(.system(size: 13, weight: .medium))
        }.accessibilityElement(children: .combine).accessibilityLabel(title)
    }
}
