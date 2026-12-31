import Foundation
import XCTest
@testable import Sidekey

final class EdgeMeetingFlowTests: XCTestCase {
    func testTintIgnoresNoiseAndBlendsOnlyActiveSources() throws {
        var tint = EdgeMeetingTint()
        tint.update(.init(mic: 0.19, system: 0.21))
        XCTAssertNil(tint.mix)
        tint.update(.init(mic: 0.6, system: 0))
        tint.update(.init(mic: 0.19, system: 0.19))
        XCTAssertEqual(tint.mix, 0)
        for (mic, system, target) in [(0.6, 0.6, 0.5), (0.75, 0.25, 0.25), (0, 0.6, 1), (0.6, 0, 0)] {
            var previous = try XCTUnwrap(tint.mix)
            for frame in 1...12 {
                tint.update(.init(mic: mic, system: system))
                let value = try XCTUnwrap(tint.mix)
                XCTAssertLessThanOrEqual(abs(value - target), abs(previous - target))
                XCTAssertLessThanOrEqual(abs(value - previous), 0.4)
                if frame == 6 { XCTAssertEqual(value, target, accuracy: 0.05) }
                previous = value
            }
            XCTAssertEqual(previous, target)
        }
        tint.update(.silent)
        XCTAssertNil(tint.mix)
        tint.update(.init(mic: 0, system: 0.6))
        XCTAssertEqual(tint.mix, 1)
    }

    func testOutgoingPulseKeepsItsColorWhileTheNextPhraseStarts() {
        var flow = EdgeMeetingFlow()
        flow.advance(strength: 0.7, at: 0, tint: 0.5)
        flow.advance(strength: 0.7, at: 0.04, tint: 1)
        flow.advance(strength: 0, at: 0.08)
        flow.advance(strength: 0.7, at: 0.12, tint: 0)
        XCTAssertEqual(flow.pulses.map(\.tint), [1, 0])
    }

    func testSilenceAndInvalidSamplesStayStill() throws {
        var flow = EdgeMeetingFlow()
        for level: Double? in [nil, .nan, .infinity, -.infinity, -1, 0, 0.1] {
            XCTAssertEqual(EdgeMeetingFlow.strength(level, floor: 0.1), 0)
        }
        XCTAssertEqual(EdgeMeetingFlow.strength(0.425, floor: 0.1), 0.5, accuracy: 0.001)
        XCTAssertEqual(EdgeMeetingFlow.strength(1.2, floor: 0.1), 1)
        flow.advance(strength: 0, at: 0)
        flow.advance(strength: 0.01, at: 0.1)
        XCTAssertTrue(flow.pulses.isEmpty)

        flow.advance(strength: 1, at: 0.2)
        let front = try XCTUnwrap(flow.pulses.first).front
        for time: Double in [.nan, .infinity, 0.2, 0.1] {
            flow.advance(strength: 0, at: time)
            XCTAssertEqual(flow.pulses.first?.front, front)
        }
        flow.advance(strength: 0, at: 10)
        XCTAssertTrue(flow.pulses.isEmpty)
    }

    func testSingleTickCrossesThePanelAndDrainsInSilence() throws {
        var flow = EdgeMeetingFlow()
        flow.advance(strength: 0.7, at: 0)
        var previous = try XCTUnwrap(flow.pulses.first)
        XCTAssertLessThan(previous.front, 1)
        for frame in 1...60 {
            flow.advance(strength: 0, at: Double(frame) / 30)
            guard let pulse = flow.pulses.first else { break }
            XCTAssertGreaterThan(pulse.front, previous.front)
            XCTAssertGreaterThan(pulse.back, previous.back)
            XCTAssertLessThan(pulse.back, 1)
            previous = pulse
        }
        XCTAssertGreaterThanOrEqual(previous.front, 1)
        XCTAssertTrue(flow.pulses.isEmpty)
    }

    func testFlowTravelsInwardFromEachScreenEdge() {
        let size = CGSize(width: 90, height: 32)
        func point(_ side: IslandPosition, _ progress: Double) -> CGPoint {
            EdgeMeetingFlow.Pulse.point(progress: progress, across: 0.25, side: side, size: size)
        }
        XCTAssertEqual(point(.left, 0), CGPoint(x: 0, y: 8))
        XCTAssertEqual(point(.left, 1), CGPoint(x: 90, y: 8))
        XCTAssertEqual(point(.right, 0), point(.left, 1))
        XCTAssertEqual(point(.right, 1), point(.left, 0))
        XCTAssertEqual(point(.top, 0), CGPoint(x: 22.5, y: 0))
        XCTAssertEqual(point(.top, 1), CGPoint(x: 22.5, y: 32))
        XCTAssertEqual(point(.bottom, 0), point(.top, 1))
        XCTAssertEqual(point(.bottom, 1), point(.top, 0))
    }

    func testSpeechResumesBehindTheOutgoingTailAndOnlyNewPhrasesChangeCurves() throws {
        var flow = EdgeMeetingFlow()
        flow.advance(strength: 0.7, at: 0)
        let first = try XCTUnwrap(flow.pulses.first)
        flow.advance(strength: 0, at: 0.05)
        flow.advance(strength: 0.4, at: 0.10)
        XCTAssertEqual(flow.pulses.count, 2)
        let tail = try XCTUnwrap(flow.pulses.first)
        let next = try XCTUnwrap(flow.pulses.last)
        XCTAssertGreaterThan(tail.back, first.back)
        XCTAssertGreaterThan(tail.front, next.front)
        XCTAssertEqual(next.seed, first.seed)
        for frame in 3...7 { flow.advance(strength: 0, at: Double(frame) / 20) }
        flow.advance(strength: 0.4, at: 0.4)
        XCTAssertNotEqual(try XCTUnwrap(flow.pulses.last).seed, first.seed)
    }

    func testFrequentAccentsSpeedUpTheFlowWhileLoudnessStrengthensTheLines() throws {
        func phrase(_ level: (Int) -> Double) throws -> EdgeMeetingFlow.Pulse {
            var flow = EdgeMeetingFlow()
            flow.advance(strength: level(0), at: 0)
            let seed = try XCTUnwrap(flow.pulses.first).seed
            for frame in 1...60 { flow.advance(strength: level(frame), at: Double(frame) / 30) }
            XCTAssertEqual(flow.pulses.count, 1)
            let pulse = try XCTUnwrap(flow.pulses.first)
            XCTAssertEqual(pulse.seed, seed)
            return pulse
        }
        let quiet = try phrase { _ in 0.2 }
        let loud = try phrase { _ in 0.9 }
        let accented = try phrase { $0 % 6 < 3 ? 0.9 : 0.2 }
        XCTAssertGreaterThan(accented.front, loud.front)
        XCTAssertEqual(loud.front, quiet.front, accuracy: 0.001)
        XCTAssertGreaterThan(loud.energy, quiet.energy)
        for vertical in [false, true] {
            for strand in EdgeMeetingFlow.Pulse.strands.indices {
                let a = quiet.across(0.5, strand: strand, vertical: vertical)
                let b = loud.across(0.5, strand: strand, vertical: vertical)
                XCTAssertGreaterThan(abs(b - 0.5), abs(a - 0.5))
                XCTAssertTrue((0...1).contains(b))
            }
        }
    }
}
