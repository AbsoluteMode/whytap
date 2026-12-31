import SwiftUI

/// Both Agent setup screens edit the dedicated native route. Merely
/// visiting Advanced never activates a saved model or probes its key.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
struct AgentModelControls: View {
    private static let controlWidth: CGFloat = 220

    @ObservedObject var model: AgentModelSettings
    @ObservedObject var models: APIAndModelsViewModel
    let onAddKey: () -> Void
    var inAdvanced = false

    var body: some View {
        if let row = models.agentModelRow {
            VStack(alignment: .leading, spacing: 0) {
                fields(row)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                MacRowSeparator()
                status(row)
            }
        }
    }

    private func fields(_ row: FeatureRow) -> some View {
        let settings = model.settings
        let busy = row.isChecking || model.isChecking
        return VStack(alignment: .leading, spacing: 8) {
            field("Model") {
                if inAdvanced {
                    GeometryReader { proxy in
                        menu(row, width: proxy.size.width)
                    }
                    .frame(height: MacPopupMetrics.height)
                } else {
                    menu(row, width: Self.controlWidth)
                }
                if row.isChecking { ProgressView().controlSize(.small) }
            }
            if let choice = row.provider {
                field("Provider") {
                    ProviderMenu(viewModel: models, feature: .agent, choice: choice, width: Self.controlWidth,
                                 loadOnInteraction: inAdvanced)
                }
            }
            let levels = settings.nativeEfforts
            if let saved = settings.pendingNativeEffort {
                field("Reasoning") { PendingReasoningLabel(level: saved) }
            } else if !levels.isEmpty {
                field("Reasoning") {
                    MacPopup<String>(items: [.init(value: "auto", label: "Auto")]
                                     + levels.map { .init(value: $0, label: AgentModelSettings.effortLabel($0)) },
                                     selection: Binding(get: { settings.nativeEffort ?? "auto" },
                                                        set: { settings.nativeEffort = $0 == "auto" ? nil : $0 }),
                                     minWidth: Self.controlWidth, maxWidth: Self.controlWidth, showsFeedback: true)
                        .accessibilityLabel("Reasoning for Whytap Agent")
                }
            }
            if settings.nativePriorityAvailable {
                let priority = Binding(get: { settings.nativePriority }, set: { settings.nativePriority = $0 })
                if inAdvanced {
                    field("Priority") {
                        MacSwitch(isOn: priority, size: .compact, label: "Priority for Whytap Agent, higher cost")
                        Text("Higher cost").font(.system(size: 11)).foregroundStyle(MacSettingsTheme.text2)
                    }
                } else {
                    field("Speed") {
                        MacPopup(items: [.init(value: false, label: "Auto"),
                                         .init(value: true, label: "Priority · Higher cost")],
                                 selection: priority, minWidth: Self.controlWidth, maxWidth: Self.controlWidth, showsFeedback: true)
                            .accessibilityLabel("Speed")
                    }
                }
            }
            if let message = row.message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(busy)
    }

    private func menu(_ row: FeatureRow, width: CGFloat) -> some View {
        ModelMenu(viewModel: models, feature: .agent, label: model.menuLabel(for: row),
                  onAddKey: onAddKey, onSelected: { await model.useModel() }, width: width)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: inAdvanced ? 12 : 10) {
            Text(label)
                .font(.system(size: inAdvanced ? 12 : 11.5))
                .foregroundStyle(inAdvanced ? MacSettingsTheme.text : MacSettingsTheme.text2)
                .frame(width: inAdvanced ? 116 : 72, alignment: .leading)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: MacPopupMetrics.height, alignment: .leading)
    }

    private func status(_ row: FeatureRow) -> some View {
        let line = model.statusLine
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if model.isChecking { ProgressView().controlSize(.mini) }
            Text(line.text)
                .font(.system(size: 11.5))
                .foregroundStyle(line.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let title = model.actionTitle {
                APIModelAction(title: title, isEnabled: !row.isChecking && !model.isChecking) {
                    Task { await model.useModel() }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
