import SwiftUI

/// The Agent's harness selection, its model, reasoning
/// and available speed tiers. One view for Keys & models → Models → Harness and
/// Features → Agent, so both always show the same choice.
// WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
@MainActor
struct HarnessControls: View {
    static let labelWidth: CGFloat = 72
    static let controlWidth: CGFloat = 220

    @ObservedObject var model: HarnessSettingsModel

    var models: APIAndModelsViewModel?
    var onAddKey: () -> Void = {}

    private var settings: AgentSettingsStore { model.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Self.field("Harness") {
                MacMenu(title: model.displayed.map(HarnessSettingsModel.name) ?? "Choose…",
                        minWidth: Self.controlWidth, maxWidth: Self.controlWidth, showsFeedback: true,
                        leadingBrand: model.displayed == .native ? .whytapAgent : nil) {
                    ForEach(AgentProviderStore.harnesses, id: \.self) { id in
                        Button {
                            Task { await model.choose(id) }
                        } label: {
                            if id == model.active {
                                Label(HarnessSettingsModel.name(id), systemImage: "checkmark")
                            } else {
                                Text(HarnessSettingsModel.name(id))
                            }
                        }
                    }
                }
                .disabled(model.isChecking)
            }
            switch model.displayed {
            case .claude: claudeControls
            case .codex: codexControls
            case .native:
                if let models {
                    NativeModelControls(models: models, harness: model, onAddKey: onAddKey)
                }
            case .opencode, nil: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var claudeControls: some View {
        let options = AgentControlsClaude.modelOptions(catalog: settings.claudeCatalog, selected: settings.claudeRunModel)
        Self.field("Model") {
            MacPopup(items: options.map { .init(value: $0.value, label: $0.label) },
                     selection: Binding(get: { settings.claudeRunModel ?? ClaudeModelCatalog.cliDefaultValue },
                                        set: { settings.claudeModel = $0 == ClaudeModelCatalog.cliDefaultValue ? nil : $0 }),
                     minWidth: Self.controlWidth, maxWidth: Self.controlWidth)
                .accessibilityLabel("Model")
        }
        if let levels = settings.selectedClaudeOption?.efforts, !levels.isEmpty {
            Self.field("Reasoning") {
                MacPopup(items: levels.map { .init(value: $0, label: HarnessSettingsModel.effortLabel($0)) },
                         selection: Binding(get: { settings.claudeRunEffort ?? "" }, set: { settings.claudeEffort = $0 }),
                         minWidth: Self.controlWidth, maxWidth: Self.controlWidth)
                    .accessibilityLabel("Reasoning")
            }
        }
    }

    @ViewBuilder
    private var codexControls: some View {
        let options = AgentControlsCodex.modelOptions(catalog: settings.codexCatalog, selected: settings.selectedCodexModel)
        Self.field("Model") {
            MacPopup(items: options.map { .init(value: $0.value, label: $0.label) },
                     selection: Binding(get: { settings.selectedCodexModel ?? "" }, set: { settings.codexModel = $0 }),
                     minWidth: Self.controlWidth, maxWidth: Self.controlWidth)
                .accessibilityLabel("Model")
        }
        if let efforts = settings.selectedCodexOption?.efforts, !efforts.isEmpty {
            Self.field("Reasoning") {
                MacPopup(items: efforts.map { .init(value: $0, label: HarnessSettingsModel.effortLabel($0)) },
                         selection: Binding(get: { settings.options(for: .codex).effort ?? "" },
                                            set: { settings.codexEffort = $0 }),
                         minWidth: Self.controlWidth, maxWidth: Self.controlWidth)
                    .accessibilityLabel("Reasoning")
            }
        }
        // Every speed the model lists (Fast, Ultrafast…), not one Fast switch.
        // WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
        if !model.speedTiers.isEmpty {
            Self.field("Speed") {
                HStack(spacing: 10) {
                    MacPopup(items: [.init(value: HarnessSettingsModel.standardSpeed, label: "Standard")]
                                + model.speedTiers.map { .init(value: $0.id, label: HarnessSettingsModel.tierName($0)) },
                             selection: Binding(get: { model.speed }, set: { model.setSpeed($0) }),
                             minWidth: 120, maxWidth: 120)
                        .accessibilityLabel("Speed")
                    if let description = model.speedTier?.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @MainActor
    private struct NativeModelControls: View {
        @ObservedObject var models: APIAndModelsViewModel
        @ObservedObject var harness: HarnessSettingsModel
        let onAddKey: () -> Void

        var body: some View {
            if let row = models.agentModelRow {
                HarnessControls.field("Model") {
                    ModelMenu(viewModel: models, feature: .agent, label: row.selectionLabel,
                              onAddKey: onAddKey, onSelected: {
                                  if harness.configuringNative { await harness.refresh() }
                              }, width: controlWidth)
                        .disabled(row.isChecking || harness.isChecking)
                    if row.isChecking { ProgressView().controlSize(.small) }
                }
                if let choice = row.provider {
                    HarnessControls.field("Provider") {
                        ProviderMenu(viewModel: models, feature: .agent, choice: choice, width: controlWidth)
                            .disabled(row.isChecking || harness.isChecking)
                    }
                }
                let settings = harness.settings
                let levels = settings.nativeEfforts
                if !levels.isEmpty {
                    HarnessControls.field("Reasoning") {
                        MacPopup<String>(items: [.init(value: "auto", label: "Auto")]
                                         + levels.map { .init(value: $0, label: HarnessSettingsModel.effortLabel($0)) },
                                         selection: Binding(get: { settings.nativeEffort ?? "auto" },
                                                            set: { settings.nativeEffort = $0 == "auto" ? nil : $0 }),
                                         minWidth: controlWidth, maxWidth: controlWidth, showsFeedback: true)
                            .disabled(row.isChecking || harness.isChecking)
                            .accessibilityLabel("Reasoning")
                    }
                }
                if settings.nativePriorityAvailable {
                    HarnessControls.field("Speed") {
                        MacPopup(items: [.init(value: false, label: "Auto"),
                                         .init(value: true, label: "Priority · Higher cost")],
                                 selection: Binding(get: { settings.nativePriority }, set: { settings.nativePriority = $0 }),
                                 minWidth: controlWidth, maxWidth: controlWidth, showsFeedback: true)
                            .disabled(row.isChecking || harness.isChecking)
                            .accessibilityLabel("Speed")
                    }
                }
                if let message = row.message {
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacSettingsTheme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(MacSettingsTheme.text2)
                .frame(width: Self.labelWidth, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: MacPopupMetrics.height)
    }
}
