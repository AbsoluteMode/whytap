import XCTest
@testable import Sidekey

final class VoiceOrbMotionTests: XCTestCase {
    // Equal duty cycle and a 30 Hz microphone, independent of the display rate.
    private func pulses(period: Int, gain: Float, fps: Int = 60) -> (travel: Float, meanEnergy: Float) {
        var motion = VoiceOrbMotion()
        var start = motion.phase
        var total: Float = 0
        for frame in 0...(fps * 4) {
            let sample = frame * 30 / fps
            let level = sample % period < period / 2 ? gain : 0
            motion.advance(level: level, time: Double(frame) / Double(fps))
            if frame == fps { start = motion.phase }
            if frame > fps { total += motion.energy }
        }
        return (motion.phase - start, total / Float(fps * 3))
    }

    func testFasterAccentsIncreaseSpeedAtSimilarVolume() {
        let slow = pulses(period: 12, gain: 0.6)
        let fast = pulses(period: 6, gain: 0.6)
        XCTAssertEqual(fast.meanEnergy, slow.meanEnergy, accuracy: 0.02)
        XCTAssertGreaterThan(fast.travel, slow.travel * 1.8)
    }

    func testLouderAccentsIncreaseEnergyAtSimilarSpeed() {
        let soft = pulses(period: 6, gain: 0.2)
        let loud = pulses(period: 6, gain: 0.8)
        XCTAssertEqual(loud.meanEnergy, soft.meanEnergy * 4, accuracy: 0.01)
        XCTAssertEqual(loud.travel, soft.travel, accuracy: soft.travel * 0.08)
    }

    func testCadenceIsIndependentOfDisplayRate() {
        let reference = pulses(period: 6, gain: 0.6)
        for fps in [30, 120] {
            let result = pulses(period: 6, gain: 0.6, fps: fps)
            XCTAssertEqual(result.travel, reference.travel, accuracy: 0.05)
            XCTAssertEqual(result.meanEnergy, reference.meanEnergy, accuracy: 0.01)
        }
    }

    func testSustainedVoiceDoesNotRetriggerAndSilenceQuicklySettles() {
        var motion = VoiceOrbMotion()
        for frame in 0...6 { motion.advance(level: 0, time: Double(frame) / 60) }
        motion.advance(level: 1, time: 7.0 / 60)
        XCTAssertGreaterThan(motion.accent, 0)
        for frame in 8...60 { motion.advance(level: 1, time: Double(frame) / 60) }
        XCTAssertGreaterThan(motion.energy, 0.99)
        XCTAssertLessThan(motion.accent, 0.001)
        let phase = motion.phase
        for frame in 61...72 { motion.advance(level: 0, time: Double(frame) / 60) }
        XCTAssertLessThan(motion.energy, 0.01)
        XCTAssertGreaterThan(motion.phase, phase)
    }

    func testPhaseIgnoresDuplicateTimesAndBoundsWakeUpStep() {
        var motion = VoiceOrbMotion()
        let start = 800_000_000.0
        motion.advance(level: 0, time: start)
        XCTAssertEqual(motion.phase, 0.21 * .pi)
        for frame in 1...60 {
            let phase = motion.phase
            let time = start + Double(frame) / 60
            motion.advance(level: frame % 8 < 4 ? 1.5 : -1, time: time)
            XCTAssertGreaterThan(motion.phase, phase)
            XCTAssertLessThan(motion.phase - phase, 0.04)
            XCTAssertTrue((0...1).contains(motion.energy))
            XCTAssertTrue((0...1).contains(motion.accent))
            let current = motion.phase
            motion.advance(level: 0, time: time)
            XCTAssertEqual(motion.phase, current)
        }
        let phase = motion.phase
        motion.advance(level: 0, time: start + 3600)
        XCTAssertGreaterThan(motion.phase, phase)
        XCTAssertLessThan(motion.phase - phase, 0.12)
    }
}
