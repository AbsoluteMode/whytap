import AppKit
import SwiftUI

/// The springs of a finale figure, stepped per frame like the prototype.
final class OnboardingFinaleMotion {
    /// Offscreen renders and tests: every spring lands at once.
    static var settlesAtOnce = false

    private(set) var clock = 2.08
    private(set) var stage = OnboardingSpring(-0.35)
    private(set) var press = OnboardingSpring(0)
    private(set) var voice = OnboardingSpring(0)
    private var last: TimeInterval?

    func still(_ reduceMotion: Bool) -> Bool { reduceMotion || Self.settlesAtOnce }

    func advance(to time: TimeInterval, reduceMotion: Bool, press goal: Double = 0, voice voiceGoal: Double = 0) {
        let still = still(reduceMotion)
        let dt = min(0.04, last.map { max(0, time - $0) } ?? 0.016)
        last = time
        if !still { clock += dt }
        if still { stage = OnboardingSpring(0) } else { stage.value += (0 - stage.value) * (1 - exp(-dt * 9)) }
        press.step(to: goal, stiffness: 210, damping: 13.5, dt: dt, still: still)
        voice.step(to: voiceGoal, stiffness: 120, damping: 14, dt: dt, still: still)
    }

    var fade: Double { max(0.15, min(1, 1 + stage.value * 1.4)) }

    func sway(_ reduceMotion: Bool) -> (x: Double, y: Double) {
        still(reduceMotion) ? (0, 0) : (cos(clock * 0.44) * 0.05, sin(clock * 0.56) * 0.10)
    }
}

// MARK: - Try Drop

/// Where Try Drop stands: waiting for a take, recording, the text arrived,
/// or a calm line about a take that brought nothing.
enum OnboardingTryState: Equatable {
    case waiting
    case recording
    case done
    case failed(String)

    var tone: OnboardingWireTone {
        switch self {
        case .waiting: return .rest
        case .recording: return .active
        case .done: return .done
        case .failed: return .warn
        }
    }
}

