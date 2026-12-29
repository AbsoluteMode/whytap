import SwiftUI

/// Task pages share the window, navigation, type, and action hierarchy of
/// Try Drop. The app never starts a meeting or sends a prompt for the sample.
struct OnboardingTaskPage<Content: View, Actions: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            OnboardingWireTitle(title: title, lede: detail)
            Spacer(minLength: 8)
            content
            Spacer(minLength: 8)
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 44)
        .padding(.bottom, 32)
    }
}

struct OnboardingTaskCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .font(OnboardingTheme.sans(15))
            .foregroundStyle(OnboardingTheme.ink)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(OnboardingTheme.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(OnboardingTheme.borderStrong))
    }
}

/// The whole line is a button, including the icon, label and disclosure mark.
struct OnboardingTaskRow: View {
    let icon: String
    let title: String
    var detail: String?
    var height: CGFloat = 58
    let action: () -> Void
    @FocusState private var focused: Bool
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(OnboardingWireframeInk.roseColor)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(OnboardingTheme.sans(15, weight: .semibold))
                        .foregroundStyle(OnboardingTheme.ink)
                    if let detail {
                        Text(detail)
                            .font(OnboardingTheme.sans(12.5))
                            .foregroundStyle(OnboardingTheme.ink2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hover ? OnboardingTheme.ink : OnboardingTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(OnboardingRowFeedback(hover: hover, focused: focused))
        .focusEffectDisabled()
        .focused($focused)
        .onHover { hover = $0 }
    }

    private struct OnboardingRowFeedback: ButtonStyle {
        let hover: Bool
        let focused: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let opacity = configuration.isPressed ? 0.14 : hover ? 0.075 : 0
            configuration.label
                .background(shape.fill(Color.white.opacity(enabled ? opacity : 0)))
                .overlay(shape.strokeBorder(enabled && focused ? OnboardingWireframeInk.roseColor : .clear, lineWidth: 1.5))
                .opacity(enabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : OnboardingMotion.pressIn, value: opacity)
        }
    }
}

struct OnboardingSample: View {
    let label: String
    let icon: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(label, systemImage: icon)
                .font(OnboardingTheme.sans(12, weight: .medium))
                .foregroundStyle(OnboardingWireframeInk.roseColor)
            Text(text)
                .font(OnboardingTheme.sans(16, weight: .medium))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct OnboardingTaskSecondary: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(OnboardingTheme.sans(13, weight: .medium))
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
    }
}

