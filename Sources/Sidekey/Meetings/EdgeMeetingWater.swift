import SwiftUI

/// Both surfaces and the reflection follow the same clock, even when the
/// prompt is recreated on another display partway through a countdown.
struct EdgeMeetingWater: View, Animatable {
    var progress: Double
    let reduced: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let wave = EdgeMeetingWave(progress: progress, reduced: reduced)
        let reflection = UnitPoint(x: 0.5 + 0.34 * cos(wave.phase * 0.75), y: wave.level)
        let shade = Color(red: 0.025, green: 0.055, blue: 0.19).opacity(0.27)
        let blue = Color(red: 0.06, green: 0.48, blue: 0.99)
        let iris = Color(red: 0.51, green: 0.46, blue: 1)
        let ice = Color(red: 0.33, green: 0.90, blue: 1)
        ZStack {
            EdgeMeetingWave(progress: progress, reduced: reduced, rear: true)
                .fill(LinearGradient(colors: [blue.opacity(0.36), iris.opacity(0.29)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .stroke(ice.opacity(0.10), lineWidth: 0.55)
            wave
                .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.59, blue: 1).opacity(0.64),
                                              Color(red: 0.10, green: 0.19, blue: 0.65).opacity(0.56)],
                                     startPoint: UnitPoint(x: 0.5, y: wave.level - 0.075),
                                     endPoint: UnitPoint(x: 0.5, y: 1.05)))
                .fill(RadialGradient(colors: [iris.opacity(0.55), .clear], center: .bottomTrailing,
                                     startRadius: 0, endRadius: 128))
                .fill(RadialGradient(colors: [ice.opacity(0.08), .clear], center: reflection,
                                     startRadius: 0, endRadius: 23))
                .fill(LinearGradient(stops: [.init(color: .clear, location: 0.72),
                                             .init(color: ice.opacity(0.16), location: 0.95),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            wave
                .stroke(RadialGradient(colors: [.white.opacity(0.84), ice.opacity(0.34)],
                                       center: reflection, startRadius: 0, endRadius: 44), lineWidth: 0.75)
                .mask {
                    // Soften the reflection only where it crosses the letters.
                    let soft = Color.white.opacity(0.10)
                    LinearGradient(stops: [.init(color: .white, location: 0.20), .init(color: soft, location: 0.33),
                                           .init(color: soft, location: 0.67), .init(color: .white, location: 0.80)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .overlay(LinearGradient(colors: [.clear, shade, shade, .clear], startPoint: .top, endPoint: .bottom))
    }
}

struct EdgeMeetingWave: Shape {
    let level: Double
    let phase: Double
    private let amplitude: Double
    private let rear: Bool

    init(progress: Double, reduced: Bool, rear: Bool = false) {
        level = 1 - min(1, max(0, progress))
        phase = reduced ? 0.8 : level * 3.75 * 2 * .pi
        // Flatten at the rim so a full or empty capsule has no stray crests.
        amplitude = min(reduced ? 0.04 : 0.0975, min(level, 1 - level) * 0.65)
        self.rear = rear
    }

    func surface(at fraction: Double) -> Double {
        let angle = fraction * 2 * .pi
        let ripple = rear
            ? 0.67 * sin(angle - phase * 0.72 + 1) + 0.18 * sin(angle * 2 + phase * 0.78) - 0.35
            : 0.80 * sin(angle + phase) + 0.20 * sin(angle * 2 - phase * 0.63 + 1)
        return level + amplitude * ripple
    }

    func path(in rect: CGRect) -> Path {
        guard level < 1 else { return Path() }
        var path = Path()
        // Close outside the clip so only the waterline catches the light.
        path.move(to: CGPoint(x: rect.minX - 1, y: rect.maxY + 1))
        for step in 0...40 {
            let x = Double(step) / 40
            path.addLine(to: CGPoint(x: rect.minX - 1 + x * (rect.width + 2),
                                     y: rect.minY + surface(at: x) * rect.height))
        }
        path.addLine(to: CGPoint(x: rect.maxX + 1, y: rect.maxY + 1))
        path.closeSubpath()
        return path
    }
}
