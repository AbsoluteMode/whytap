import Foundation
import XCTest
@testable import Sidekey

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
        LumiSchedule(calendars: ["work"], events: [meeting("Demo", 16), meeting("Call", 16), meeting("Review", 18)])
    }

    func testFirstReadAndNewlyVisibleCalendarsAreSilent() {
        var changes = LumiSignalChanges()
        XCTAssertEqual(changes.update(conflict, through: at(24), now: at(10), calendar: calendar), [])
        var changed = conflict
        changed.calendars.insert("personal")
        changed.events.append(meeting("Lunch", 18))
        XCTAssertEqual(changes.update(changed, through: at(24), now: at(10), calendar: calendar), [])
        changed.events += [meeting("Overnight", 25), meeting("Call", 25)]
        XCTAssertEqual(changes.update(changed, through: at(48), now: at(11), calendar: calendar), [])
    }

    func testMovedMeetingNotifiesOnceAndCorrectionsStayQuiet() throws {
        var changes = LumiSignalChanges()
        var initial = conflict
        initial.events[0] = meeting("Demo", 15)
        XCTAssertTrue(changes.update(initial, through: at(48), now: at(10), calendar: calendar).isEmpty)
        let alert = try XCTUnwrap(changes.update(conflict, through: at(48), now: at(10), calendar: calendar).first)
        XCTAssertTrue(alert.text.contains("16:00"))
        XCTAssertEqual(try JSONDecoder().decode(LumiSignal.self, from: JSONEncoder().encode(alert)), alert)
        changes.delivered(alert.key)
        var renamed = conflict
        renamed.events[0] = .init(id: "Demo", title: "New name", start: at(16), end: at(16, 30))
        renamed.events.reverse()
        XCTAssertTrue(changes.update(renamed, through: at(48), now: at(11), calendar: calendar).isEmpty)
        XCTAssertTrue(changes.update(initial, through: at(48), now: at(12), calendar: calendar).isEmpty)
    }

    func testBusyRetryRequiresLiveConflictAndTimeToAct() {
        var changes = LumiSignalChanges()
        let noConflict = LumiSchedule(calendars: ["work"], events: [meeting("Call", 16)])
        _ = changes.update(noConflict, through: at(48), now: at(10), calendar: calendar)
        let first = changes.update(conflict, through: at(48), now: at(11), calendar: calendar)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(changes.update(conflict, through: at(48), now: at(12), calendar: calendar), first)
        XCTAssertEqual(changes.update(noConflict, through: at(48), now: at(13), calendar: calendar), [])
        XCTAssertEqual(changes.update(conflict, through: at(48), now: at(14), calendar: calendar), first)
        XCTAssertEqual(changes.update(conflict, through: at(48), now: at(15, 59), calendar: calendar), [])
    }

    func testBatchImportMirrorsAndRestoredAccessAreQuiet() {
        var changes = LumiSignalChanges()
        func check(_ schedule: LumiSchedule) -> [LumiSignal] {
            changes.update(schedule, through: at(48), now: at(10), calendar: calendar)
        }
        XCTAssertTrue(check(LumiSchedule()).isEmpty)
        XCTAssertTrue(check(LumiSchedule(calendars: ["work"])).isEmpty)
        XCTAssertTrue(check(conflict).isEmpty)
        var mirrored = conflict
        mirrored.events.insert(.init(id: "A", title: "Demo", start: at(16), end: at(16, 30)), at: 0)
        XCTAssertTrue(check(mirrored).isEmpty)
        XCTAssertTrue(check(LumiSchedule()).isEmpty)
        XCTAssertTrue(check(conflict).isEmpty)
    }

    func testAccessRevokedDuringDeferralAndOldFilterIsNotReused() {
        var changes = LumiSignalChanges()
        let initial = LumiSchedule(calendars: ["work"], events: [meeting("Call", 16)])
        _ = changes.update(initial, through: at(48), now: at(10), calendar: calendar)
        XCTAssertEqual(changes.update(conflict, through: at(48), now: at(11), calendar: calendar).count, 1)
        XCTAssertTrue(changes.update(LumiSchedule(), through: at(48), now: at(12), calendar: calendar).isEmpty)
        XCTAssertTrue(changes.update(conflict, through: at(48), now: at(13), calendar: calendar).isEmpty)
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
        let alert = try XCTUnwrap(schedule.conflicts.first?.signal(now: at(12), calendar: calendar))
        func answer() -> String {
            schedule.answer(about: alert, availability: true, now: at(12), calendar: calendar)
        }
        XCTAssertTrue(answer().contains("16:30 to 18:00"))
        schedule.events += [meeting("New booking", 16, 25), meeting("Tentative", 16, 55, canAlert: false)]
        XCTAssertTrue(answer().contains("17:25 to 18:00"))
        schedule.events.removeAll { $0.id == "Demo" }
        XCTAssertTrue(answer().contains("can’t verify"))
    }

    func testChecklistOnlyWhenLastChildCompletesAndParentStillOpen() {
        let id = UUID(), a = UUID(), b = UUID(), c = UUID()
        func list(_ children: Set<UUID>, open: Set<UUID>) -> LumiSchedule {
            LumiSchedule(checklists: [.init(id: id, title: "Release", children: children, open: open, latestCompletion: at(10))])
        }
        var changes = LumiSignalChanges()
        func check(_ schedule: LumiSchedule) -> [LumiSignal] {
            changes.update(schedule, through: at(48), now: at(10, 5), calendar: calendar)
        }
        XCTAssertTrue(check(list([a, b, c], open: [b])).isEmpty)
        XCTAssertTrue(check(list([a, c], open: [])).isEmpty)
        XCTAssertTrue(check(list([a, b, c], open: [b])).isEmpty)
        XCTAssertEqual(check(list([a, b, c], open: [])).first?.taskID, id)
        XCTAssertTrue(check(LumiSchedule()).isEmpty)
        XCTAssertTrue(check(list([a, b, c], open: [])).isEmpty)
    }

    @MainActor
    func testReplyReadsAgainAndStoppingDiscardsAnOutstandingRead() async throws {
        var schedule = conflict
        let alert = try XCTUnwrap(schedule.conflicts.first?.signal(now: at(12), calendar: calendar))
        var stopRead = false
        var stopped = false
        weak var running: LumiSignals?
        let service = LumiSignals(read: { _ in
            if stopRead { running?.stop() }
            return schedule
        }, watch: { _ in { stopped = true } }, now: { self.at(11) })
        running = service
        service.start { _ in XCTFail("Baseline must be silent"); return true }
        schedule.events.removeAll()
        let answer = await service.reply(to: "а после?", about: alert)
        XCTAssertTrue(answer?.contains("can’t verify") == true)
        let action = await service.reply(to: "Move it to after lunch", about: alert)
        XCTAssertNil(action)
        stopRead = true
        let interrupted = await service.reply(to: "When am I free?", about: alert)
        XCTAssertNil(interrupted)
        XCTAssertTrue(stopped)
        let disabled = await service.reply(to: "Why?", about: alert)
        XCTAssertNil(disabled)
    }
}
