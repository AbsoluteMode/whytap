import SwiftUI

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// A connection can finish while the settings window is already open.
@MainActor
struct AgentComputerUseRow: View {
    @ObservedObject var settings: AgentSettingsStore
    @ObservedObject var provider: AgentProviderStore

    var body: some View {
        if provider.activeProvider == .native {
            MacRowSeparator()
            let detail = settings.allowActions
                ? "The Agent can share this display with your model, click, type and send immediately. Sharing ends with the task. Stay at your Mac."
                : "Turn on file edits and commands to let the Agent use your Mac."
            MacRow(title: "Computer Use", subtitle: detail) {
                MacSwitch(isOn: $settings.computerUse, isEnabled: settings.allowActions || settings.computerUse,
                          label: "Computer Use")
                    .accessibilityHint(detail)
            }
        }
    }
}
