import Foundation

/// Per-take motion while listening. The input is gated, normalized microphone amplitude.
struct VoiceOrbMotion {
    private(set) var phase: Float = 0.21 * .pi
    private(set) var energy: Float = 0
    private(set) var accent: Float = 0

    private var lastTime: TimeInterval?
    private var pendingFrames = 0.0
    private var lastLevel: Float = 0
    private var envelope: Float = 0
    private var speed: Float = 0.55
    private var beat: Float = 0

    private var contour: Float = 0
    private var previousContour: Float = 0
    private var peak: Float = 0
    private var trough: Float = 0
    private var age = 26
    private var intervals: [Int] = []

    init() {}

    mutating func advance(level: Float, time: TimeInterval) {
        guard time.isFinite else { return }
        let sample = level.isFinite ? min(1, max(0, level)) : 0
        guard let previousTime = lastTime else {
            lastTime = time
            lastLevel = sample
            step(sample)
            return
        }
        guard time > previousTime else { return }
        lastTime = time
        let elapsed = min(time - previousTime, 0.05)
        phase += Float(elapsed) * speed * 0.776

        // Keep the 60 Hz reference filters and onset windows independent of display rate.
        // On slower displays, hold the old meter reading up to the newest frame.
        pendingFrames += elapsed * 60
        let frames = Int(pendingFrames.rounded())
        pendingFrames -= Double(frames)
        for index in 0..<frames {
            step(index == frames - 1 ? sample : lastLevel)
        }
        lastLevel = sample
    }

    private mutating func step(_ level: Float) {
        envelope += (level - envelope) * (level > envelope ? 0.39 : 0.53)
        energy += (envelope - energy) * 0.51

        if detectsOnset(level) {
            if age < 26 {
                if intervals.count == 3 { intervals.removeFirst() }
                intervals.append(age)
            }
            beat = 1
            age = 0
        }
        if age > 24 { intervals.removeAll(keepingCapacity: true) }

        // Closely spaced rises increase speed. Let that boost fade during a pause.
        let count = Float(intervals.count)
        let period = intervals.isEmpty ? 16 : Float(intervals.reduce(0, +)) / count
        let cadence = min(1, max(0, (16 - period) / 6))
        let confidence = min(1, count / 3)
        let fade = min(1, max(0, Float(19 - age) / 7))
        let target = 0.43 + 0.42 * min(1, envelope * 6) + 0.52 * beat
            + 1.65 * cadence * confidence * fade
        speed += (target - speed) * 0.20
        accent += (min(1, max(0, (beat - 0.10) * 1.3)) - accent) * 0.21
        age += 1
        beat *= 0.784
    }

    private mutating func detectsOnset(_ level: Float) -> Bool {
        let twoFramesAgo = previousContour
        previousContour = contour
        contour += (level - contour) * 0.80
        peak = max(contour, peak * 0.944)

        // The 30 Hz meter smooths short rises. Compare to the local trough
        // and to the preceding meter interval, allowing roughly 115 ms
        // between accents to avoid counting the same vowel twice.
        guard age >= 7 else {
            trough = contour
            return false
        }
        trough = min(trough, contour)
        guard contour > max(0.03, peak * 0.16),
              contour > max(trough * 1.22, trough + peak * 0.09),
              contour > twoFramesAgo * 1.09 else { return false }
        trough = contour
        return true
    }
}
