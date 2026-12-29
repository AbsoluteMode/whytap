import SwiftUI

/// Preview selection only. Changing it never changes the person's Drop mode or routes.
enum OnboardingDemoMode: Int, CaseIterable {
    case fast, smart, edit

    var title: String {
        switch self {
        case .fast: return "Drop Fast"
        case .smart: return "Drop Smart"
        case .edit: return "Edit"
        }
    }

    var hint: String {
        switch self {
        case .fast: return "Types what you say."
        case .smart: return "Removes filler words."
        case .edit: return "Use Drop again within 10 seconds and say “Move it to Friday.”"
        }
    }

    func moved(by delta: Int) -> Self { Self(rawValue: rawValue + delta) ?? self }

    static let spoken = "Um, let’s meet on Wednesday."
    static let cleaned = "Let’s meet on Wednesday."
    static let edited = "Let’s meet on Friday."

    var result: String {
        switch self {
        case .fast: return Self.spoken
        case .smart: return Self.cleaned
        case .edit: return Self.edited
        }
    }

    /// A short take, then the model's change in the same line.
    func transcript(at seconds: Double) -> String {
        if self == .edit { return seconds < 1.55 ? Self.cleaned : Self.edited }
        if seconds < 1.1 {
            let count = max(1, Int(seconds * Double(Self.spoken.count) / 1.1))
            return String(Self.spoken.prefix(count))
        }
        return seconds < 1.95 ? Self.spoken : result
    }
}

/// Only horizontal scrolling changes examples. Ignore bounce and momentum, and
/// consume at most one change per trackpad gesture.
struct OnboardingDemoScroll {
    private var distance: CGFloat = 0
    private var consumed = false
    private var last: TimeInterval?

    mutating func step(x: CGFloat, y: CGFloat, phase: NSEvent.Phase,
                       momentum: NSEvent.Phase, time: TimeInterval) -> Int {
        guard momentum.isEmpty else { return 0 }
        if phase.contains(.began) || (phase.isEmpty && time - (last ?? 0) > 0.24) {
            distance = 0
            consumed = false
        }
        last = time
        guard !consumed, !phase.contains(.cancelled), abs(x) > abs(y) else { return 0 }
        distance += x
        guard abs(distance) >= 28 else { return 0 }
        consumed = true
        return distance < 0 ? 1 : -1
    }
}

@MainActor
struct OnboardingSmartEditStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay = 0
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(OnboardingDemoMode.allCases, id: \.self) { mode in
                    tab(mode)
                }
            }
            .padding(4)
            .frame(width: 372)
            .background(Capsule(style: .circular).fill(Color.white.opacity(0.044)))
            .overlay(Capsule(style: .circular).strokeBorder(Color.white.opacity(0.09)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Dictation examples")
            .padding(.top, 18)
            GeometryReader { area in
                HStack(spacing: 0) {
                    ForEach(OnboardingDemoMode.allCases, id: \.self) { mode in
                        OnboardingDemoExample(mode: mode, selected: mode == model.demoMode)
                            .id(replay)
                            .frame(width: area.size.width, height: area.size.height)
                            .accessibilityHidden(mode != model.demoMode)
                    }
                }
                .offset(x: -CGFloat(model.demoMode.rawValue) * area.size.width)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 15).onEnded { drag in
                    let move = drag.translation
                    guard abs(move.width) > max(30, abs(move.height)) else { return }
                    model.demoMode = model.demoMode.moved(by: move.width < 0 ? 1 : -1)
                })
            }
            .clipped()
            HStack(spacing: 12) {
                if model.demoMode == .fast || model.smartModelReady {
                    OnboardingWirePill("Continue", isDefault: true, action: model.next)
                } else {
                    OnboardingWirePill("Add a model", isDefault: true, action: model.addLanguageModel)
                    Button("Not now", action: model.skip)
                        .font(OnboardingTheme.sans(13, weight: .medium))
                        .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
                }
            }
            .frame(height: 46)
            .padding(.bottom, 40)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.demoMode)
    }

    private func tab(_ mode: OnboardingDemoMode) -> some View {
        let active = model.demoMode == mode
        return Button {
            if active { replay += 1 } else { model.demoMode = mode }
        } label: {
            HStack(spacing: 6) {
                Text(mode.title).font(OnboardingTheme.sans(13, weight: .medium)).fixedSize()
                if active {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background {
                if active {
                    Capsule(style: .circular).fill(Color.white.opacity(0.115))
                        .matchedGeometryEffect(id: "demo", in: selection)
                }
            }
        }
        .buttonStyle(DemoTabStyle(active: active))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(active ? "Replay example" : "Play example")
        .help(active ? "Replay \(mode.title)" : "Play \(mode.title)")
    }

    private struct DemoTabStyle: ButtonStyle {
        let active: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let shape = Capsule(style: .circular)
            let lit = enabled && hovered
            configuration.label
                .foregroundStyle(active || lit ? OnboardingTheme.ink : OnboardingTheme.ink2)
                .background(shape.fill(Color.white.opacity(enabled && configuration.isPressed ? 0.15 : lit ? 0.075 : 0)))
                .overlay(shape.strokeBorder(focused ? OnboardingTheme.accent : .clear, lineWidth: 2))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}

/// The example is scripted locally. Never start a recording or send a request.
private struct OnboardingDemoExample: View {
    let mode: OnboardingDemoMode
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: start == nil || !selected)) { timeline in
            let seconds = start.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 3
            VStack(spacing: 0) {
                Canvas { context, size in
                    let strength = 0.68 + 0.40 * sin(min(1, seconds / 2.6) * .pi)
                    OnboardingVoiceLine.draw(in: &context, from: 2, to: size.width - 2, y: size.height / 2,
                                             amplitude: strength, energy: 1.30, phase: seconds * 1.5, tone: .active)
                }
                .frame(width: 252, height: 52)
                .padding(.bottom, 14)
                transcript(seconds)
                    .font(OnboardingTheme.serifItalic(32))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(OnboardingTheme.ink)
                    .frame(width: 448, height: 44)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: seconds >= (mode == .smart ? 1.95 : 1.55))
                Text(mode.hint)
                    .font(OnboardingTheme.sans(13))
                    .foregroundStyle(OnboardingTheme.muted)
                    .padding(.top, 8)
            }
        }
        .padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.title). \(mode.hint) \(mode.result)")
        .task(id: selected && !reduceMotion) {
            guard selected, !reduceMotion else { start = nil; return }
            start = Date()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            start = nil
        }
    }

    private func transcript(_ seconds: Double) -> Text {
        let text = mode.transcript(at: seconds)
        let rose = OnboardingWireframeInk.roseColor
        if mode == .smart, (1.3..<1.95).contains(seconds) {
            return Text("Um,").strikethrough(true, color: rose).foregroundColor(OnboardingTheme.muted)
                + Text(" let’s meet on Wednesday.")
        }
        if mode == .edit {
            let day = text == OnboardingDemoMode.edited ? Text("Friday").foregroundColor(rose)
                : Text("Wednesday").strikethrough(seconds >= 1, color: rose)
            return Text("Let’s meet on ") + day + Text(".")
        }
        return Text(text)
    }
}
