import SwiftUI

/// Only this leaf observes live meeting levels. Keep the timeline running
/// through the last trailing edge, then let the next sound wake it up.
struct EdgeMeetingMeter: View {
    let meter: MeetingRecordingMeter
    let side: IslandPosition
    @State private var flow = EdgeMeetingFlow()

    var body: some View {
        let strength = EdgeMeetingFlow.strength(meter.levels.last, floor: IslandMeetingRecordingSlot.minimumVisibleLevel)
        let idle = strength <= EdgeMeetingFlow.noiseGate && flow.pulses.isEmpty
        let timerX = EdgeRecordingReadout.timerX(for: side)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: idle)) { tick in
            let pulses = flow.pulses
            Canvas { context, size in
                guard !pulses.isEmpty else { return }
                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    for pulse in pulses {
                        pulse.draw(in: layer, size: size, side: side)
                    }

                    // Attenuate only the strands behind the digits, leaving the glass intact.
                    layer.blendMode = .destinationOut
                    layer.translateBy(x: timerX, y: size.height / 2)
                    layer.scaleBy(x: 1, y: 0.45)
                    let veil = Gradient(colors: [.black.opacity(0.85), .black.opacity(0.64), .clear])
                    layer.fill(Path(ellipseIn: CGRect(x: -25, y: -25, width: 50, height: 50)),
                               with: .radialGradient(veil, center: .zero, startRadius: 9, endRadius: 25))
                }
            }
            .transaction { $0.animation = nil }
            .onChange(of: tick.date, initial: true) { _, _ in
                if !idle { flow.advance(strength: strength, at: ProcessInfo.processInfo.systemUptime) }
            }
        }
    }
}

private extension EdgeMeetingFlow.Pulse {
    static let glow = Gradient(stops: [
        .init(color: Color(red: 1, green: 0.77, blue: 0.5), location: 0),
        .init(color: Color(red: 1, green: 0.31, blue: 0.12).opacity(0.56), location: 0.18),
        .init(color: Color.red.opacity(0.14), location: 0.55),
        .init(color: .clear, location: 1)
    ])

    func draw(in context: GraphicsContext, size: CGSize, side: IslandPosition) {
        for strand in Self.strands.indices {
            let speed = 1 + 0.08 * abs(sin(Double(strand) * 2.4 + seed))
            let head = front * speed
            let tail = back * speed
            let start = max(0, tail)
            let end = min(1, head)
            guard end > start else { continue }
            func point(_ u: Double, _ across: Double) -> CGPoint {
                Self.point(progress: u, across: across, side: side, size: size)
            }

            // Move both the glints and the ends in the same coordinate system.
            // Clipping at the panel boundary must never stretch the gradient.
            let fade = min(0.11, (head - tail) * 0.37)
            let period = 0.56 + Double(strand) * 0.034
            let tip = head - 0.5 * fade
            let count = max(4, Int(ceil((end - start) * 72)))
            var path = Path()
            var stops: [Gradient.Stop] = []
            stops.reserveCapacity(count + 1)
            for step in 0...count {
                let fraction = Double(step) / Double(count)
                let u = start + (end - start) * fraction
                let p = point(u, across(u, strand: strand, vertical: side.horizontal))
                if step == 0 { path.move(to: p) } else { path.addLine(to: p) }

                let distance = abs((tip - u).remainder(dividingBy: period))
                let heat = max(0, 1 - distance / 0.09)
                let edge = min(1, (u - tail) / fade, (head - u) / (fade * 0.66))
                let color = Color(red: 0.92 + 0.08 * heat, green: 0.08 + 0.85 * heat * heat,
                                  blue: 0.16 + 0.63 * heat * heat)
                stops.append(.init(color: color.opacity(max(0, edge)), location: CGFloat(fraction)))
            }
            let ink = GraphicsContext.Shading.linearGradient(Gradient(stops: stops),
                                                             startPoint: point(start, 0.5), endPoint: point(end, 0.5))
            let gain = Self.strands[strand].power * (0.5 + 0.65 * energy)
            var layer = context
            for (width, opacity) in [(3.8, 0.04), (1.8, 0.09), (0.9, 0.19), (0.47, 0.46), (0.27, 0.68)] {
                layer.opacity = gain * opacity
                layer.stroke(path, with: ink, lineWidth: CGFloat(width))
            }

            // Only draw the glints still visible, even during a long uninterrupted phrase.
            var glint = tip - max(0, ceil((tip - 1.1) / period)) * period
            while glint > max(-0.1, tail) {
                let center = point(glint, across(glint, strand: strand, vertical: side.horizontal))
                let spot = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
                layer.opacity = gain * min(1, (glint - tail) / fade)
                layer.fill(Path(ellipseIn: spot),
                           with: .radialGradient(Self.glow, center: center, startRadius: 0, endRadius: 6))
                glint -= period
            }
        }
    }
}

/// Pause remains visible on the resting light even with Reduce Motion.
struct EdgeMeetingPauseMark: View {
    let side: IslandPosition

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            if !side.horizontal { context.rotate(by: .degrees(90)) }
            if side == .left || side == .bottom { context.scaleBy(x: 1, y: -1) }
            let light = CGRect(x: -15, y: -2, width: 30, height: 4)
            context.fill(Path(roundedRect: light, cornerRadius: 2), with: .color(.orange))
            for x: CGFloat in [-3.5, 0.5] {
                let bar = CGRect(x: x, y: 0, width: 3, height: 8)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.orange))
            }
        }
        .frame(width: 30, height: 30)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
