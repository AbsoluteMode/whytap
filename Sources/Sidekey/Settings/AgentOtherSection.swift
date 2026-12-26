import SwiftUI

/// The Agent's switch and its words, shared by the Agent's screen in
/// Features and onboarding. It was a group in Settings -> Other until every
/// feature got its own screen; the name is kept for the callers.
/// Choose the Agent model in Keys & models → Models → Agent.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
enum AgentOtherSection {
    enum Problem: Equatable {
        case noAgentModel

        var message: String {
            switch self {
            case .noAgentModel: return "Choose a model in Keys & models → Models → Agent."
            }
        }
    }

    static let title = "Agent"
    static let subtitle = "Ask by text or voice. Shortcuts in Hotkeys."
    static let actionsTitle = "Allow file edits and commands"
    static let actionsSubtitle = "Review messages, file edits and commands in the island. Turn off to limit the Agent to reading and answering."
    static let actionsBypassedSubtitle = "Bypass mode skips Agent confirmations. Turn off file edits and commands to limit the Agent to reading and answering."
    static let bypassTitle = "Bypass mode"
    static let bypassSubtitle = "The Agent can send messages, edit files and run commands without asking. Case still requires confirmation to delete projects."

    /// The shortcuts are on only after the user has set up Whytap Agent.
    static func isOn(enabled: Bool, activeProvider: CLIProviderID?) -> Bool {
        enabled && activeProvider == .native
    }

    static func videoShortcuts(_ configuration: HotkeyConfiguration) -> [FeatureVideoShortcut] {
        [FeatureVideoShortcut(label: "Text", contents: configuration.agentTextShortcut.contents),
         FeatureVideoShortcut(label: "Voice", contents: configuration.agentVoiceShortcut.contents)]
    }

    /// Turning the Agent off keeps the chosen model and key.
    static func turn(_ on: Bool, store: AgentProviderStore, onAgentToggle: (Bool) -> Void) -> Problem? {
        guard on else {
            onAgentToggle(false)
            return nil
        }
        guard isOn(enabled: true, activeProvider: store.activeProvider) else { return .noAgentModel }
        onAgentToggle(true)
        return nil
    }
}
