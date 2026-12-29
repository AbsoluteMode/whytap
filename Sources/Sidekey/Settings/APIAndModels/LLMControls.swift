import SwiftUI

/// The LLM card edits the default. Only an expanded Advanced row passes
/// a feature, offering explicit overrides and a way back to inheritance.
// WHY: docs/decisions/2026-12-24-llm-priority.md
@MainActor
struct LLMControls: View {
    @ObservedObject var settings: LLMFeatureSettings
    @ObservedObject var catalogs: ModelCatalogStore
    let route: FeatureRoute
    var feature: AIFeature? = nil
    var usesSharedModel = true
    var allowsPriority = true

    private var levels: [String] { settings.efforts(for: route, catalogs: catalogs) }
    private var hasPriority: Bool { allowsPriority && settings.isAvailable(for: route) }
    private var name: String { feature?.title ?? "the shared LLM" }

    var body: some View {
        if let saved = settings.pendingEffort(for: feature, route: route, catalogs: catalogs) {
            field("Reasoning") { PendingReasoningLabel(level: saved) }
                .padding(.horizontal, feature == nil ? 14 : 0)
                .padding(.bottom, feature == nil ? 12 : 0)
        }
        if let feature {
            if !levels.isEmpty {
                field("Reasoning") { reasoning }
            }
            if hasPriority {
                field("Priority") {
                    priorityMenu(feature)
                    note
                }
            }
        } else if !levels.isEmpty || hasPriority {
            HStack(spacing: 12) {
                if !levels.isEmpty {
                    label("Reasoning")
                    reasoning
                }
                if hasPriority {
                    if levels.isEmpty {
                        label("Priority")
                    } else {
                        Spacer(minLength: 0)
                        Text("Priority")
                    }
                    MacSwitch(isOn: Binding(
                        get: { settings.isEnabled(for: nil, route: route) },
                        set: { settings.setEnabled($0, for: nil, route: route) }),
                        size: .compact, label: "Priority for the shared LLM, higher cost")
                        .help("Request Priority for features using the shared settings.")
                    note
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(MacSettingsTheme.text)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            label(title)
            content()
        }
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundStyle(MacSettingsTheme.text)
            .frame(width: 116, alignment: .leading)
    }

    private var note: some View {
        Text(feature == nil ? "Higher cost" : "On costs more").font(.system(size: 11)).foregroundStyle(MacSettingsTheme.text2)
    }

    private var reasoning: some View {
        let width: CGFloat = feature == nil ? 122 : 180
        var items: [MacPopup<String>.Item] = []
        if feature != nil && usesSharedModel {
            let common = settings.effort(for: nil, route: route, catalogs: catalogs)
            items.append(.init(value: "shared", label: "Shared · \(common.map(AgentModelSettings.effortLabel) ?? "Auto")"))
        }
        items.append(.init(value: "auto", label: "Auto"))
        items += levels.map { .init(value: $0, label: AgentModelSettings.effortLabel($0)) }
        return MacPopup(items: items, selection: Binding(
            get: {
                if let feature, usesSharedModel, !settings.overrides(.effort, for: feature, route: route) {
                    return "shared"
                }
                return settings.effort(for: feature, route: route, catalogs: catalogs) ?? "auto"
            },
            set: { value in
                if let feature, value == "shared" {
                    settings.inherit(.effort, for: feature, route: route)
                } else {
                    settings.setEffort(value == "auto" ? nil : value, for: feature, route: route, catalogs: catalogs)
                }
            }), minWidth: width, maxWidth: width, showsFeedback: true)
            .accessibilityLabel("Reasoning for \(name)")
    }

    private func priorityMenu(_ feature: AIFeature) -> some View {
        var items: [MacPopup<String>.Item] = []
        if usesSharedModel {
            let common = settings.isEnabled(for: nil, route: route)
            items.append(.init(value: "shared", label: common ? "Shared · On" : "Shared · Off"))
        }
        items += [.init(value: "on", label: "On"), .init(value: "off", label: "Off")]
        return MacPopup(items: items, selection: Binding(
            get: {
                if usesSharedModel, !settings.overrides(.tier, for: feature, route: route) { return "shared" }
                return settings.isEnabled(for: feature, route: route) ? "on" : "off"
            },
            set: { value in
                if value == "shared" {
                    settings.inherit(.tier, for: feature, route: route)
                } else {
                    settings.setEnabled(value == "on", for: feature, route: route)
                }
            }), minWidth: 180, maxWidth: 180, showsFeedback: true)
            .accessibilityLabel("Priority for \(name), higher cost")
    }
}

struct PendingReasoningLabel: View {
    let level: String

    var body: some View {
        Text("Auto · \(AgentModelSettings.effortLabel(level)) saved, waiting for model details")
            .font(.system(size: 11.5))
            .foregroundStyle(MacSettingsTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
