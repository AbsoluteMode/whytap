import SwiftUI

/// The shared LLM card and Advanced use the same verified model picker and
/// the same per-feature settings, even when every route points at one model.
// WHY: docs/decisions/2026-12-24-llm-priority.md
@MainActor
struct LLMFeatureTable: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @ObservedObject private var settings: LLMFeatureSettings
    @ObservedObject private var catalogs: ModelCatalogStore
    let rows: [FeatureRow]
    let onAddKey: () -> Void

    init(viewModel: APIAndModelsViewModel, rows: [FeatureRow], onAddKey: @escaping () -> Void) {
        self.viewModel = viewModel
        self.settings = viewModel.llmSettings
        self.catalogs = viewModel.llmCatalogs
        self.rows = rows
        self.onAddKey = onAddKey
    }

    private let titleWidth: CGFloat = 92
    private let effortWidth: CGFloat = 112
    private let tierWidth: CGFloat = 54

    var body: some View {
        let routes = rows.compactMap { viewModel.currentRoute(for: $0.feature) }
        let hasEffort = routes.contains { !settings.efforts(for: $0, catalogs: catalogs).isEmpty }
        let hasTier = routes.contains { settings.isAvailable(for: $0) }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("Feature").frame(width: titleWidth, alignment: .leading)
                Text("Provider & model").frame(maxWidth: .infinity, alignment: .leading)
                if hasEffort { Text("Reasoning").frame(width: effortWidth, alignment: .leading) }
                if hasTier { Text("Priority").frame(width: tierWidth) }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(MacSettingsTheme.text2)
            ForEach(rows) { row in
                let route = viewModel.currentRoute(for: row.feature)
                HStack(spacing: 10) {
                    Text(row.feature == .dropSmartCleanup ? "Drop Smart" : row.feature.title)
                        .font(.system(size: 12))
                        .foregroundStyle(MacSettingsTheme.text)
                        .frame(width: titleWidth, alignment: .leading)
                    GeometryReader { proxy in
                        ModelMenu(viewModel: viewModel, feature: row.feature, label: row.selectionLabel,
                                  onAddKey: onAddKey, width: proxy.size.width)
                    }
                    .frame(height: MacPopupMetrics.height)
                    if hasEffort {
                        Group {
                            if let route { reasoning(row.feature, route) }
                            else { unavailable }
                        }.frame(width: effortWidth)
                    }
                    if hasTier {
                        Group {
                            if let route, settings.isAvailable(for: route) {
                                MacSwitch(isOn: Binding(
                                    get: { settings.isEnabled(for: row.feature, route: route) },
                                    set: { settings.setEnabled($0, for: row.feature, route: route) }),
                                    size: .compact, label: "Priority for \(row.feature.title), higher cost")
                                    .help("Request Priority for \(row.feature.title). This can cost more.")
                            } else { unavailable }
                        }.frame(width: tierWidth)
                    }
                }
                .disabled(row.isChecking)
                if let choice = row.provider {
                    HStack(spacing: 10) {
                        Text("Provider")
                            .font(.system(size: 11))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .frame(width: titleWidth, alignment: .trailing)
                        ProviderMenu(viewModel: viewModel, feature: row.feature, choice: choice, width: 150)
                            .disabled(row.isChecking)
                    }
                }
                if rows.count > 1, row.isChecking || row.message != nil {
                    Text(row.isChecking ? "Checking…" : (row.message ?? ""))
                        .foregroundStyle(row.isChecking ? MacSettingsTheme.text2 : MacSettingsTheme.orange)
                        .font(.system(size: 11.5))
                        .padding(.leading, titleWidth + 10)
                }
            }
            if hasTier {
                Text("Priority can cost more.")
                    .font(.system(size: 11))
                    .foregroundStyle(MacSettingsTheme.text2)
            }
        }
    }

    @ViewBuilder
    private func reasoning(_ feature: AIFeature, _ route: FeatureRoute) -> some View {
        let levels = settings.efforts(for: route, catalogs: catalogs)
        if levels.isEmpty {
            unavailable
        } else {
            MacPopup<String>(items: [.init(value: "auto", label: "Auto")]
                                + levels.map { .init(value: $0, label: AgentModelSettings.effortLabel($0)) },
                             selection: Binding(
                                get: { settings.effort(for: feature, route: route, catalogs: catalogs) ?? "auto" },
                                set: { settings.setEffort($0 == "auto" ? nil : $0, for: feature, route: route, catalogs: catalogs) }),
                             minWidth: effortWidth, maxWidth: effortWidth, showsFeedback: true)
                .accessibilityLabel("Reasoning for \(feature.title)")
        }
    }

    private var unavailable: some View {
        Text("—").foregroundStyle(MacSettingsTheme.text3).accessibilityLabel("Unavailable")
    }
}