/// Try Drop: the person's shortcut as keys, a real text field Drop types
/// into, and the line that becomes the voice while Drop listens.
struct OnboardingTryDropStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject var voice: OnboardingVoiceSignal
    let shortcut: HotkeyShortcut
    let gesture: HotkeyGesture
    /// Offscreen renders show a state without a take.
    var shownState: OnboardingTryState?
    var shownLevel: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = OnboardingFinaleMotion()
    /// The preview's pretend take, typed into the field as Drop would.
    @State private var take: String?
    @State private var attempt = 0
    @State private var sample = ""
    @State private var playback = 0
    @ObservedObject private var onDevice: OnDeviceSpeechModelController
    private static let example = OnboardingExample.message
    private var sampleShown: Bool { !sample.isEmpty && state == .waiting && !voice.working }
    private var demoOnly: Bool { shownState == nil && !model.canDictate }
    private var still: Bool { reduceMotion || OnboardingFinaleMotion.settlesAtOnce }
    private var canPlay: Bool {
        shownState == nil && !voice.working && state == .waiting && model.lastDropText == nil
    }

    init(model: OnboardingJourneyModel, shortcut: HotkeyShortcut, gesture: HotkeyGesture,
         shownState: OnboardingTryState? = nil, shownLevel: Double? = nil, shownText: String? = nil) {
        self.model = model
        voice = model.voice
        onDevice = model.onDevice
        self.shortcut = shortcut
        self.gesture = gesture
        self.shownState = shownState
        self.shownLevel = shownLevel
        _take = State(initialValue: shownText)
    }

    private var state: OnboardingTryState {
        if let shownState { return shownState }
        switch model.outcome(.tryDrop) {
        case .done: return .done
        case .failed(let reason): return voice.recording ? .recording : .failed(reason)
        default: return voice.recording ? .recording : .waiting
        }
    }

    private var holds: Bool { gesture == .hold }

    private var instruction: String {
        if demoOnly {
            if model.progress.source == .onThisMac {
                switch onDevice.status {
                case .downloading, .preparing:
                    return "Drop will be ready when the speech model finishes loading."
                default: break
                }
            }
            return holds ? "After setup, hold \(shortcut.title) to dictate in any text field."
                         : "After setup, press \(shortcut.title) to start and stop dictation."
        }
        return holds ? "Hold \(shortcut.title) while you speak. Release to insert your words."
                     : "Press \(shortcut.title) to speak. Press again to insert your words."
    }

    var body: some View {
        OnboardingTourPage(model: model, title: "Type with your voice.", detail: instruction,
                           busy: voice.working) {
            VStack(spacing: 8) {
                figure.frame(height: 84)
                    .overlay {
                        if canPlay {
                            Button { playback += 1 } label: {
                                Color.clear.frame(width: 58, height: 58).contentShape(Circle())
                            }
                            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .circle))
                            .accessibilityLabel("Replay example dictation")
                            .help("Replay example dictation")
                            .offset(y: -10)
                        }
                    }
                field.padding(.horizontal, 6)
            }
        } secondary: {
            if demoOnly {
                OnboardingWireLink(title: "Set up Drop", arrow: "chevron.right", action: model.returnToAccess)
            } else if !voice.working, state == .done || state.tone == .warn {
                OnboardingWireLink(title: "Try again", arrow: "arrow.counterclockwise") {
                    sample = ""
                    take = nil
                    attempt += 1
                    model.retryDrop()
                }
            }
        }
        .onAppear { model.refreshPractice() }
        .onChange(of: model.models.currentRoute(for: .drop(model.dropMode))) { _, _ in model.refreshPractice() }
        .onChange(of: onDevice.status) { _, _ in model.refreshPractice() }
        .onChange(of: demoOnly, initial: true) { _, missing in
            guard shownState == nil else { return }
            if missing { model.dropStandIn?.detach(); return }
            model.dropStandIn?.attach(shortcut: shortcut, gesture: gesture, voice: voice) { text in take = text }
        }
        // Playback paints only the placeholder. A real take always wins and
        // the example can never be saved, pasted or mistaken for an insertion.
        .task(id: playback) {
            guard canPlay, model.route != nil || playback > 0 else { return }
            if still { sample = Self.example; return }
            sample = ""
            do {
                try await Task.sleep(for: .milliseconds(360))
                for word in Self.example.split(separator: " ") {
                    guard !Task.isCancelled, canPlay, model.step == .tryDrop, !interrupted else { return }
                    if still { sample = Self.example; return }
                    sample += (sample.isEmpty ? "" : " ") + word
                    try await Task.sleep(for: .milliseconds(190))
                }
            } catch { return }
        }
        .onChange(of: playback) { _, _ in interrupted = false }
        .onChange(of: voice.working) { _, active in
            if active { interrupted = true; sample = "" }
        }
        .onDisappear { model.dropStandIn?.detach() }
    }

    @State private var interrupted = false

    private var figure: some View {
        let state = self.state
        let voice = self.voice
        let playing = sampleShown && sample != Self.example
        let level = shownLevel
        let shortcut = self.shortcut
        return TimelineView(.animation) { timeline in
            Canvas { context, size in
                let recording = state == .recording || playing
                let heard = level ?? voice.level
                motion.advance(to: timeline.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion,
                               press: recording ? 1 : 0, voice: recording ? min(1.1, 0.28 + heard * 1.5) : 0)
                let still = motion.still(reduceMotion)
                let energy = still ? 0.94 : min(1.08, 0.58 + 0.24 * abs(sin(motion.clock * 5.8))
                                              + 0.18 * abs(cos(motion.clock * 9.3 + 0.8)) + heard * 0.3)
                OnboardingVoiceLine.draw(in: &context, from: 64, to: size.width - 64, y: 69,
                                         amplitude: motion.voice.value, energy: energy,
                                         phase: still ? 2.08 : motion.clock, tone: state.tone)
                let sway = motion.sway(reduceMotion)
                let bob = still ? 0 : sin(motion.clock * 0.78) * 1.1
                let key = OnboardingFinaleFigures.dropKeys[OnboardingFinaleFigures.legend(for: shortcut)]
                    ?? OnboardingFinaleFigures.dropKeys[.none]!
                key.draw(
                    in: &context, center: CGPoint(x: size.width / 2, y: 32 + bob), radius: 29,
                    angles: (ax: -0.50 + sway.x, ay: -0.52 + sway.y, az: 0.03), worldZ: motion.stage.value,
                    press: max(-0.12, min(1.25, motion.press.value)), fade: motion.fade, tint: state.tone.tint,
                    strength: state == .waiting ? 0.62 : state == .recording ? 0.94 : 0.9, clock: motion.clock)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var status: (String, Color) {
        switch state {
        case .waiting, .failed: return ("", OnboardingTheme.faint)
        case .recording: return ("LISTENING", OnboardingTheme.muted)
        case .done:
            return (model.tryDropSeconds.map { String(format: "%.1f S", $0) } ?? "", OnboardingWireframeInk.greenColor)
        }
    }

    private var field: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                let mode = model.dropMode == .smart ? "Smart" : "Fast"
                Text(sampleShown || demoOnly ? "Drop · Example" : state == .done ? "Inserted · \(mode)" : "Drop · \(mode)")
                Spacer(minLength: 8)
                if canPlay {
                    Button { playback += 1 } label: {
                        Label("Replay", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
                    .font(OnboardingTheme.sans(12, weight: .medium))
                } else {
                    Text(status.0)
                        .font(OnboardingTheme.mono(10, weight: .medium))
                        .tracking(0.8)
                        .foregroundColor(status.1)
                }
            }
            .font(OnboardingTheme.sans(13))
            .foregroundColor(OnboardingTheme.muted)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .overlay(Rectangle().fill(OnboardingTheme.border).frame(height: 0.5), alignment: .bottom)
            Group {
                if demoOnly {
                    Text(sample.isEmpty ? "…" : sample)
                        .font(OnboardingTheme.sans(15))
                        .foregroundColor(OnboardingTheme.ink)
                        .padding(4)
                } else {
                    OnboardingTryField(placeholder: sampleShown ? sample : Self.emptyText(state).text,
                                       placeholderColor: sampleShown ? .labelColor : Self.emptyText(state).failed ? NSColor(OnboardingWireframeInk.amberColor) : nil,
                                       take: take, previousText: model.lastDropText,
                                       remember: { model.lastDropText = $0 }, onDictated: model.noteDictated)
                        // A new empty text view takes keyboard focus on attachment.
                        .id(attempt)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54, alignment: .topLeading)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color(red: 0.106, green: 0.106, blue: 0.122)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(state == .waiting ? OnboardingTheme.borderStrong : state.tone.border, lineWidth: 1))
    }

    /// The field's empty text: where the words go, not which key to hold.
    static let placeholder = "Your words will appear here."

    /// What the empty field says: the placeholder, or a take that brought
    /// nothing here ("No speech heard - try again."), inside the field
    /// instead of a line under it.
    static func emptyText(_ state: OnboardingTryState) -> (text: String, failed: Bool) {
        if case .failed(let reason) = state { return (reason, true) }
        return (placeholder, false)
    }
}

// MARK: - Finish

struct OnboardingFinishStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    var still = false
    @ObservedObject private var placement: EdgeFanPreferences
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let site = URL(string: "https://whytap.ai/")!

    init(model: OnboardingJourneyModel, still: Bool = false, placement: EdgeFanPreferences? = nil) {
        self.placement = placement ?? model.edgePlacement
        self.model = model
        self.still = still
    }

    static func guidance(for side: IslandPosition) -> String {
        switch side {
        case .left: return "Hover over the light on the left\nto open Edge."
        case .right: return "Hover over the light on the right\nto open Edge."
        case .top: return "Hover over the light at the top\nto open Edge."
        case .bottom: return "Hover over the light at the bottom\nto open Edge."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            OnboardingWireTitle(title: model.handlesDropSetup
                ? (model.dropAccessMissing ? "Finish setup later." : "You’re all set.") : "Find Whytap here.")
            OnboardingEdgeDisplay(anchor: placement.edge,
                                  still: still || reduceMotion || OnboardingFinaleMotion.settlesAtOnce)
                .padding(.top, 4)
            Text(guidance)
                .font(OnboardingTheme.sans(14))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .foregroundStyle(OnboardingTheme.ink2)
                .padding(.top, 8)
            OnboardingWirePill("Finish", disc: .finish, isDefault: true, action: model.finish)
                .padding(.top, 18)
            OnboardingWireLink(title: "Overview", arrow: "arrow.up.right") {
                openURL(Self.site)
            }
            .help("whytap.ai")
            .accessibilityHint("Open whytap.ai in your browser")
            .padding(.top, 11)
        }
        .frame(maxWidth: .infinity)
    }

    private var guidance: String { Self.guidance(for: placement.position) }
}

/// Mirror the actual Edge anchor, including a position saved before setup.
struct OnboardingEdgeDisplay: View {
    let anchor: EdgeAnchor
    let still: Bool
    @State private var started: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || started == nil)) { timeline in
            Canvas { context, _ in
                let elapsed = started.map { timeline.date.timeIntervalSince($0) } ?? 6.6
                draw(in: &context, elapsed: still ? 6.6 : elapsed)
            }
        }
        .frame(width: 268, height: 152)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: still) {
            guard !still else { started = nil; return }
            started = Date()
            try? await Task.sleep(for: .seconds(6.6))
            if !Task.isCancelled { started = nil }
        }
    }

    private var light: CGPoint {
        // Vertical screen coordinates increase upwards in AppKit.
        let y = max(30, min(118, 131 - 114 * anchor.fraction))
        let x = max(55, min(213, 42 + 184 * anchor.fraction))
        switch anchor.side {
        case .left: return CGPoint(x: 43, y: y)
        case .right: return CGPoint(x: 225, y: y)
        case .top: return CGPoint(x: x, y: 18)
        case .bottom: return CGPoint(x: x, y: 130)
        }
    }

    private func draw(in context: inout GraphicsContext, elapsed: TimeInterval) {
        let metal = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [Color(white: 0.94), Color(white: 0.65), Color(white: 0.42), Color(white: 0.84)]),
            startPoint: CGPoint(x: 30, y: 3), endPoint: CGPoint(x: 230, y: 148))
        let shell = Path(roundedRect: CGRect(x: 37, y: 12, width: 194, height: 124), cornerRadius: 11)
        context.fill(shell, with: .color(Color(red: 0.14, green: 0.14, blue: 0.18)))
        context.stroke(shell, with: metal, lineWidth: 1.35)
        let glass = Path(roundedRect: CGRect(x: 42, y: 17, width: 184, height: 114), cornerRadius: 6.8)
        context.fill(glass, with: .radialGradient(
            Gradient(colors: [Color(red: 0.25, green: 0.15, blue: 0.23), Color(red: 0.12, green: 0.12, blue: 0.16),
                              Color(red: 0.10, green: 0.10, blue: 0.13)]),
            center: light, startRadius: 0, endRadius: 166))
        context.stroke(glass, with: .color(.white.opacity(0.66)), lineWidth: 0.8)

        let notch = Path { p in
            p.move(to: CGPoint(x: 120, y: 17))
            p.addLine(to: CGPoint(x: 148, y: 17))
            p.addLine(to: CGPoint(x: 148, y: 20))
            p.addQuadCurve(to: CGPoint(x: 145, y: 23), control: CGPoint(x: 148, y: 23))
            p.addLine(to: CGPoint(x: 123, y: 23))
            p.addQuadCurve(to: CGPoint(x: 120, y: 20), control: CGPoint(x: 120, y: 23))
            p.closeSubpath()
        }
        context.fill(notch, with: .color(Color(white: 0.16)))
        context.stroke(notch, with: .color(.white.opacity(0.6)), lineWidth: 0.7)
        let base = Path { p in
            p.move(to: CGPoint(x: 23, y: 136))
            p.addLine(to: CGPoint(x: 245, y: 136))
            p.addLine(to: CGPoint(x: 240.5, y: 139.6))
            p.addQuadCurve(to: CGPoint(x: 235.5, y: 141), control: CGPoint(x: 238, y: 141))
            p.addLine(to: CGPoint(x: 32.5, y: 141))
            p.addQuadCurve(to: CGPoint(x: 27.5, y: 139.6), control: CGPoint(x: 30, y: 141))
            p.closeSubpath()
        }
        context.fill(base, with: .color(Color(white: 0.26)))
        context.stroke(base, with: metal, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        let lip = Path { p in
            p.addLines([CGPoint(x: 116, y: 136), CGPoint(x: 119, y: 138),
                        CGPoint(x: 149, y: 138), CGPoint(x: 152, y: 136)])
        }
        context.stroke(lip, with: .color(.white.opacity(0.84)), lineWidth: 0.8)

        let waves = Path { p in
            p.addLines([CGPoint(x: 43, y: 27), CGPoint(x: 225, y: 27)])
            for row in 0...2 {
                let dy = CGFloat(row * 8)
                p.move(to: CGPoint(x: row == 2 ? 50 : 44, y: 114 + dy))
                p.addCurve(to: CGPoint(x: 148 + dy * 0.6, y: 92 + dy * 1.2),
                           control1: CGPoint(x: 72, y: 76 + dy * 1.5), control2: CGPoint(x: 113, y: 107 + dy))
                p.addCurve(to: CGPoint(x: 225, y: 63 + dy),
                           control1: CGPoint(x: 175 + dy, y: 81 + dy), control2: CGPoint(x: 190, y: 52 + dy))
            }
        }
        context.stroke(waves, with: .color(.white.opacity(0.23)), lineWidth: 0.7)
        drawLight(in: &context, elapsed: elapsed)
    }

    private func drawLight(in context: inout GraphicsContext, elapsed: TimeInterval) {
        let t = elapsed >= 6.6 ? 1 : max(0, elapsed / 3.3).truncatingRemainder(dividingBy: 1)
        func ease(_ from: Double, _ to: Double) -> CGFloat {
            let p = min(1, max(0, (t - from) / (to - from)))
            return CGFloat(p * p * (3 - 2 * p))
        }
        let bloom = 0.55 + 0.45 * ease(0.18, 0.48) - 0.25 * ease(0.65, 1)
        let pink = Color(red: 0.96, green: 0.47, blue: 0.74)
        let halo = Path(ellipseIn: CGRect(x: light.x - 26, y: light.y - 26, width: 52, height: 52))
        context.fill(halo, with: .radialGradient(Gradient(colors: [pink.opacity(0.75 * bloom), pink.opacity(0)]),
                                                center: light, startRadius: 0, endRadius: 26))
        let w: CGFloat = anchor.side.horizontal ? 18 : 3.7
        let h: CGFloat = anchor.side.horizontal ? 3.7 : 18
        let bar = Path(roundedRect: CGRect(x: light.x - w / 2, y: light.y - h / 2, width: w, height: h),
                       cornerRadius: 1.85)
        context.fill(bar, with: .color(.white))
        context.stroke(bar, with: .color(pink), lineWidth: 1)
        let far = 1 - ease(0.12, 0.47)
        let release = ease(0.75, 1)
        let dx: CGFloat = light.x > 134 ? -1 : 1
        let dy: CGFloat = light.y > 74 ? -1 : 1
        context.translateBy(x: light.x + dx * (3 + 68 * far + 14 * release),
                            y: light.y + dy * (39 * far + 5 * release))
        context.scaleBy(x: dx, y: dy)
        let pointer = Path { p in
            p.addLines([.zero, CGPoint(x: 4, y: 18), CGPoint(x: 8, y: 12), CGPoint(x: 15, y: 11)])
            p.closeSubpath()
        }
        context.stroke(pointer, with: .color(.black), style: StrokeStyle(lineWidth: 2.8, lineJoin: .round))
        context.fill(pointer, with: .color(.white))
        context.stroke(pointer, with: .color(.white), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
    }
}

/// Lives inside the actual panel so the label follows the light across displays
/// and cannot intercept a hover or click aimed at the handle.
struct OnboardingEdgeHint: View {
    @ObservedObject var placement: EdgeFanPreferences
    let layout: EdgeFanLayout

    static func center(in layout: EdgeFanLayout) -> CGPoint {
        let light = layout.rect(.orb, open: false)
        let x = light.midX
        let y = layout.size.height - light.midY
        switch layout.anchor.side {
        case .left: return CGPoint(x: x + 52, y: y)
        case .right: return CGPoint(x: x - 52, y: y)
        case .top, .bottom:
            let safeX = max(40, min(layout.size.width - 40, x))
            return CGPoint(x: safeX, y: y + (layout.anchor.side == .top ? 34 : -34))
        }
    }

    var body: some View {
        if placement.showsOnboardingHint {
            let side = layout.anchor.side
            HStack(spacing: 6) {
                if side != .right { Image(systemName: side == .left ? "arrow.left" : side == .top ? "arrow.up" : "arrow.down") }
                Text("Edge")
                if side == .right { Image(systemName: "arrow.right") }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 76, height: 30)
            .background(.black.opacity(0.8), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
            .position(Self.center(in: layout))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