struct OnboardingTaskStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var revealed: Bool { model.route?.sampleShown == true }

    @ViewBuilder var body: some View {
        switch step {
        case .welcome: welcome
        case .meetingSample, .callSample: example(meeting: step == .meetingSample)
        case .meetingOutput: meetingOutput
        case .meetingReady: meetingReady
        case .callContext: callContext
        case .callQuestion: callQuestion
        default: EmptyView()
        }
    }

    private var welcome: some View {
        VStack(spacing: 26) {
            OnboardingWireTitle(title: "What would you like to do first?")
            VStack(spacing: 0) {
                ForEach(OnboardingGoal.allCases) { goal in
                    if goal != .dictate { Divider().padding(.horizontal, 48) }
                    OnboardingTaskRow(icon: goal.icon, title: goal.title) {
                        model.chooseGoal(goal)
                    }
                    .accessibilityIdentifier("onboarding.goal." + goal.rawValue)
                }
            }
            .padding(.horizontal, 46)
            Spacer(minLength: 0)
        }
        .padding(.top, 9)
        .frame(maxWidth: .infinity)
    }

    private func example(meeting: Bool) -> some View {
        let title = meeting ? (revealed ? "Here’s what matters." : "Leave the notes to Whytap.")
                            : (revealed ? "A reply you can use." : "Find the words on a call.")
        let detail = revealed ? (meeting ? "Sample notes · Design review" : "Sample answer · Only you see this.")
                              : (meeting ? "Sample call · No audio is recorded." : "Sample question · No audio is recorded.")
        return OnboardingTaskPage(title: title, detail: detail) {
            OnboardingTaskCard {
                if meeting && revealed {
                    OnboardingSample(label: "Decision", icon: "checkmark.circle", text: "Test the new layout on Friday.")
                    Divider()
                    OnboardingSample(label: "Task", icon: "checklist", text: "Invite the team.")
                } else if meeting {
                    OnboardingSample(label: "Design review", icon: "waveform",
                                     text: "“Let’s test the new layout on Friday. I’ll invite the team.”")
                } else if revealed {
                    OnboardingSample(label: "Whytap", icon: "bubble.left",
                                     text: "“Which version should we test, and who should join?”")
                } else {
                    OnboardingSample(label: "You type", icon: "keyboard",
                                     text: "They asked, “Can we test the new layout on Friday?” What should I ask next?")
                }
            }
            .id(revealed)
            .transition(.opacity)
        } actions: {
            if revealed {
                HStack(spacing: 10) {
                    OnboardingWirePill(setupLabel, isDefault: true, action: model.next)
                    OnboardingTaskSecondary(title: "Not now", action: model.deferSetup)
                }
            } else {
                OnboardingWirePill(meeting ? "Take notes" : "Ask Whytap", isDefault: true) {
                    withAnimation(reduceMotion ? nil : OnboardingMotion.crossDissolve) {
                        model.revealExample()
                    }
                }
            }
        }
    }

    private var setupLabel: String {
        switch model.nextStep {
        case .meetingModels, .meetingOutput: return "Set up Meeting Notes"
        case .agentSetup: return "Set up Ask Whytap"
        default: return "Continue"
        }
    }

    private var meetingOutput: some View {
        OnboardingTaskPage(title: "What should you keep?", detail: "Choose what you want after a call.") {
            VStack(spacing: 4) {
                OnboardingTaskRow(icon: "doc.text", title: "Notes and transcript",
                                  detail: "Keep the conversation, decisions and tasks.", height: 72) {
                    model.chooseMeetingOutput(transcriptOnly: false)
                }
                if model.models.currentRoute(for: .meetingNotes) == nil {
                    Divider().padding(.horizontal, 14)
                    OnboardingTaskRow(icon: "waveform", title: "Transcript only",
                                      detail: "Add a text model later to make notes.", height: 72) {
                        model.chooseMeetingOutput(transcriptOnly: true)
                    }
                }
            }
        } actions: {
            OnboardingTaskSecondary(title: "Set up later", action: model.deferSetup)
        }
    }

    private var meetingReady: some View {
        let enabled = model.taskActions?.meetingsEnabled() == true
        let ready = model.meetingModelsReady(transcriptOnly: model.transcriptOnly)
        let title = !ready ? "Review models" : enabled ? "Continue" : "Enable Meeting Notes"
        return OnboardingTaskPage(title: "Ready for your next call.",
                                  detail: "When Whytap detects a call, choose Take notes to record or Skip to pass.") {
            OnboardingTaskCard {
                OnboardingSample(label: "After the call", icon: "doc.text",
                                 text: model.transcriptOnly ? "Open Notes and select Transcribe to read the conversation."
                                    : "Open Notes for the summary, decisions and tasks.")
                Text("Recording uses your microphone and Mac audio.")
                    .font(OnboardingTheme.sans(12.5))
                    .foregroundStyle(OnboardingTheme.ink2)
            }
        } actions: {
            HStack(spacing: 10) {
                OnboardingWirePill(title, isDefault: true, action: model.confirmMeetingSetup)
                if !enabled { OnboardingTaskSecondary(title: "Not now", action: model.deferSetup) }
            }
        }
    }

    private var callContext: some View {
        OnboardingTaskPage(title: "What should Whytap read?", detail: "You decide when to ask for help.") {
            VStack(spacing: 4) {
                OnboardingTaskRow(icon: "keyboard", title: "I’ll type the question",
                                  detail: "No call audio needed.", height: 72) {
                    model.chooseCallContext(subtitles: false)
                }
                Divider().padding(.horizontal, 14)
                if model.models.agentModel.settings.allowActions {
                    OnboardingTaskRow(icon: "captions.bubble", title: "Use live subtitles",
                                      detail: "Start subtitles and ask about recent lines.", height: 72) {
                        model.chooseCallContext(subtitles: true)
                    }
                } else {
                    OnboardingTaskRow(icon: "captions.bubble", title: "Review agent settings",
                                      detail: "Reading subtitles needs agent actions.", height: 72) {
                        model.openSettings(.agentMode, nil)
                    }
                }
            }
        } actions: {
            OnboardingTaskSecondary(title: "Set up later", action: model.deferSetup)
        }
    }

    private var callQuestion: some View {
        let subtitles = model.route?.subtitles == true
        let shortcut = model.hotkeys.configuration.agentTextShortcut
        return OnboardingTaskPage(title: "Ask when you need help.",
                                  detail: subtitles ? "Start Subtitles, then use your shortcut to ask." : "Use your shortcut and type a question.") {
            VStack(spacing: 20) {
                HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .regular)
                OnboardingTaskCard {
                    OnboardingSample(label: "Try asking", icon: "bubble.left", text: subtitles
                        ? "Read the latest subtitles and suggest one question I could ask."
                        : "They want to test on Friday. What should I clarify?")
                }
            }
        } actions: {
            HStack(spacing: 8) {
                OnboardingWirePill("Continue", isDefault: true, action: model.next)
                if subtitles {
                    OnboardingWireLink(title: "Open Subtitles", arrow: "arrow.up.right") {
                        model.taskActions?.openSubtitles()
                    }
                }
            }
        }
    }
}
