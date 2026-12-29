import SwiftUI

/// A fixed Continue position lets the reader move at their own pace.
/// Optional setup stays inside the tour.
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
            Group {
                if finish {
                    OnboardingWirePill("Finish", disc: .finish, isDefault: usesReturn && !busy,
                                       interactive: !busy, action: model.finish)
                        .opacity(busy ? 0.4 : 1)
                } else {
                    OnboardingContinueButton(isDefault: usesReturn && !busy, action: model.next)
                        .disabled(busy)
                }
            }
            .accessibilityIdentifier(finish ? "onboarding.finish" : "onboarding.continue")
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) { secondary }
        }
        .padding(.horizontal, 38)
        .padding(.bottom, 32)
    }
}

/// Local to one window. No recorder, agent controller or route to another
/// window is available to either lesson. A real Edge action cannot fire here.
// WHY: docs/decisions/2026-12-29-first-task-onboarding.md
@MainActor
final class OnboardingCallPractice: ObservableObject {
    enum Meeting { case detected, manual, recording, notes }
    enum Agent { case shortcut, draft, answer }
    enum Shortcut { case record, ask }

    @Published private(set) var meeting: Meeting = .detected
    @Published private(set) var agent: Agent = .shortcut
    let readout = EdgeMeetingControlState()

    init() {
        readout.stop = { [weak self] in
            guard let self, self.meeting == .recording else { return }
            self.readout.enabled = false
            self.meeting = .notes
        }
    }

    /// A real meeting always keeps its Stop shortcut, including during startup.
    @discardableResult
    func handle(_ shortcut: Shortcut, on page: OnboardingStep, recording: Bool) -> Bool {
        switch (shortcut, page) {
        case (.ask, .callSample):
            agent = agent == .draft ? .shortcut : .draft
        case (.record, .meetingSample) where !recording:
            if meeting == .recording { readout.stop() }
            else { start() }
        default: return false
        }
        return true
    }

    func choose(_ action: MeetingNudgeAction) {
        guard meeting == .detected else { return }
        switch action {
        case .takeNotes: start()
        case .skip: meeting = .manual
        case .reconnect, .timedOut: break
        }
    }

    func start() {
        guard meeting != .recording else { return }
        readout.elapsed = "00:00"
        readout.hovered = false
        readout.enabled = true
        meeting = .recording
    }

    func compose() {
        if agent == .shortcut { agent = .draft }
    }

    func send() {
        if agent == .draft { agent = .answer }
    }

    /// Leaving a page cancels its example, so returning never resumes a timer.
    func reset(_ page: OnboardingStep) {
        switch page {
        case .meetingSample:
            readout.enabled = false
            meeting = .detected
        case .callSample:
            agent = .shortcut
        default: break
        }
    }
}

