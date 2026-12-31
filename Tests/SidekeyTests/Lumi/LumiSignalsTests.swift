import Foundation
import XCTest
@testable import Sidekey

private extension LumiSignals {
    func reply(to text: String, about signal: LumiSignal) async -> String? {
        guard let query = Self.query(to: text, about: signal) else { return nil }
        return await reply(query)
    }
}

final class LumiSignalsTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60))
    }

    private func meeting(_ name: String, _ hour: Int, _ minute: Int = 0, duration: Int = 30,
                         canAlert: Bool = true) -> LumiSchedule.Event {
        let start = at(hour, minute)
        return .init(id: name, title: name, start: start, end: start.addingTimeInterval(TimeInterval(duration * 60)),
                     canAlert: canAlert)
    }

    private var conflict: LumiSchedule {
        LumiSchedule(events: [meeting("Demo", 16), meeting("Call", 16), meeting("Review", 18)])
    }

    func testAdjacentMeetingsCopiesAndNonBlockingAlerts() {
        let one = meeting("Demo", 16)
        let two = meeting("Call", 16, 30)
        var schedule = LumiSchedule(events: [one, one, two, meeting("Tentative", 16, canAlert: false)])
        XCTAssertTrue(schedule.conflicts.isEmpty)
        schedule.events += [meeting("Interview", 16), meeting("Review", 16)]
        XCTAssertEqual(schedule.conflicts.count, 1)
    }

    func testAvailabilityUsesLatestBusyIntervalsAndNoStaleAnswer() throws {
        var schedule = conflict
        let alert = try XCTUnwrap(schedule.conflicts.first.map { LumiSignal(key: $0.key, text: "Overlap", conflictAt: $0.start) })
        func answer() -> String {
            schedule.answer(about: alert, availability: true, now: at(12), calendar: calendar)
        }
        XCTAssertTrue(answer().contains("16:30 to 18:00"))
        schedule.events += [meeting("New booking", 16, 25), meeting("Tentative", 16, 55, canAlert: false)]
        XCTAssertTrue(answer().contains("17:25 to 18:00"))
        schedule.events.removeAll { $0.id == "Demo" }
        XCTAssertTrue(answer().contains("can’t verify"))
    }

    @MainActor
    func testNamedMeetingFollowUpStaysLocalEvenWhenTheCalendarChanged() async throws {
        var schedule = conflict
        schedule.events[0] = meeting("Встреча с Иваном", 16)
        let alert = try XCTUnwrap(schedule.conflicts.first.map { LumiSignal(key: $0.key, text: "Overlap", conflictAt: $0.start) })
        let service = LumiSignals(read: { _, id in
            XCTAssertNil(id)
            return schedule
        }, now: { self.at(11) })
        let question = "А когда я свободен после встречи с Иваном?"
        let answer = await service.reply(to: question, about: alert)
        XCTAssertEqual(answer, schedule.answer(about: alert, availability: true, now: at(11), calendar: .current))
        let existing = await service.reply(to: "When am I free after that?", about: alert)
        XCTAssertEqual(existing, answer)
        schedule.events.removeAll()
        let stale = await service.reply(to: question, about: alert)
        XCTAssertTrue(stale?.contains("couldn’t match") == true)
    }

    @MainActor
    func testOnlyAnExplicitRequestReadsTheReferencedSource() async throws {
        let taskID = UUID()
        var requests: [UUID?] = []
        var work = LumiSchedule.Checklist(id: taskID, title: "Demo", children: [UUID(), UUID()],
                                         open: [], latestCompletion: at(9))
        let saved = LumiSignal(key: try XCTUnwrap(work.key), text: "Saved", taskID: taskID)
        let service = LumiSignals(read: { _, id in
            requests.append(id)
            return LumiSchedule(checklists: [work])
        }, now: { self.at(11) })
        await Task.yield()
        let unrelated = await service.reply(to: "Explain a word", about: saved)
        XCTAssertNil(unrelated)
        XCTAssertTrue(requests.isEmpty)
        let first = await service.reply(to: "Why?", about: saved)
        XCTAssertTrue(first?.contains("Demo") == true)
        work = .init(id: taskID, title: "Demo", children: work.children, open: work.children, latestCompletion: nil)
        let second = await service.reply(to: "Why?", about: saved)
        XCTAssertTrue(second?.contains("changed") == true)
        XCTAssertEqual(requests, [taskID, taskID])
    }

    @MainActor
    func testReplyReadsAgainAndCancellationDiscardsAnOutstandingRead() async throws {
        var schedule = conflict
        let overlap = try XCTUnwrap(schedule.conflicts.first)
        let alert = LumiSignal(key: overlap.key, text: "Overlap", conflictAt: overlap.start)
        var cancel = false
        let service = LumiSignals(read: { _, id in
            XCTAssertNil(id)
            if cancel { withUnsafeCurrentTask { $0?.cancel() } }
            return schedule
        }, now: { self.at(11) })
        schedule.events.removeAll()
        let answer = await service.reply(to: "а после?", about: alert)
        XCTAssertTrue(answer?.contains("can’t verify") == true)
        let action = await service.reply(to: "Move it to after lunch", about: alert)
        XCTAssertNil(action)
        cancel = true
        let interrupted = await Task { await service.reply(to: "When am I free?", about: alert) }.value
        XCTAssertNil(interrupted)
    }
}
