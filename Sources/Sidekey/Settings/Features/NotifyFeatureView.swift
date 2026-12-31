import SwiftUI

/// Settings -> Features -> Notify: what Notify does, its shortcut, the
/// sources with their switches and sounds, and Copy prompt, which hands a
/// coding agent everything it needs to connect a new source on this Mac.
// WHY: .project-docs/decisions/2026-11-24-hover-notify-monitor-screens.md
@MainActor
struct NotifyFeatureView: View {
    let context: FeatureScreenContext
    @ObservedObject private var supervisor: NotifyScriptSupervisor
    private var environment: FeaturesEnvironment { context.environment }

    init(context: FeatureScreenContext) {
        self.context = context
        self.supervisor = context.environment.notifySupervisor
    }

    static let about = "Receive cards from your chosen sources and keep the latest 500 events on this Mac. "
        + "Task updates appear beside the collapsed To Do widget. Other cards appear near the island."

    static let promptText = "Copy the prompt, paste it into your coding agent and say what you want to hear about. "
        + "It writes a small local script, and the source appears under Connected sources with its own switch and sound."

    var body: some View {
        FeatureScreenScaffold {
            FeatureScreenHeader(page: .feature(.notify), selection: context.selection)
            FeatureEdgeAccess(.feature(.notify), context: context)
            sources
            shortcutGroup
            promptCard
            SettingsSection(title: "How alerts work") {
                Text("Use the speaker to choose a sound or mute a source. Turning a source off keeps its setup and history.")
                    .font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
    }

    private var shortcutGroup: some View {
        MacCard {
            MacRow(title: "Notification history") {
                MacButton(title: "Open") { environment.openHoverPanel(.notifications) }
                    .accessibilityLabel("Notification history")
            }
        }
    }

    private var sources: some View {
        NotificationSourcesGroups(supervisor: supervisor,
                                  meetingNotifications: environment.meetingNotifications,
                                  taskNotifications: environment.taskNotifications,
                                  soundSettings: environment.notificationSounds,
                                  imageLoader: { NotifyLogoStore.image(named: $0) })
    }

    private var promptCard: some View {
        CodingAgentPromptCard(title: supervisor.sources.isEmpty ? "Add a source" : "Add another source",
                              text: Self.promptText,
                              prompt: CodingAgentPrompt.notify(root: environment.notifyRoot),
                              copy: environment.copyText)
    }
}