struct OnboardingConversationStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject private var practice: OnboardingCallPractice
    @ObservedObject private var hotkeys: HotkeyPreferences
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var still: Bool { reduceMotion || OnboardingFinaleMotion.settlesAtOnce }
    private var meeting: Bool { step == .meetingSample }
    private var canSetUp: Bool { meeting ? !model.meetingsReady : !model.agentReady }

    init(model: OnboardingJourneyModel, step: OnboardingStep) {
        self.model = model
        self.step = step
        practice = model.callPractice
        hotkeys = model.hotkeys
    }

    private var instruction: String {
        if meeting {
            switch practice.meeting {
            case .detected: return "Click Take notes when Whytap detects a call."
            case .manual: return "If you skip the prompt, you can still use this shortcut."
            case .recording: return "Click the red square to stop and see your notes."
            case .notes: return "After the call, find the summary and tasks in Meeting Notes."
            }
        }
        switch practice.agent {
        case .shortcut: return "Tap \(hotkeys.configuration.agentTextShortcut.title) to open the agent. Try it below."
        case .draft: return "Press Return to ask the sample question."
        case .answer: return "Your answer appears in Edge while the call continues."
        }
    }

    var body: some View {
        OnboardingTourPage(model: model,
                           title: meeting ? "Take meeting notes." : "Get help during a call.",
                           detail: instruction, usesReturn: meeting || practice.agent != .draft) {
            Group {
                if meeting { meetingDemo } else { agentDemo }
            }
            .frame(width: 432, height: 198)
            .animation(still ? nil : OnboardingMotion.crossDissolve, value: practice.meeting)
            .animation(still ? nil : OnboardingMotion.crossDissolve, value: practice.agent)
        } secondary: {
            if canSetUp {
                OnboardingWireLink(title: "Set up", arrow: "chevron.right") {
                    model.beginSetup(meeting ? .notes : .call)
                }
                .accessibilityLabel(meeting ? "Set up Meeting Notes" : "Set up the agent")
            }
        }
        .onDisappear { practice.reset(step) }
    }

    @ViewBuilder private var meetingDemo: some View {
        switch practice.meeting {
        case .detected, .manual:
            VStack(spacing: 15) {
                HStack(spacing: 8) {
                    OnboardingCaller(name: "You", symbol: "Y", tint: .init(red: 0.55, green: 0.63, blue: 1))
                    OnboardingCaller(name: "Maya", symbol: "M", tint: OnboardingWireframeInk.roseColor,
                                     speaking: true, still: still)
                }
                Group {
                    if practice.meeting == .detected {
                        EdgeMeetingPrompt(side: model.edgePlacement.position, deadline: nil, reduced: still) { action in
                            guard model.step == .meetingSample else { return }
                            practice.choose(action)
                        }
                    } else {
                        exampleKey("Start sample", shortcut: hotkeys.configuration.meetingRecordShortcut,
                                   action: practice.start)
                    }
                }
                .frame(height: EdgeMeetingRibbon.detected.size.height)
            }
        case .recording:
            VStack(spacing: 15) {
                VStack(alignment: .leading, spacing: 13) {
                    line("You", text: OnboardingExample.message, tint: .init(red: 0.67, green: 0.73, blue: 1))
                    line("Maya", text: OnboardingExample.reply, tint: OnboardingWireframeInk.roseColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                HStack(spacing: 12) {
                    OnboardingSpeechGlyph(still: still)
                    Text("Sample call").font(OnboardingTheme.sans(13, weight: .medium))
                        .foregroundStyle(OnboardingTheme.ink2)
                    EdgeRecordingReadout(state: practice.readout)
                        .accessibilityIdentifier("onboarding.call.stop")
                }
                .frame(height: 48)
            }
            .task {
                let start = Date()
                while !Task.isCancelled && practice.meeting == .recording {
                    let elapsed = max(0, Int(Date().timeIntervalSince(start)))
                    practice.readout.elapsed = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        case .notes:
            OnboardingTaskCard {
                Label("Launch plan", systemImage: "doc.text")
                    .font(OnboardingTheme.sans(17, weight: .semibold))
                Divider()
                line("Decision", text: "The launch moves to Friday.", tint: OnboardingTheme.ink2)
                line("Action item", text: "Maya will notify the team today.", tint: OnboardingTheme.ink2)
            }
            .accessibilityIdentifier("onboarding.call.notes")
        }
    }

    private func line(_ label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(OnboardingTheme.sans(12.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(OnboardingTheme.sans(15, weight: .medium))
                .foregroundStyle(OnboardingTheme.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var agentDemo: some View {
        VStack(spacing: 17) {
            HStack(spacing: 12) {
                Text("M")
                    .font(OnboardingTheme.sans(17, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(OnboardingWireframeInk.roseColor.opacity(0.16), in: Circle())
                    .accessibilityHidden(true)
                line("Maya · Sample call", text: "“How do we explain the delay?”", tint: OnboardingTheme.ink2)
            }
            .frame(height: 52)
            Group {
                switch practice.agent {
                case .shortcut:
                    exampleKey("Try", shortcut: hotkeys.configuration.agentTextShortcut, action: practice.compose)
                case .draft:
                    OnboardingExampleComposer(still: still, send: practice.send)
                case .answer:
                    OnboardingExampleAnswer()
                }
            }
            .frame(height: 105)
        }
    }

    private func exampleKey(_ title: String, shortcut: HotkeyShortcut,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title).font(OnboardingTheme.sans(14, weight: .semibold))
                HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .regular)
            }
            .padding(.horizontal, 21)
            .frame(height: 48)
        }
        .buttonStyle(OnboardingPracticeStyle())
        .accessibilityLabel("\(title) \(shortcut.title)")
        .accessibilityIdentifier("onboarding.call.shortcut")
    }
}

private struct OnboardingCaller: View {
    let name: String
    let symbol: String
    let tint: Color
    var speaking = false
    var still = true

    var body: some View {
        VStack(spacing: 8) {
            Text(symbol)
                .font(OnboardingTheme.sans(21, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 49, height: 49)
                .background(tint.opacity(0.16), in: Circle())
                .accessibilityHidden(true)
            Text(name).font(OnboardingTheme.sans(13, weight: .medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tint.opacity(0.085), in: RoundedRectangle(cornerRadius: 17))
        .overlay(alignment: .topTrailing) {
            if speaking { OnboardingSpeechGlyph(still: still).padding(13) }
        }
    }
}

private struct OnboardingSpeechGlyph: View {
    let still: Bool

    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(OnboardingWireframeInk.roseColor)
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !still)
            .accessibilityHidden(true)
    }
}

private struct OnboardingPracticeStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .circular)
        let active = enabled && hover
        configuration.label
            .foregroundStyle(OnboardingTheme.ink)
            .background(shape.fill(.white.opacity(!enabled ? 0.04 : configuration.isPressed ? 0.25 : active ? 0.17 : 0.09)))
            .overlay(shape.strokeBorder(focused ? OnboardingWireframeInk.roseColor : .white.opacity(active ? 0.62 : 0.4),
                                        lineWidth: focused ? 2 : 1))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hover = $0 }
    }
}

private struct OnboardingExampleComposer: View {
    let still: Bool
    let send: () -> Void
    @State private var draft = ""

    var body: some View {
        HStack(spacing: EdgeInputLayout.gap) {
            VoiceOrbView(mode: .agentTextInputActive, levels: [], isDarkBackground: true)
                .frame(width: EdgeInputLayout.diameter, height: EdgeInputLayout.diameter)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                Text(draft.isEmpty ? IslandAgentWingView.composerPlaceholder : draft)
                    .font(OnboardingTheme.sans(14, weight: .medium))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(draft.isEmpty ? OnboardingTheme.muted : OnboardingTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .accessibilityLabel(OnboardingExample.question)
                Button(action: send) {
                    HotkeyHintView(contents: [.symbol("return", accessibilityLabel: "Return")],
                                   style: .bare, size: .regular)
                        .frame(width: 37, height: 35)
                }
                .buttonStyle(OnboardingPracticeStyle())
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Send sample question")
                .accessibilityIdentifier("onboarding.call.send")
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(width: EdgeInputLayout.limit, height: 60)
            .background { EdgePanelSurface(radius: 22) }
        }
        .task(id: still) {
            if still { draft = OnboardingExample.question; return }
            draft = ""
            do {
                try await Task.sleep(for: .milliseconds(300))
                for word in OnboardingExample.question.split(separator: " ") {
                    guard !Task.isCancelled else { return }
                    draft += (draft.isEmpty ? "" : " ") + word
                    try await Task.sleep(for: .milliseconds(85))
                }
            } catch { return }
        }
    }
}

/// Feed one local fixture to the native answer renderer. No agent, active
/// session, saved chat or network request participates in this preview.
private struct OnboardingExampleAnswer: View {
    @StateObject private var answer = AskResponseStore()
    @StateObject private var selection = UsefulLinksSelectionState()

    var body: some View {
        AgentAnswerBodyView(store: answer, usefulLinksSelectionState: selection,
                            contentMaxWidth: 410, contentMaxHeight: 104)
            .environment(\.islandEdgeStyle, true)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(OnboardingExample.question + " " + OnboardingExample.answer)
            .task {
                answer.showTitle(OnboardingExample.question)
                await answer.consume(AsyncStream { stream in
                    stream.yield(.finalAnswer(text: OnboardingExample.answer))
                    stream.yield(.done(sources: []))
                    stream.finish()
                })
            }
    }
}
