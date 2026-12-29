import SwiftUI

/// A small searchable set, with a direct route to each live tool. The Edge
/// light itself is highlighted by the native window while the chooser is key.
struct OnboardingToolsStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    let step: OnboardingStep
    @State private var query = ""
    @State private var title = ""
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder var body: some View {
        if step == .tools {
            tools
        } else {
            switch model.route?.tool {
            case .todo: todo
            case .history: history
            case .hotkeys: shortcuts
            case nil: tools
            }
        }
    }

    private var tools: some View {
        let matches = OnboardingTool.matching(query)
        let guidance = OnboardingFinishStage.guidance(for: model.edgePlacement.position)
            .replacingOccurrences(of: "\n", with: " ")
        return OnboardingTaskPage(title: "Find a tool in Edge.", detail: guidance) {
            VStack(spacing: 4) {
                OnboardingTaskField(label: "Search tools", icon: "magnifyingglass", text: $query) {
                    if let tool = matches.first { model.chooseTool(tool) }
                }
                if matches.isEmpty {
                    Text("Try To Do, History or Hotkeys.")
                        .font(OnboardingTheme.sans(13))
                        .foregroundStyle(OnboardingTheme.ink2)
                        .padding(.top, 20)
                } else {
                    ForEach(matches) { tool in
                        OnboardingTaskRow(icon: tool.icon, title: tool.title, height: 47) {
                            model.chooseTool(tool)
                        }
                        .accessibilityIdentifier("onboarding.tool." + tool.rawValue)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 206)
        } actions: {
            OnboardingTaskSecondary(title: "Skip", action: model.finish)
        }
    }

    private var todo: some View {
        let valid = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let saved = model.savedTask != nil
        return OnboardingTaskPage(title: saved ? (model.wasNewTask ? "Added to To Do." : "Already in To Do.") : "Add a task.",
                                  detail: saved ? nil : "Type a task and press Return to save it in To Do.") {
            if let task = model.savedTask {
                OnboardingTaskCard {
                    Text(task).lineLimit(3).help(task)
                    launch(.todo)
                }
            } else {
                VStack(spacing: 10) {
                    OnboardingTaskField(label: "Invite the team", icon: "checklist", text: $title) {
                        model.saveTask(title)
                    }
                    if let error = model.taskError {
                        Text(error).font(OnboardingTheme.sans(12)).foregroundStyle(OnboardingTheme.orange)
                        launch(.todo)
                    }
                }
            }
        } actions: {
            if saved {
                finish
            } else {
                HStack(spacing: 8) {
                    OnboardingWirePill("Add task", isDefault: valid, interactive: valid) { model.saveTask(title) }
                        .opacity(valid ? 1 : 0.4)
                    OnboardingTaskSecondary(title: "Choose another tool", action: model.back)
                }
            }
        }
    }

    private var history: some View {
        let pasted = model.historyInserted
        return OnboardingTaskPage(title: pasted ? "It’s back in your message." : "Use a previous copy.",
                                  detail: "Practice with a sample. Your clipboard stays untouched.") {
            OnboardingTaskCard {
                OnboardingSample(label: pasted ? "Message" : "Copied earlier",
                                 icon: pasted ? "text.cursor" : "doc.on.clipboard",
                                 text: "Let’s test the new layout on Friday.")
                if pasted { launch(.history) }
            }
            .animation(reduceMotion ? nil : OnboardingMotion.inkSettle, value: pasted)
        } actions: {
            if pasted {
                finish
            } else {
                OnboardingWirePill("Paste sample", isDefault: true, action: model.pasteExample)
            }
        }
    }

    private var shortcuts: some View {
        let keys = model.hotkeys.configuration
        return OnboardingTaskPage(title: "Your shortcuts.", detail: "Use these in your other apps.") {
            OnboardingTaskCard {
                shortcut(keys.normalizedDropGesture == .hold ? "Hold to dictate" : "Toggle dictation", keys.dropVoiceShortcut)
                Divider()
                shortcut("Meeting Notes", keys.meetingRecordShortcut)
                launch(.hotkeys)
            }
        } actions: { finish }
    }

    private func shortcut(_ label: String, _ shortcut: HotkeyShortcut) -> some View {
        HStack {
            Text(label)
            Spacer()
            HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .regular)
        }
    }

    private func launch(_ tool: OnboardingTool) -> some View {
        OnboardingWireLink(title: "Open " + tool.title, arrow: "arrow.up.right") {
            model.taskActions?.openTool(tool)
        }
    }

    private var finish: some View {
        HStack(spacing: 12) {
            OnboardingWirePill("Finish", disc: .finish, isDefault: true, action: model.finish)
            OnboardingWireLink(title: "Overview", arrow: "arrow.up.right") {
                openURL(OnboardingFinishStage.site)
            }.help("whytap.ai")
        }
    }
}

private struct OnboardingTaskField: View {
    let label: String
    let icon: String
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(OnboardingWireframeInk.roseColor)
                .accessibilityHidden(true)
            TextField(label, text: $text, prompt: Text(label).foregroundColor(OnboardingTheme.muted))
                .textFieldStyle(.plain)
                .foregroundStyle(OnboardingTheme.ink)
                .onSubmit(submit)
                .focused($focused)
                .accessibilityLabel(icon == "checklist" ? "Task title" : label)
        }
        .font(OnboardingTheme.sans(15))
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(hover ? OnboardingTheme.surface2 : OnboardingTheme.surface, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(focused ? OnboardingWireframeInk.roseColor
                                                              : OnboardingTheme.borderStrong, lineWidth: 1.25))
        .contentShape(Capsule(style: .circular))
        .onHover { hover = $0 }
        .onTapGesture { focused = true }
        .onAppear { focused = true }
    }
}
