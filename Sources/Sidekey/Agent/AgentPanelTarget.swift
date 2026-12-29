import Foundation

/// Keep the destination list independent of tool activation. Adding a tool
/// to the catalog never makes its command available to navigation.
enum AgentPanelTarget: Equatable {
    case edge
    case drawer(HoverInlinePanel)
    case settings(SettingsWindowTab)

    init(_ destination: AgentPanelRequest.Destination) {
        switch destination {
        case .edge: self = .edge
        case .caseVault: self = .drawer(.caseVault)
        case .history: self = .drawer(.history)
        case .tasks: self = .drawer(.tasks)
        case .display: self = .drawer(.brightness)
        case .settings, .features: self = .settings(.features)
        case .models: self = .settings(.apiAndModels)
        case .hotkeys: self = .settings(.hotkeys)
        case .permissions: self = .settings(.permissions)
        case .general: self = .settings(.other)
        case .agent: self = .settings(.agentMode)
        }
    }

    // AgentWork's existing show operation has a wider set of destinations.
    // Reuse the same presentation checks where the two routes overlap.
    @MainActor
    init?(workspace destination: AgentFeatureActions.Destination) {
        switch destination {
        case .panel(let panel) where [.caseVault, .history, .tasks, .brightness].contains(panel):
            self = .drawer(panel)
        case .settings(let tab) where [.features, .apiAndModels, .hotkeys, .permissions, .other, .agentMode].contains(tab):
            self = .settings(tab)
        case .feature(.agent): self = .settings(.agentMode)
        case .tool(let tool):
            switch HoverSlotRouter.effect(for: tool) {
            case .openSettings: self = .settings(.features)
            case .openHotkeys: self = .settings(.hotkeys)
            default: return nil
            }
        default: return nil
        }
    }

    @MainActor
    static func canOpen(in state: AppState) -> Bool {
        state.agentPhase == .executing && state.phase == .idle
            && !state.screenshotActive && !state.screenshotPreparing && !state.hotkeyRecordingActive
            && !state.agentApprovalActive && !state.caseApprovalActive && !state.caseCardAttached
            && state.casePin == nil && !state.caseEditorBusy && !state.layoutSwitchCardAttached
            && !state.meetingSuggestionActive && !state.calendarConnectionActive
            && state.meetingImportStatus == nil && state.updateAvailable == nil
    }
}
