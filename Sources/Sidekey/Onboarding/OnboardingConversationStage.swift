import SwiftUI

/// A fixed Continue position lets the reader move at their own pace.
/// Setup and opening a real feature are always separate, explicit actions.
struct OnboardingTourPage<Demo: View, Secondary: View>: View {
    @ObservedObject var model: OnboardingJourneyModel
    let title: String
    let detail: String
    var finish = false
    var busy = false
    var usesReturn = true
    @ViewBuilder var demo: Demo
    @ViewBuilder var secondary: Secondary

    var body: some View {
        VStack(spacing: 0) {
            OnboardingWireTitle(title: title, lede: detail)
            demo.frame(maxWidth: .infinity, maxHeight: .infinity)
            OnboardingWirePill(finish ? "Finish" : "Continue", disc: finish ? .finish : .arrow,
                               isDefault: usesReturn && !busy, interactive: !busy,
                               action: finish ? model.finish : model.next)
                .opacity(busy ? 0.4 : 1)
                .accessibilityIdentifier(finish ? "onboarding.finish" : "onboarding.continue")
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) { secondary }
        }
        .padding(.horizontal, 38)
        .padding(.bottom, 32)
    }
}

struct OnboardingConversationStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingNotes = false
    @State private var selectedManually = false
    @State private var question = OnboardingExample.Question.next
    @State private var answer = ""
    @State private var replay = 0

    private var still: Bool { reduceMotion || OnboardingFinaleMotion.settlesAtOnce }
    private var meeting: Bool { step == .meetingSample }

    var body: some View {
        OnboardingTourPage(model: model,
                           title: meeting ? "Turn calls into notes." : "Get help during a call.",
                           detail: meeting ? "Whytap picks out decisions and tasks after a call."
                                           : "Ask the agent for a recap or a follow-up question.") {
            VStack(spacing: 6) {
                if meeting { meetingDemo } else { agentDemo }
                if let error = model.taskError {
                    Text(error).font(OnboardingTheme.sans(12)).foregroundStyle(OnboardingTheme.orange)
                }
            }
            .padding(.horizontal, 6)
        } secondary: {
            if meeting && model.meetingsReady {
                OnboardingWireLink(title: "Open Notes", arrow: "arrow.up.right") { model.openSettings(.notes, nil) }
            } else if !meeting && model.agentReady {
                OnboardingWireLink(title: "Ask agent", arrow: "arrow.up.right", action: model.openAgent)
            } else {
                OnboardingWireLink(title: "Set up", arrow: "chevron.right") {
                    model.beginSetup(meeting ? .notes : .call)
                }
                .accessibilityLabel(meeting ? "Set up Meeting Notes" : "Set up the agent")
            }
        }
    }

    private var meetingDemo: some View {
        OnboardingTaskCard {
            HStack(spacing: 7) {
                sampleCall
                Spacer()
                Picker("Sample meeting view", selection: Binding(
                    get: { showingNotes },
                    set: { value in
                        selectedManually = true
                        showingNotes = value
                    })) {
                    Text("Transcript").tag(false)
                    Text("Notes").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 182)
                .accessibilityIdentifier("onboarding.notes.view")
            }
            Divider()
            Group {
                if showingNotes {
                    VStack(alignment: .leading, spacing: 14) {
                        row("Decision", icon: "checkmark.circle", text: OnboardingExample.decision)
                        row("Action item", icon: "checklist", text: "Maya will invite the team.")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        row("You", icon: "person", text: OnboardingExample.message)
                        row("Maya", icon: "person", text: OnboardingExample.reply)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .id(showingNotes)
            .transition(still ? .identity : .opacity)
        }
        .animation(still ? nil : OnboardingMotion.crossDissolve, value: showingNotes)
        .task(id: still) {
            // Reveal once. A user selection always wins, even mid-animation.
            guard !selectedManually, !showingNotes else { return }
            if !still {
                do { try await Task.sleep(for: .milliseconds(3100)) } catch { return }
            }
            guard !Task.isCancelled, !selectedManually, model.step == step else { return }
            showingNotes = true
        }
    }

    private var sampleCall: some View {
        Label("Sample call", systemImage: "waveform")
            .font(OnboardingTheme.sans(12.5, weight: .medium))
            .foregroundStyle(OnboardingTheme.ink2)
    }

    private func row(_ name: String, icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .frame(width: 18, height: 18)
                .foregroundStyle(OnboardingWireframeInk.roseColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(OnboardingTheme.sans(12, weight: .semibold))
                    .foregroundStyle(OnboardingTheme.ink2)
                Text(text)
                    .font(OnboardingTheme.sans(15, weight: .medium))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var agentDemo: some View {
        OnboardingTaskCard {
            HStack {
                sampleCall
                Spacer()
                Text("Maya").font(OnboardingTheme.sans(12.5)).foregroundStyle(OnboardingTheme.muted)
            }
            Text("“\(OnboardingExample.reply)”")
                .font(OnboardingTheme.sans(15, weight: .medium))
            HStack(spacing: 6) {
                ForEach(OnboardingExample.Question.allCases) { option in
                    OnboardingPromptButton(title: option.rawValue, selected: question == option) {
                        question = option
                        replay += 1
                    }
                }
            }
            Divider()
            row("Whytap", icon: "sparkles", text: answer.isEmpty ? "…" : answer)
                .frame(height: 60, alignment: .topLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Whytap. " + question.answer)
        }
        .task(id: replay) {
            let text = question.answer
            if still { answer = text; return }
            answer = ""
            let words = text.split(separator: " ")
            for word in words {
                do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
                guard !Task.isCancelled, model.step == step else { return }
                if still { answer = text; return }
                answer += (answer.isEmpty ? "" : " ") + word
            }
        }
    }
}

private struct OnboardingPromptButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @FocusState private var focused: Bool
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(OnboardingTheme.sans(12.5, weight: .medium))
                .foregroundColor(selected ? OnboardingWireframeInk.roseColor : OnboardingTheme.ink)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule(style: .circular).fill((selected ? OnboardingWireframeInk.roseColor : Color.white)
                    .opacity(enabled && hover ? 0.2 : selected ? 0.11 : 0.06)))
                .overlay(Capsule(style: .circular).strokeBorder(focused ? OnboardingTheme.accent :
                    selected ? OnboardingWireframeInk.roseColor.opacity(0.6) : OnboardingTheme.muted.opacity(0.65),
                    lineWidth: focused ? 2 : 1))
                .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .focusEffectDisabled()
        .focused($focused)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
