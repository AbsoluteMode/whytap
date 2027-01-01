import AppKit
import SwiftUI

/// One window, four feature pages with their own Continue button. Optional
/// setup uses the same Back slot and keeps the current feature highlighted.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
@MainActor
struct OnboardingJourneyView: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject var dwell: OnboardingDwellController
    @ObservedObject var hotkeys: HotkeyPreferences
    @ObservedObject private var onDevice: OnDeviceSpeechModelController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Steps 1 and 2 share one scene, so the chosen key flies between them.
    @State private var wireScene = OnboardingWireScene()

    static let size = OnboardingTheme.compactCanvas

    init(model: OnboardingJourneyModel) {
        self.model = model
        self.dwell = model.dwell
        self.hotkeys = model.hotkeys
        self.onDevice = model.onDevice
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .topLeading) {
                stage(model.step)
                    .id(model.step)
                    .transition(flowsWithTheKey ? .onboardingKeyFlow(reduceMotion: reduceMotion)
                                : .onboardingStep(direction: model.direction, reduceMotion: reduceMotion))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Self.isWireframe(model.step) ? 0 : OnboardingTheme.compactHorizontalInset)
            .clipped()
            .contentShape(Rectangle())
            .animation(OnboardingMotion.resolve(flowsWithTheKey ? OnboardingMotion.keyFlow : OnboardingMotion.stepGlide,
                                                reduceMotion: reduceMotion, allowFade: true),
                       value: model.step)
            if !model.step.isTaskStage, ![.microphone, .tryDrop, .thanks].contains(model.step),
               model.step != .source || model.route == nil,
               model.step != .keyboard || !model.outcome(.keyboard).isDone { footer }
        }
        .coordinateSpace(name: OnboardingWireScene.space)
        .overlay {
            if let sceneStep = Self.wireSceneStep(model.step), model.route == nil || model.step != .source {
                OnboardingWireSceneLayer(scene: wireScene, step: sceneStep, compactKey: model.route != nil)
                    .transition(.opacity)
            }
        }
        .animation(OnboardingMotion.resolve(OnboardingMotion.crossDissolve, reduceMotion: reduceMotion),
                   value: Self.isWireframe(model.step))
        .frame(width: Self.size.width, height: Self.size.height)
        .background(ground)
        // The page fills the window, title bar included: inside the safe area
        // the fixed page was centred and its footer ran past the bottom edge.
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    /// Step 1 and the two key steps draw on a softly lit ground (the
    /// wireframe pass); its edge is the window's own colour, so nothing shows
    /// a seam.
    static func isWireframe(_ step: OnboardingStep) -> Bool { true }

    /// The steps with their own buttons (Continue, Finish) and Skip: the
    /// footer adds no Next or Skip of its own there.
    static func hasOwnActions(_ step: OnboardingStep) -> Bool {
        step.isTaskStage || [.tryDrop, .thanks].contains(step)
    }

    /// Between wireframe steps the key stays on the page (it flies from step 1
    /// to its lock, and the lock closes again for the language model key); the
    /// rest of the page flows under it as one slow dissolve, not a slide.
    private var flowsWithTheKey: Bool {
        guard model.route == nil, Self.isWireframe(model.step), !model.step.isTaskStage else { return false }
        let from = model.direction == .forward
            ? OnboardingJourney.previous(before: model.step, in: model.steps)
            : OnboardingJourney.next(after: model.step, in: model.steps)
        return from.map { !$0.isTaskStage && Self.isWireframe($0) } ?? false
    }

    /// Both key steps show the same key over the same padlock.
    static func wireSceneStep(_ step: OnboardingStep) -> OnboardingWireScene.Step? {
        switch step {
        case .source: return .source
        case .speechKey, .llmKey, .search: return .speechKey
        default: return nil
        }
    }

    private var ground: some View {
        ZStack {
            OnboardingTheme.bg
            Group {
                RadialGradient(colors: [OnboardingWireframeInk.groundCenter, OnboardingTheme.bg],
                               center: UnitPoint(x: 0.5, y: 0.47), startRadius: 10, endRadius: 330)
            }
            .opacity(Self.isWireframe(model.step) ? 1 : 0)
            .animation(OnboardingMotion.resolve(OnboardingMotion.crossDissolve, reduceMotion: reduceMotion), value: model.step)
            OnboardingGrain()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            OnboardingBackButton(isVisible: model.canGoBack,
                                 destination: OnboardingJourney.previous(before: model.step, in: model.steps)?.shortTitle,
                                 action: model.back)
            if model.route?.opening != nil {
                // Key entry and provider choices can add pages. A single rail
                // avoids showing a different total after each choice.
                let value = model.openingProgress
                GeometryReader { proxy in
                    Capsule().fill(Color.white.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule().fill(OnboardingWireframeInk.roseColor)
                                .frame(width: proxy.size.width * value)
                        }
                }
                .frame(height: 3)
                .padding(.trailing, 44)
                .animation(reduceMotion ? nil : OnboardingMotion.stepGlide, value: value)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Setup progress")
                .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
            } else {
                OnboardingProgressRail(segments: model.segments, dwellFraction: dwell.fraction, isLatched: dwell.isLatched)
                Text(counter)
                    .font(OnboardingTheme.mono(10.5, weight: .medium))
                    .foregroundColor(OnboardingTheme.muted)
                    .monospacedDigit()
                    .frame(minWidth: 40, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: OnboardingTheme.compactHeaderHeight)
        .padding(.top, 24)
    }

    private var counter: String {
        let segments = model.segments
        let index = (segments.firstIndex { $0.state == .current || $0.state == .revisited } ?? 0) + 1
        return String(format: "%02d / %02d", index, segments.count)
    }

    // MARK: - Footer

    @ViewBuilder private var footer: some View {
        if model.step == .speechKey || model.step == .llmKey {
            VStack(spacing: 2) {
                if let note = model.notes.first, model.step == .llmKey {
                    Text(note).font(OnboardingTheme.sans(11)).foregroundStyle(OnboardingTheme.ink2)
                        .lineLimit(1).help(model.notes.joined(separator: "\n"))
                }
                ZStack { leftAction; rightAction }.frame(height: 46)
            }
            .padding(.horizontal, 44).padding(.bottom, 32)
        } else {
            legacyFooter
        }
    }

    private var legacyFooter: some View {
        HStack(spacing: 10) {
            leftAction
            if let note = model.notes.first, model.step == .llmKey {
                Text(note)
                    .font(OnboardingTheme.sans(11))
                    .foregroundColor(OnboardingTheme.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.notes.joined(separator: "\n"))
            } else if model.handlesDropSetup, model.progress.source == .onThisMac, model.step != .source,
                      model.step != .keyboard || onDevice.status != .ready {
                // On the source step the laptop's caption says the same.
                OnboardingModelProgressStrip(onDevice: model.onDevice, dropAccessMissing: model.dropAccessMissing)
            }
            Spacer(minLength: 0)
            rightAction
        }
        // On the centred steps the secondary action lines up with the field.
        .padding(.horizontal, Self.isWireframe(model.step) ? OnboardingKeyStage.fieldInset
                                                           : OnboardingTheme.compactHorizontalInset)
        .frame(height: OnboardingTheme.compactFooterHeight)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var leftAction: some View {
        let outcome = model.outcome(model.step)
        if model.step != .language, model.step != .source, model.step != .screenRecording, !Self.hasOwnActions(model.step),
                  !model.step.isInformational, !outcome.isDone, dwell.state == .idle {
            // Step 1 has no skip: its two figures are the choice. Screen
            // Recording and Try Drop have their own Skip under the capsule.
            OnboardingTaskSecondary(title: "Set up later", action: model.skip)
                .help(model.step.isOptional ? "Skip this step" : "Continue without it; it's in Settings any time")
        }
    }

    /// No chip while a step moves on by itself (the owner removed "Next: …",
    /// "Paused" and "Continue · …" on every step): the move is the animation,
    /// and Return still goes on at once. A step reached by Back, or one that is
    /// done with no move pending, offers the plain Next.
    @ViewBuilder private var rightAction: some View {
        switch dwell.state {
        case .counting, .latched:
            Button("", action: dwell.commitNow)
                .keyboardShortcut(.return, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityLabel("Continue")
        case .reviewing:
            if model.step != .source, !Self.hasOwnActions(model.step) {
                OnboardingNavigationButton(action: dwell.commitNow)
            }
        case .idle:
            if model.step != .source, !Self.hasOwnActions(model.step),
               model.step.isInformational || model.outcome(model.step).isDone {
                OnboardingNavigationButton(action: model.next)
            }
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private func stage(_ step: OnboardingStep) -> some View {
        switch step {
        case .permissions:
            OnboardingPermissionsStage(model: model)
        case .usage, .modelOffer:
            OnboardingPathStage(model: model, step: step)
        case .meetingSample, .callSample:
            OnboardingConversationStage(model: model, models: model.models, agent: model.models.agentModel, step: step)
        case .meetingReady, .callContext, .callQuestion:
            OnboardingTaskStage(model: model, step: step)
        case .meetingModels, .agentSetup, .callSubtitles:
            OnboardingTaskSetup(model: model, models: model.models, agent: model.models.agentModel, step: step)
        case .source:
            if model.route != nil {
                OnboardingSpeechChoice(model: model, onDevice: onDevice)
            } else {
                OnboardingSourceStage(model: model, onDevice: model.onDevice, scene: wireScene)
            }
        case .speechKey:
            OnboardingKeyStage(kind: .speech, model: model, scene: wireScene)
        case .llmKey:
            OnboardingKeyStage(kind: .languageModel, model: model, scene: wireScene)
        case .search:
            OnboardingKeyStage(kind: .search, model: model, scene: wireScene)
        case .language:
            OnboardingLanguageStage(model: model)
        case .keyboard, .microphone, .inputMonitoring, .screenRecording:
            if let kind = OnboardingAccessKind(step: step) { OnboardingAccessStage(kind: kind, model: model) }
        case .tryDrop:
            OnboardingTryDropStage(model: model, shortcut: hotkeys.configuration.dropVoiceShortcut,
                                   gesture: hotkeys.configuration.normalizedDropGesture)
        case .thanks:
            if model.taskActions != nil {
                OnboardingToolsStage(model: model, placement: model.edgePlacement)
            } else {
                OnboardingFinishStage(model: model)
            }
        }
    }

    /// "$200 credit", "10,000 credits / mo", "50 free / day", "1,000 free / mo".
    static func shortOffer(_ hint: APIHintsView.Hint) -> String {
        let cadence = hint.cadence
        if cadence.contains("one-time") { return "\(hint.allowance) credit" }
        let parts = hint.allowance.components(separatedBy: " / ")
        if parts.count == 2 { return "\(parts[0]) free / \(parts[1])" }
        if cadence.contains("each month") { return "\(hint.allowance) free / mo" }
        return "\(hint.allowance) free"
    }
}
