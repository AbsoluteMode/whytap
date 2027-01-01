import SwiftUI

/// The short path needs speech recognition alone. Advanced features keep
/// their own opt-in even when a shared language model is configured here.
struct OnboardingPathStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    let step: OnboardingStep

    var body: some View {
        if step == .usage {
            OnboardingTaskPage(title: "How will you use Whytap?",
                               detail: "You can add more features anytime in Settings.") {
                VStack(spacing: 4) {
                    OnboardingTaskRow(icon: "waveform", title: "Fast Drop only",
                                      detail: "Dictate straight into any text field.", height: 76) {
                        model.chooseFeatures(fastOnly: true)
                    }
                    Divider().padding(.horizontal, 14)
                    OnboardingTaskRow(icon: "sparkles", title: "Drop, Agent and Meeting Notes",
                                      detail: "Ask questions, summarize calls and edit text.", height: 76) {
                        model.chooseFeatures(fastOnly: false)
                    }
                }
            } actions: { EmptyView() }
        } else {
            OnboardingTaskPage(title: "Add a language model?",
                               detail: "Agent answers and meeting summaries need an LLM.") {
                VStack(spacing: 4) {
                    Label("Ask Whytap Agent about a project.", systemImage: "bubble.left.and.text.bubble.right")
                    Label("Get decisions and tasks from your calls.", systemImage: "doc.text")
                }
                .labelStyle(ModelUseLabel())
            } actions: {
                OnboardingActions {
                    OnboardingNavigationButton(title: "Connect now") { model.chooseLanguageModel(now: true) }
                } secondary: {
                    OnboardingTaskSecondary(title: "Set up later") { model.chooseLanguageModel(now: false) }
                }
            }
        }
    }

    private struct ModelUseLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 16) {
                configuration.icon.font(.system(size: 18, weight: .medium))
                    .foregroundStyle(OnboardingWireframeInk.roseColor)
                    .frame(width: 26)
                configuration.title.font(OnboardingTheme.sans(15)).foregroundStyle(OnboardingTheme.ink)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).frame(height: 58)
        }
    }
}

struct OnboardingSpeechChoice: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject var onDevice: OnDeviceSpeechModelController

    var body: some View {
        OnboardingTaskPage(title: "Speech recognition.",
                           detail: "Where should Whytap turn your voice into text?") {
            VStack(spacing: 4) {
                OnboardingTaskRow(icon: "key", title: "Use an API key",
                                  detail: "Connect a provider or your own server.", height: 76,
                                  action: model.chooseYourKey)
                Divider().padding(.horizontal, 14)
                OnboardingTaskRow(icon: "laptopcomputer", title: "On this Mac",
                                  detail: localDetail, height: 76, action: model.chooseOnThisMac)
            }
        } actions: {
            if case .failed(let reason) = model.outcome(.source) {
                OnboardingStageStatus(tone: .warning, text: reason)
            }
        }
    }

    private var localDetail: String {
        if let line = OnboardingModelProgressStrip.line(onDevice.status, timeLeft: onDevice.timeLeft),
           model.progress.source == .onThisMac { return line }
        return "Dictate offline with a local speech model."
    }
}
