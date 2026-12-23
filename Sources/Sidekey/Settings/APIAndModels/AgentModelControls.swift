import SwiftUI

/// The same direct API model controls on both Agent setup screens.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
struct AgentModelControls: View {
    private static let labelWidth: CGFloat = 72
    private static let controlWidth: CGFloat = 220

    @ObservedObject var model: AgentModelSettings
    @ObservedObject var models: APIAndModelsViewModel
    let onAddKey: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let row = models.agentModelRow {
                Self.field("Model") {
                    ModelMenu(viewModel: models, feature: .agent, label: model.menuLabel(for: row),
                              onAddKey: onAddKey, onSelected: { await model.useModel() }, width: Self.controlWidth)
                        .disabled(row.isChecking || model.isChecking)
                    if row.isChecking { ProgressView().controlSize(.small) }
                }
                if let choice = row.provider {
                    Self.field("Provider") {
                        ProviderMenu(viewModel: models, feature: .agent, choice: choice, width: Self.controlWidth)
                            .disabled(row.isChecking || model.isChecking)
                    }
                }
                let settings = model.settings
                let levels = settings.nativeEfforts
                if !levels.isEmpty {
                    Self.field("Reasoning") {
                        MacPopup<String>(items: [.init(value: "auto", label: "Auto")]
                                         + levels.map { .init(value: $0, label: AgentModelSettings.effortLabel($0)) },
                                         selection: Binding(get: { settings.nativeEffort ?? "auto" },
                                                            set: { settings.nativeEffort = $0 == "auto" ? nil : $0 }),
                                         minWidth: Self.controlWidth, maxWidth: Self.controlWidth, showsFeedback: true)
                            .disabled(row.isChecking || model.isChecking)
                            .accessibilityLabel("Reasoning")
                    }
                }
                if settings.nativePriorityAvailable {
                    Self.field("Speed") {
                        MacPopup(items: [.init(value: false, label: "Auto"),
                                         .init(value: true, label: "Priority · Higher cost")],
                                 selection: Binding(get: { settings.nativePriority }, set: { settings.nativePriority = $0 }),
                                 minWidth: Self.controlWidth, maxWidth: Self.controlWidth, showsFeedback: true)
                            .disabled(row.isChecking || model.isChecking)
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
