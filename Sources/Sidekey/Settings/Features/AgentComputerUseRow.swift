import SwiftUI

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// A connection can finish while the settings window is already open.
@MainActor
struct AgentComputerUseRow: View {
    @ObservedObject var settings: AgentSettingsStore
    @ObservedObject var provider: AgentProviderStore
    var models: APIAndModelsViewModel?
    var onAddKey: () -> Void = {}

    var body: some View {
        if provider.activeProvider == .native {
            MacRowSeparator()
            let detail = settings.allowActions
                ? "The Agent can share this display with your model, click and type immediately. Sharing stays on while you hold the voice key and ends with the task after you release it. Stay at your Mac."
                : "Turn on file edits and commands to let the Agent use your Mac."
            MacRow(title: "Computer Use", subtitle: detail) {
                MacSwitch(isOn: $settings.computerUse, isEnabled: settings.allowActions || settings.computerUse,
                          label: "Computer Use")
                    .accessibilityHint(detail)
            }
            if settings.computerUse, settings.allowActions, let models {
                MacRowSeparator()
                AgentComputerUseModelRow(settings: settings, models: models, onAddKey: onAddKey)
            }
        }
    }
}

/// The Agent's own model, chosen here from the ones that can see the screen.
/// One model answers and works on the Mac: a second route would lose the
/// conversation between a question and the action it leads to.
// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
@MainActor
struct AgentComputerUseModelRow: View {
    @ObservedObject var settings: AgentSettingsStore
    @ObservedObject var models: APIAndModelsViewModel
    let onAddKey: () -> Void

    static let title = "Computer Use model"

    /// What the row says about the current model, and whether it needs action.
    static func status(hasModel: Bool, seesImages: Bool?) -> (text: String, warns: Bool) {
        let list = "The list shows models that can see the screen and use tools. The Agent answers with the same model."
        guard hasModel else { return ("Choose a model to use your Mac. " + list, true) }
        switch seesImages {
        case true?: return (list, false)
        case false?: return ("This model can’t see the screen, so Computer Use won’t start. Choose another one.", true)
        case nil: return ("It’s unknown whether this model can see the screen. If Computer Use fails, choose one from the list.", true)
        }
    }

    var body: some View {
        if let row = models.agentModelRow {
            let status = Self.status(hasModel: settings.selectedOpenCodeModel != nil, seesImages: settings.selectedImageSupport)
            MacRow(title: Self.title, subtitle: row.message ?? status.text, leading: {
                if row.message != nil || status.warns {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(MacSettingsTheme.orange)
                        .accessibilityLabel("Warning")
                }
            }, trailing: {
                HStack(spacing: 8) {
                    if row.isChecking { ProgressView().controlSize(.small) }
                    ComputerUseModelMenu(viewModel: models, label: row.selectionLabel, onAddKey: onAddKey)
                        .disabled(row.isChecking)
                }
            })
        }
    }
}

/// The Agent's model dropdown, narrowed to what Computer Use can work with.
@MainActor
private struct ComputerUseModelMenu: View {
    private static let width: CGFloat = 220

    @ObservedObject var viewModel: APIAndModelsViewModel
    let label: String
    let onAddKey: () -> Void
    @State private var isPresented = false
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            MacPopupLabel(title: label, minWidth: Self.width, maxWidth: Self.width)
        }
        .buttonStyle(APIModelFeedbackStyle(cornerRadius: MacPopupMetrics.radius, focused: focused))
        .focused($focused)
        .help(label)
        .accessibilityLabel(AgentComputerUseModelRow.title)
        .accessibilityValue(label)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ModelPicker(
                sections: ModelVision.computerUse(viewModel.sections(for: .agent)),
                missingProviderHint: viewModel.missingProviderHint(for: .agent),
                onSelect: { account, model in
                    isPresented = false
                    Task { await viewModel.select(model: model, account: account, for: .agent) }
                },
                onRefresh: { await viewModel.refreshModels() },
                onAddKey: { isPresented = false; onAddKey() },
                onClose: { isPresented = false }
            )
        }
        .onChange(of: isPresented) { _, shown in
            if !shown { focused = true }
        }
    }
}
