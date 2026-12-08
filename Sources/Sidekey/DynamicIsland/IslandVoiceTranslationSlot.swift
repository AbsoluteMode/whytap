import SwiftUI

/// What the island's right side draws while Voice translates for a call.
struct IslandVoiceSnapshot: Equatable {
    let indicator: VoiceIslandIndicator
    /// The microphone's recent levels, newest last.
    let levels: [Double]
}

/// Voice translation's look in the island: the meeting recording's bars,
/// filled with the translation's gradient. Alone, the slot shows the language
/// the call hears over the bars; during Meeting Notes the recording's own
/// waveform takes the gradient instead.
// WHY: .project-docs/decisions/2026-12-07-voice-in-settings-and-island.md
enum IslandVoiceStyle {
    static let gradient: [Color] = [
        Color(red: 0.36, green: 0.74, blue: 1.0),
        Color(red: 0.58, green: 0.50, blue: 1.0),
        Color(red: 0.95, green: 0.50, blue: 0.86),
    ]
    /// The gradient's middle: the Voice tile's highlight.
    static let accent = gradient[1]
    static let failed = Color(red: 1.0, green: 0.42, blue: 0.37)

    /// The gradient at `fraction` (0...1), moved along by `shift` so it can
    /// flow; it wraps back through the first color.
    static func color(at fraction: Double, shift: Double = 0) -> Color {
        let stops = gradient + [gradient[0]]
        var position = (fraction + shift).truncatingRemainder(dividingBy: 1)
        if position < 0 { position += 1 }
        let scaled = position * Double(stops.count - 1)
        let index = min(Int(scaled), stops.count - 2)
        let local = scaled - Double(index)
        return mix(stops[index], stops[index + 1], local)
    }

    private static func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .white
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .white
        return Color(red: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
                     green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
                     blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t)
    }

    /// Whether `activity` moves on its own (and needs a timeline).
    static func animates(_ activity: VoiceIslandIndicator.Activity) -> Bool {
        switch activity {
        case .connecting, .released, .translating: return true
        case .waitingForCall, .listening, .failed, .microphoneBlocked: return false
        }
    }

    /// One bar's height (0...1) and opacity at time `t` (seconds).
    static func bar(_ index: Int, of count: Int, level: Double,
                    activity: VoiceIslandIndicator.Activity, t: Double) -> (height: Double, alpha: Double) {
        let center = Double(count - 1) / 2
        let distance = center == 0 ? 0 : abs(Double(index) - center) / center
        let fraction = count > 1 ? Double(index) / Double(count - 1) : 0
        let floor = IslandMeetingRecordingSlot.minimumVisibleLevel
        switch activity {
        case .waitingForCall:
            return (floor, 0.32)
        case .released:
            // Breathing: the connection rests until the user speaks.
            return (floor, 0.34 + 0.22 * (0.5 + 0.5 * sin(2 * .pi * t / 2.4)))
        case .connecting:
            // A highlight sweeps across while the connection opens.
            let sweep = (t * 0.9).truncatingRemainder(dividingBy: 1.3) - 0.15
            let glow = exp(-pow(fraction - sweep, 2) / 0.02)
            return (floor + 0.25 * glow, 0.38 + 0.55 * glow)
        case .listening:
            return (level, 0.55 + (1 - distance) * 0.4)
        case .translating:
            // A wave runs through the bars: the call hears the translation.
            let wave = 0.5 + 0.5 * sin(2 * .pi * (fraction * 1.4 - t * 1.1))
            return (0.3 + 0.55 * wave, 0.7 + (1 - distance) * 0.3)
        case .failed, .microphoneBlocked:
            return (floor, 0.6)
        }
    }
}

struct IslandVoiceTranslationSlotView: View {
    let snapshot: IslandVoiceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: IslandMeetingRecordingSlot.verticalSpacing) {
            HStack(spacing: 3) {
                Image(systemName: Self.isProblem(snapshot.indicator.activity)
                      ? "exclamationmark.triangle.fill" : "person.wave.2.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Self.isProblem(snapshot.indicator.activity)
                                     ? AnyShapeStyle(IslandVoiceStyle.failed)
                                     : AnyShapeStyle(LinearGradient(colors: IslandVoiceStyle.gradient,
                                                                    startPoint: .leading, endPoint: .trailing)))
                Text(snapshot.indicator.targetCode)
                    .font(.system(size: IslandMeetingRecordingSlot.timerFontSize, weight: .semibold,
                                  design: .monospaced))
                    .foregroundStyle(.white.opacity(snapshot.indicator.activity == .waitingForCall ? 0.56 : 0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(width: IslandMeetingRecordingSlot.width, height: IslandMeetingRecordingSlot.topHeight)

            IslandVoiceWaveform(levels: snapshot.levels, activity: snapshot.indicator.activity)
                .frame(width: IslandMeetingRecordingSlot.width, height: IslandMeetingRecordingSlot.waveHeight)
        }
        .frame(width: IslandMeetingRecordingSlot.width, height: IslandMeetingRecordingSlot.totalHeight,
               alignment: .leading)
        .offset(y: IslandMeetingRecordingSlot.verticalOffset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(snapshot.indicator))
    }

    static func isProblem(_ activity: VoiceIslandIndicator.Activity) -> Bool {
        activity == .failed || activity == .microphoneBlocked
    }

    static func accessibilityLabel(_ indicator: VoiceIslandIndicator) -> String {
        let state: String
        switch indicator.activity {
        case .waitingForCall: state = "waiting for a call"
        case .connecting: state = "connecting"
        case .released: state = "resting until you speak"
        case .listening: state = "listening"
        case .translating: state = "the call hears the translation"
        case .failed: state = "stopped; see Settings"
        case .microphoneBlocked: state = "the call hears silence; allow the microphone in Settings"
        }
        return "Voice translation to \(indicator.targetCode), \(state)"
    }
}

/// The bars of the Voice slot, and of the meeting recording while Voice runs.
struct IslandVoiceWaveform: View {
    let levels: [Double]
    let activity: VoiceIslandIndicator.Activity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !IslandVoiceStyle.animates(activity))) {
            context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                Self.draw(in: &canvas, size: size, levels: levels, activity: activity, t: t)
            }
        }
        .accessibilityHidden(true)
    }

    static func draw(in canvas: inout GraphicsContext, size: CGSize, levels: [Double],
                     activity: VoiceIslandIndicator.Activity, t: Double) {
        let displayLevels = IslandMeetingRecordingSlot.displayLevels(levels)
        let count = displayLevels.count
        guard count > 0 else { return }
        let barWidth = IslandMeetingRecordingSlot.barWidth
        let gap = count > 1 ? max(1, (size.width - barWidth * CGFloat(count)) / CGFloat(count - 1)) : 0
        // The gradient flows while the call hears the translation.
        let shift = activity == .translating ? t * 0.35 : 0
        for index in 0..<count {
            let level = IslandMeetingRecordingSlot.normalizedLevel(displayLevels[index])
            let bar = IslandVoiceStyle.bar(index, of: count, level: level, activity: activity, t: t)
            let height = max(barWidth, CGFloat(min(1, bar.height)) * size.height)
            let rect = CGRect(x: CGFloat(index) * (barWidth + gap), y: (size.height - height) / 2,
                              width: barWidth, height: height)
            let fraction = count > 1 ? Double(index) / Double(count - 1) : 0
            let color = IslandVoiceTranslationSlotView.isProblem(activity) ? IslandVoiceStyle.failed
                : IslandVoiceStyle.color(at: fraction * 0.75, shift: shift)
            canvas.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color.opacity(bar.alpha)))
        }
    }
}
