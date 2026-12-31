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
                AgentModelControls(model: model, models: models, onAddKey: onAddKey)
            }
        }
        .task {
            guard !checked else { return }
            checked = true
            await model.refresh()
        }
    }
}

@MainActor
private struct LumiSettingsRow: View {
    @ObservedObject private var lumi = LumiController.shared

    var body: some View {
        MacRow(title: "Lumi",
               subtitle: "Chat from Edge using your Agent model. Lumi only replies when you ask.") {
            LumiOrb().frame(width: 22, height: 22)
        } trailing: {
            MacSwitch(isOn: Binding(get: { lumi.enabled }, set: { lumi.setEnabled($0) }),
                      size: .compact, label: "Lumi")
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
    var showModel = true

    /// Settings, plugin and native Agent use the same connector availability.
    static var showsSources: Bool { AgentSourcesGate.isEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showModel, let models {
                AgentModelSection(model: models.agentModel, models: models, onAddKey: onAddKey)
                    .id(AIFeature.agent)
                    .padding(.bottom, 18)
            }
            MacGroupTitle(title: "Settings")
            MacCard {
                LumiSettingsRow()
                MacRowSeparator()
                let hint = settings.bypassMode ? AgentOtherSection.actionsBypassedSubtitle : AgentOtherSection.actionsSubtitle
                MacRow(title: AgentOtherSection.actionsTitle, subtitle: hint) {
                    MacSwitch(isOn: $settings.allowActions, label: AgentOtherSection.actionsTitle)
                }
                AgentComputerUseRow(settings: settings, provider: .shared, models: models, onAddKey: onAddKey)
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
            // WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
            if Self.showsSources {
                AgentSourcesSection(controller: SourcesController.shared, allowActions: settings.allowActions)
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
            MacGroupTitle(title: "After a call")
            MacCard {
                MacRow(title: "Tell me when a note is ready",
                       subtitle: "Click the notification to open your notes.") {
                    MacSwitch(isOn: $notifications.enabled, size: .compact, label: "Tell me when a note is ready")
                }
                MacRowSeparator()
                MacRow(title: "Note instructions", subtitle: "Choose the focus and style of future notes.") {
                    MacButton(title: "Edit…") { editingInstructions = true }
                        .fixedSize()
                        .accessibilityLabel("Edit note instructions")
                }
                MacRowSeparator()
                MacRow(title: "Past meetings", subtitle: "Notes and transcripts on this Mac.") {
                    MacButton(title: "Open notes", action: openNotes).fixedSize()
                }
            }
        }
        .sheet(isPresented: $editingInstructions) {
            MeetingNoteInstructionsSheet()
        }
    }
}
