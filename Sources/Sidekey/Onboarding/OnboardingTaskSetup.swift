import SwiftUI

/// Each picker owns a single real feature. Adding a provider in this sheet
/// never applies the optional bulk-assignment proposal from Settings.
struct OnboardingTaskSetup: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject var models: APIAndModelsViewModel
    @ObservedObject var agent: AgentModelSettings
    let step: OnboardingStep
    @State private var showsKeys = false

    var body: some View {
        Group {
            switch step {
            case .meetingModels: meetingModels
            case .agentSetup: agentSetup
            case .callSubtitles: subtitles
            default: EmptyView()
            }
        }
        .sheet(isPresented: $showsKeys) {
            OnboardingProviderSheet(models: models, onClose: { showsKeys = false })
        }
    }

    private func openKeys() { showsKeys = true }

    private var meetingRows: [FeatureRow] {
        let features: [AIFeature] = model.transcriptOnly ? [.meetings] : [.meetings, .meetingNotes]
        return features.compactMap { feature in models.rows.first { $0.feature == feature } }
    }

    private var meetingModels: some View {
        let rows = meetingRows
        let busy = rows.contains(where: \.isChecking)
        let ready = model.meetingModelsReady(transcriptOnly: model.transcriptOnly)
        let message = rows.compactMap(\.message).first
        return OnboardingTaskPage(title: model.transcriptOnly ? "Transcribe your calls." : "Set up Meeting Notes.",
                                  detail: model.transcriptOnly ? "Speech recognition turns the call into text."
                                  : "Speech recognition writes the transcript. A text model turns it into notes.") {
            OnboardingTaskCard {
                ForEach(rows) { row in
                    HStack {
                        Text(row.feature == .meetings ? "Speech" : "Notes")
                        Spacer()
                        ModelMenu(viewModel: models, feature: row.feature, label: row.selectionLabel,
                                  onAddKey: openKeys, width: 258)
                            .disabled(row.isChecking)
                    }
                }
                if let message { problem(message) }
            }
        } actions: {
            actions(ready: ready, busy: busy, proceed: model.next)
        }
    }

    private var agentSetup: some View {
        let row = models.agentModelRow
        let busy = agent.isChecking || row?.isChecking == true
        let ready = agent.connected
        let needsEnable = model.taskActions?.agentEnabled() != true
        return OnboardingTaskPage(title: "Connect your agent.", detail: "Choose a model that can use tools.") {
            OnboardingTaskCard {
                if let row {
                    HStack {
                        Text("Model")
                        Spacer()
                        ModelMenu(viewModel: models, feature: .agent, label: agent.menuLabel(for: row),
                                  onAddKey: openKeys, onSelected: { await agent.useModel() }, width: 258)
                            .disabled(busy)
                    }
                    if let message = row.message ?? model.taskError {
                        problem(message)
                    } else if agent.statusLine.isProblem {
                        problem(agent.statusLine.text)
                    }
                    if !ready && !busy, let action = agent.actionTitle {
                        OnboardingTaskSecondary(title: action) { Task { await agent.useModel() } }
                    }
                }
            }
        } actions: {
            actions(ready: ready, busy: busy, enableAgent: needsEnable, proceed: model.confirmAgentSetup)
        }
    }

    private var subtitles: some View {
        let slot = models.audioTranslate
        return OnboardingTaskPage(title: "Live subtitles.",
                                  detail: "When you press Start, your provider receives audio from your whole Mac.") {
            OnboardingTaskCard {
                HStack {
                    Text("Provider")
                    Spacer()
                    SubtitlesModelMenu(viewModel: models, onAddKey: openKeys, width: 258)
                }
                if let issue = slot.issue { problem(issue) }
            }
        } actions: {
            HStack(spacing: 8) {
                if slot.isActive {
                    OnboardingContinueButton(action: model.next)
                } else {
                    OnboardingWirePill("Add API key", isDefault: true, action: openKeys)
                }
                OnboardingTaskSecondary(title: "Type instead") { model.chooseCallContext(subtitles: false) }
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Text(text)
            .font(OnboardingTheme.sans(12.5))
            .foregroundStyle(OnboardingTheme.orange)
            .lineLimit(3)
            .help(text)
    }

    private func actions(ready: Bool, busy: Bool, enableAgent: Bool = false,
                         proceed: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView("Checking model…").controlSize(.small)
            } else if ready && enableAgent {
                OnboardingWirePill("Enable Ask Whytap", isDefault: true, action: proceed)
            } else if ready {
                OnboardingContinueButton(action: proceed)
            } else {
                OnboardingWirePill("API keys and servers", isDefault: true, action: openKeys)
            }
            if !ready && !busy {
                OnboardingTaskSecondary(title: "Set up later", action: model.deferSetup)
            }
        }
    }
}

private struct OnboardingProviderSheet: View {
    @ObservedObject var models: APIAndModelsViewModel
    let onClose: () -> Void
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("API keys and servers")
                .font(OnboardingTheme.sans(17, weight: .semibold))
            ScrollView {
                ProviderKeyTiles(viewModel: models, onSaveResult: { accepted in
                    if accepted { onClose() }
                }, onSaveFailure: { failure = $0 })
                    .padding(2)
            }
            HStack {
                if let failure {
                    Text(failure).foregroundStyle(OnboardingTheme.orange)
                        .font(OnboardingTheme.sans(12.5)).lineLimit(3).help(failure)
                }
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 580, height: 416)
        .background(OnboardingTheme.bg)
        .preferredColorScheme(.dark)
        .onDisappear { models.proposal = nil }
    }
}
