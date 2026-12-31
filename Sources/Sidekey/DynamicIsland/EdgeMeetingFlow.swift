import Foundation

/// Both sources use the same normalized dB scale. Separate attack and
/// release thresholds keep background noise from switching colors at 30 Hz.
struct EdgeMeetingTint {
    private var micOn = false
    private var systemOn = false
    private(set) var mix: Double?

    mutating func update(_ level: MeetingRecorderAudioLevel) {
        micOn = level.mic >= (micOn ? 0.16 : 0.22)
        systemOn = level.system >= (systemOn ? 0.16 : 0.22)
        guard micOn || systemOn else { mix = nil; return }
        let target = !micOn ? 1.0 : !systemOn ? 0.0 : level.system / (level.mic + level.system)
        let old = mix ?? target
        let next = old + 0.4 * (target - old)
        mix = abs(next - target) < 0.005 ? target : next
    }
}

/// Distances are in panel lengths. The leading and trailing ends of each
/// phrase share a clock, even after the recorder has fallen silent.
struct EdgeMeetingFlow {
    struct Pulse {
        var front: Double = 0
        var back: Double = -0.06
        var energy: Double
        var tint: Double = 0
        let seed: Double
    }

    static let noiseGate = 0.04
    private(set) var pulses: [Pulse] = []
    private var emitting = false
    private var lastTime: TimeInterval?
    private var lastSound: TimeInterval?
    private var lastRise: TimeInterval?
    private var seed = 0.0
    private var baseline = 0.0
    private var armed = true
    private var pace = 0.0
    private var speed = 1.2

    /// The recorder maps -60...0 dBFS into 0...1 and pads silence with its floor.
    /// Let ordinary speech reach full brightness at -15 dBFS (0.75).
    static func strength(_ level: Double?, floor: Double) -> Double {
        guard let level, level.isFinite, level > floor else { return 0 }
        return min(1, (level - floor) / (0.75 - floor))
    }

    mutating func advance(strength: Double, at time: TimeInterval, tint: Double? = nil) {
        guard time.isFinite else { return }
        let delta = time - (lastTime ?? (time - 1 / 30))
        guard delta > 0 else { return }
        if delta > 1 { self = Self() }
        lastTime = time
        let dt = min(delta, 0.06)
        let active = strength > Self.noiseGate
        let level = active ? strength : 0
        updatePace(level, at: time, dt: dt)
        if active {
            if !emitting {
                if time - (lastSound ?? -.infinity) > 0.16 {
                    seed = (time + 2.4).truncatingRemainder(dividingBy: 2 * .pi)
                }
                pulses.append(Pulse(energy: level, seed: seed))
            }
            lastSound = time
        }
        emitting = active

        let distance = speed * dt
        for i in pulses.indices {
            pulses[i].front += distance
            if emitting && i == pulses.count - 1 {
                // A trailing phrase keeps its own color as it leaves the panel.
                if let tint { pulses[i].tint = tint }
                let energy = pulses[i].energy
                pulses[i].energy += (level - energy) * (1 - exp(-dt / (level > energy ? 0.08 : 0.23)))
            } else {
                pulses[i].back += distance
            }
        }
        pulses.removeAll { $0.back >= 1 }
    }

    /// Time the rises in the level envelope, so a sustained loud sound
    /// brightens the strands without constantly accelerating them.
    private mutating func updatePace(_ level: Double, at time: TimeInterval, dt: Double) {
        baseline += (level - baseline) * (1 - exp(-dt / 0.22))
        let gap = time - (lastRise ?? -.infinity)
        if gap > 0.8 { pace = 0 }
        if level - baseline < 0.025 { armed = true }
        if armed && gap > 0.125 && level - baseline > 0.08 {
            pace = min(1, max(0, (1 / gap - 1.05) / 4.7))
            lastRise = time
            armed = false
        }
        speed += (1.09 + 0.81 * pace - speed) * (1 - exp(-dt / 0.24))
    }
}

extension EdgeMeetingFlow.Pulse {
    /// SwiftUI's canvas origin is top left. Only the artwork changes axes.
    static func point(progress: Double, across: Double, side: IslandPosition, size: CGSize) -> CGPoint {
        let along = (side == .right || side == .bottom) ? 1 - progress : progress
        let x = side.horizontal ? across : along
        let y = side.horizontal ? along : across
        return CGPoint(x: size.width * x, y: size.height * y)
    }

    func across(_ position: Double, strand: Int, vertical: Bool) -> Double {
        let index = Double(strand)
        let phase = seed + index * 2.4
        let width = vertical ? 1.38 : 1.0
        let offset = Self.strands[strand].offset + 1.9 * sin(phase * 1.7)
        let swing = (13 - abs(offset)) * (1 + 0.21 * cos(phase))
        let t = (position - front * 0.21) * (10.5 + 2.3 * cos(phase)) / width
        let wave = 0.71 * sin(t + phase) + 0.38 * sin(0.61 * t + index + seed)
            + 0.23 * sin(1.57 * t + 1.3 * phase)
        let bend = offset + swing * wave + 3.7 * sin(0.36 * t + seed - index)
        let emergence = min(1, position / 0.29)
        let spread = 0.62 + 0.38 * emergence * emergence * (3 - 2 * emergence)
        return 0.5 + spread * (0.377 + 0.085 * energy) * tanh(bend / 11.9)
    }

    static let strands: [(offset: Double, power: Double)] = [
        (-8.0, 0.86), (7.7, 0.79), (-4.7, 0.56), (5.4, 0.46),
        (0.0, 0.42), (-7.2, 0.28), (6.3, 0.25)
    ]
}
