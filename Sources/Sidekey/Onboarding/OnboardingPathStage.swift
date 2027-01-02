import SwiftUI

/// A choice takes effect in one click. Neither path activates the Agent
/// or starts recording a meeting.
struct OnboardingPathStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    let step: OnboardingStep

    var body: some View {
        if step == .usage {
            OnboardingTaskPage(title: "How will you use Whytap?") {
                HStack(spacing: 0) {
                    PathButton(fast: true) { model.chooseFeatures(fastOnly: true) }
                    PathButton(fast: false) { model.chooseFeatures(fastOnly: false) }
                }
            } actions: { EmptyView() }
        } else {
            OnboardingTaskPage(title: "Add a language model?") {
                VStack(spacing: 18) {
                    OnboardingConversationArt(meeting: true)
                    Text("Agent answers and meeting summaries need an LLM.\nYou can still dictate and transcribe calls without one.")
                        .font(OnboardingTheme.sans(15))
                        .foregroundStyle(OnboardingTheme.ink2)
                        .multilineTextAlignment(.center)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } actions: {
                OnboardingActions {
                    OnboardingNavigationButton(title: "Connect now") { model.chooseLanguageModel(now: true) }
                } secondary: {
                    OnboardingTaskSecondary(title: "Set up later") { model.chooseLanguageModel(now: false) }
                }
            }
        }
    }

    private struct PathButton: View {
        let fast: Bool
        let action: () -> Void
        @State private var motion = OnboardingAccessMotion()
        @State private var hover = false
        @FocusState private var focused: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            Button(action: action) {
                VStack(spacing: 5) {
                    ZStack {
                        if fast {
                            OnboardingAccessFigure(kind: .microphone, state: .rest, motion: motion)
                        } else {
                            OnboardingConversationArt(meeting: false)
                                .scaleEffect(0.76)
                        }
                    }
                    .frame(width: 206, height: 130)
                    .scaleEffect(enabled && (hover || focused) && !reduceMotion ? 1.09 : 1)
                    .animation(reduceMotion ? nil : OnboardingMotion.stepGlide, value: hover || focused)
                    Text(fast ? "Fast Drop only" : "Drop, Agent & Meeting Notes")
                        .font(OnboardingTheme.sans(14.5, weight: .medium))
                        .foregroundStyle(OnboardingTheme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.92)
                    Text(fast ? "Dictate straight into\nany text field." : "Dictate, ask questions\nand summarize calls.")
                        .font(OnboardingTheme.sans(12.5))
                        .foregroundStyle(OnboardingTheme.muted)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 230)
                .contentShape(Rectangle())
            }
            .buttonStyle(OnboardingTaskRow.OnboardingRowFeedback(hover: hover, focused: focused))
            .focusEffectDisabled()
            .focused($focused)
            .onHover { hover = $0 }
        }
    }
}
