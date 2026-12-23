import SwiftUI

/// The mode shortcut is a readout. It never acquires focus from the editor,
/// even when it appears over an active recording or beside a notification.
struct EdgeModeReadout: View, Animatable {
    let mode: TranscriptionMode
    var position: CGFloat
    var accent: TranscriptionMode? = nil

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    private var width: CGFloat { EdgeFeedback.modeWidth / 2 }

    var body: some View {
        let t = min(1, max(0, position))
        let highlight = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 0) {
            label(.fast, strength: 1 - t, color: Color(red: 1, green: 0.81, blue: 0.46))
            label(.smart, strength: t, color: Color(red: 0.78, green: 0.72, blue: 1))
        }
        .background(alignment: .leading) {
            highlight
                .fill(.white.opacity(0.13))
                .overlay {
                    highlight.fill(Color(red: 0.98, green: 0.65, blue: 0.26).opacity(0.13 * (1 - t)))
                    highlight.fill(Color(red: 0.56, green: 0.44, blue: 1).opacity(0.24 * t))
                    highlight.strokeBorder(.white.opacity(0.15), lineWidth: 0.6)
                }
                .frame(width: width, height: 28)
                .offset(x: width * t)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drop mode \(IslandDropModeControl.label(for: mode))")
    }

    private func label(_ choice: TranscriptionMode, strength: CGFloat, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: choice == .fast ? "bolt.fill" : IslandDropModeControl.systemImage(for: choice))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .overlay {
                    Image(systemName: choice == .fast ? "bolt.fill" : IslandDropModeControl.systemImage(for: choice))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(1 - strength))
                }
                .modifier(EdgeModeAccent(mode: choice, active: accent == choice, tint: color))
            Text(IslandDropModeControl.label(for: choice))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
        .opacity(0.6 + 0.4 * strength)
        .frame(width: width, height: 28)
    }
}

/// One short response at the selected symbol. Its layout never grows, so
/// neither the text nor the other half of the switch moves with the effect.
private struct EdgeModeAccent: ViewModifier {
    let mode: TranscriptionMode
    let active: Bool
    let tint: Color

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: active) { symbol, phase in
            let light = pulse(phase, start: 0.12, peak: 0.34, end: mode == .fast ? 0.75 : 0.92)
            symbol
                .brightness(0.26 * light)
                .scaleEffect(1 + (mode == .fast ? 0.26 : 0.16) * light)
                .background {
                    if light > 0 {
                        Circle()
                            .fill(RadialGradient(colors: [tint.opacity(0.54 * light), .clear],
                                                 center: .center, startRadius: 0, endRadius: 14))
                            .frame(width: 28, height: 28)
                    }
                }
                .overlay {
                    if phase < 1 {
                        if mode == .fast {
                            strike(phase)
                        } else {
                            star(pulse(phase, start: 0.16, peak: 0.41, end: 0.76), size: 7, x: 7, y: -8)
                            star(pulse(phase, start: 0.38, peak: 0.64, end: 1), size: 5, x: -8, y: 7)
                        }
                    }
                }
        } keyframes: { _ in
            if active {
                MoveKeyframe(CGFloat.zero)
                LinearKeyframe(CGFloat(1), duration: 0.46)
            } else {
                MoveKeyframe(CGFloat(1))
            }
        }
    }

    private nonisolated func pulse(_ t: CGFloat, start: CGFloat, peak: CGFloat, end: CGFloat) -> CGFloat {
        let v = max(0, min((t - start) / (peak - start), (end - t) / (end - peak)))
        return v * v * (3 - 2 * v)
    }

    private nonisolated func strike(_ t: CGFloat) -> some View {
        // Trace a single fine filament from the upper tip through the bolt.
        Path { path in
            path.move(to: CGPoint(x: 22, y: 1))
            path.addLine(to: CGPoint(x: 16, y: 5))
            path.addLine(to: CGPoint(x: 19, y: 5))
            path.addLine(to: CGPoint(x: 11, y: 15))
            path.addLine(to: CGPoint(x: 17, y: 13))
            path.addLine(to: CGPoint(x: 8, y: 23))
            path.addLine(to: CGPoint(x: 11, y: 23))
            path.addLine(to: CGPoint(x: 5, y: 27))
        }
        .trim(from: min(1, max(0, (t - 0.32) / 0.32)), to: min(1, max(0, (t - 0.12) / 0.25)))
        .stroke(.white, style: StrokeStyle(lineWidth: 0.95, lineCap: .round, lineJoin: .round))
        .frame(width: 28, height: 28)
        .shadow(color: tint, radius: 1.5)
    }

    private nonisolated func star(_ light: CGFloat, size: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Image(systemName: "sparkle")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white)
            .shadow(color: tint, radius: 1.5)
            .scaleEffect(light)
            .opacity(light)
            .offset(x: x, y: y)
    }
}

/// Move the contents within a fixed, click-through panel. Its final bounds
/// are reserved from the first frame; the window never chases the animation.
struct EdgeStatusSlide: ViewModifier, Animatable {
    private static let travel: CGFloat = 18
    let side: IslandPosition
    var progress: CGFloat

    /// Keep a transparent margin on the travel axis so the leading edge
    /// keeps its rounded corners throughout the entrance and exit.
    static func panelFrame(for target: CGRect, from side: IslandPosition) -> CGRect {
        target.insetBy(dx: side.horizontal ? 0 : -travel, dy: side.horizontal ? -travel : 0)
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var offset: CGSize {
        let travel = (1 - min(1, max(0, progress))) * Self.travel
        switch side {
        case .left: return CGSize(width: -travel, height: 0)
        case .right: return CGSize(width: travel, height: 0)
        case .top: return CGSize(width: 0, height: -travel)
        case .bottom: return CGSize(width: 0, height: travel)
        case .notch: return .zero
        }
    }

    func body(content: Content) -> some View {
        content
            .opacity(min(1, max(0, progress)))
            .offset(offset)
    }
}
