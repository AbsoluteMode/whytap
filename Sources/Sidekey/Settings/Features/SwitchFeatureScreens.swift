import SwiftUI

/// The screens of the features that have a switch: the Agent, Meeting Notes
/// and Google search. Each is the template with its own settings; the switch
/// writes the same flag as the island and the older Other tab.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
@MainActor
struct SwitchFeatureScreen<Settings: View>: View {
    let feature: AppFeature
    let context: FeatureScreenContext
    @ViewBuilder var settings: Settings
    @StateObject private var model: FeatureSwitchModel

    init(feature: AppFeature, context: FeatureScreenContext, @ViewBuilder settings: () -> Settings) {
        self.feature = feature
        self.context = context
        self.settings = settings()
        _model = StateObject(wrappedValue: FeatureSwitchModel(
            feature: feature, isOn: FeatureCatalog.isOn(feature, snapshot: context.snapshot),
            environment: context.environment))
    }

    var body: some View {
        FeatureScreenView(feature: feature, context: context,
                          isOn: Binding(get: { model.isOn }, set: { model.turn($0) }),
                          busy: model.busy, problem: feature == .agent && context.snapshot.agentModelReady ? nil : model.problem,
                          videoShortcuts: Self.videoShortcuts(feature, context.environment.hotkeys.configuration)) {
            settings
        }
        // A flag flipped elsewhere (the island, a nudge) shows here too.
        .onChange(of: FeatureCatalog.isOn(feature, snapshot: context.snapshot)) { _, now in
            model.follow(now)
        }
    }

    static func videoShortcuts(_ feature: AppFeature, _ configuration: HotkeyConfiguration) -> [FeatureVideoShortcut] {
        switch feature {
        case .agent: return AgentOtherSection.videoShortcuts(configuration)
        case .googleSearch: return SettingsOtherView.googleSearchVideoShortcuts(configuration)
        case .meetings:
            return [FeatureVideoShortcut(label: "Record", contents: configuration.meetingRecordShortcut.contents)]
        case .drop, .layoutSwitch, .translateSubtitles, .screenshots, .history, .display, .todo, .calendar,
             .caseVault, .hover, .notify, .monitor: return []
        }
    }
}

/// A feature's switch on its screen: writes the same flag as the island and
/// Other. The Agent connects first and moves the switch only once it is on;
/// if it cannot, the card says why.
@MainActor
final class FeatureSwitchModel: ObservableObject {
    let feature: AppFeature
    private let environment: FeaturesEnvironment
    @Published private(set) var isOn: Bool
    @Published private(set) var busy = false
    @Published private(set) var problem: String?

    init(feature: AppFeature, isOn: Bool, environment: FeaturesEnvironment) {
        self.feature = feature
        self.isOn = isOn
        self.environment = environment
    }

    /// The flag changed elsewhere (the island, onboarding, a nudge). Once
    /// the feature is on, an earlier "why it did not turn on" is stale.
    func follow(_ now: Bool) {
        guard !busy else { return }
        isOn = now
        if now { problem = nil }
    }

    @discardableResult
    func turn(_ on: Bool) -> Task<Void, Never>? {
        problem = nil
        switch feature {
        case .agent:
            if !on { isOn = false }
            busy = true
            let environment = environment
            return Task {
                problem = await environment.setAgent(on)
                isOn = on && problem == nil
                busy = false
            }
        case .meetings:
            isOn = on
            environment.setMeetings(on)
        case .googleSearch:
            isOn = on
            environment.setGoogle(on)
        case .layoutSwitch:
            isOn = on
            environment.setSwitch(on)
        case .drop, .translateSubtitles, .screenshots, .history, .display, .todo, .calendar, .caseVault, .hover,
             .notify, .monitor:
            break
        }
        return nil
    }
}

@MainActor
struct AgentModelSection: View {
    @ObservedObject var model: AgentModelSettings
    var models: APIAndModelsViewModel
    var onAddKey: () -> Void
    @State private var checked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Whytap Agent")
            MacCard(needsSetup: !model.connected) {
                VStack(alignment: .leading, spacing: 0) {
                    AgentModelControls(model: model, models: models, onAddKey: onAddKey)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    let line = model.statusLine
                    MacRowSeparator()
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if model.isChecking { ProgressView().controlSize(.mini) }
                        Text(line.text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(line.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if let title = model.actionTitle {
                            MacButton(title: title) { Task { await model.useModel() } }
                                .fixedSize()
                                .disabled(model.isChecking)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                }
            }
        }
        .task {
            guard !checked else { return }
            checked = true
            await model.refresh()
        }
    }
}

/// Whytap Agent's model and action permissions.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
struct AgentFeatureSettings: View {
    @ObservedObject var settings: AgentSettingsStore
    var models: APIAndModelsViewModel?
    var onAddKey: () -> Void = {}

    /// Whether the Sources section and Add source… appear.
    static var showsSources: Bool { AgentSourcesGate.isEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let models {
                AgentModelSection(model: models.agentModel, models: models, onAddKey: onAddKey)
                    .padding(.bottom, 18)
            }
            MacGroupTitle(title: "Settings")
            MacCard {
                MacRow(title: AgentOtherSection.actionsTitle,
                       subtitle: settings.bypassMode ? AgentOtherSection.actionsBypassedSubtitle : AgentOtherSection.actionsSubtitle) {
                    MacSwitch(isOn: $settings.allowActions, label: AgentOtherSection.actionsTitle)
                }
                // Without actions there is nothing to bypass.
                // WHY: .project-docs/decisions/2026-12-13-agent-accept.md
                if settings.allowActions {
                    MacRowSeparator()
                    MacRow(title: AgentOtherSection.bypassTitle, subtitle: AgentOtherSection.bypassSubtitle, leading: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(MacSettingsTheme.orange)
                            .accessibilityLabel("Warning")
                    }, trailing: {
                        MacSwitch(isOn: $settings.bypassMode, label: AgentOtherSection.bypassTitle)
                    })
                }
            }
            // Gated off until the owner decides whether sources stay.
            // WHY: .project-docs/decisions/2026-11-27-agent-sources-gated.md
            if Self.showsSources {
                AgentSourcesSection(controller: SourcesController.shared)
                    .padding(.top, 18)
            }
        }
    }
}

/// Meeting Notes: notifications, writing preferences and saved notes.
@MainActor
struct MeetingsFeatureSettings: View {
    @ObservedObject var notifications: MeetingReadyNotifications
    let openNotes: () -> Void
    @State private var editingInstructions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Settings")
            MacCard {
                MacRow(title: "Tell me when a note is ready",
                       subtitle: "A notification by the island; clicking it opens the note. Its sound is in Notify.") {
                    MacSwitch(isOn: $notifications.enabled, label: "Tell me when a note is ready")
                }
                MacRowSeparator()
                MacRow(title: "Note instructions", subtitle: "Choose the focus and style of future notes.") {
                    MacButton(title: "Edit…") { editingInstructions = true }
                        .fixedSize()
                        .accessibilityLabel("Edit note instructions")
                }
                MacRowSeparator()
                MacRow(title: "Your notes", subtitle: "Every note and its transcript, kept on this Mac.") {
                    MacButton(title: "Open notes", action: openNotes).fixedSize()
                }
            }
        }
        .sheet(isPresented: $editingInstructions) {
            MeetingNoteInstructionsSheet()
        }
    }
}
