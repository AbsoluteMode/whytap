import Foundation
import XCTest
@testable import Sidekey

final class LumiConversationTests: XCTestCase {
    func testOnlyVisibleMessagesAreReadAndSignalsDeduplicate() {
        var thread = LumiConversation()
        let source = LumiSignal(key: "a", text: "New conflict")
        let alert = LumiMessage(.lumi, source.text, signal: source)
        let answer = LumiMessage(.lumi, "A later reply")
        XCTAssertTrue(thread.append(alert))
        XCTAssertFalse(thread.append(LumiMessage(.lumi, "Renamed", signal: source)))
        thread.append(LumiMessage(.user, "And after?"))
        thread.append(answer)
        XCTAssertEqual(thread.unreadCount, 2)
        thread.read([answer.id])
        XCTAssertEqual(thread.firstUnread, alert.id)
        thread.read([alert.id])
        XCTAssertEqual(thread.unreadCount, 0)
        XCTAssertNil(thread.firstUnread)
    }

    func testReplyFollowsQuotedSignalEvenWhenAnotherMessageArrives() {
        var thread = LumiConversation()
        let signal = LumiSignal(key: "a", text: "First")
        let alert = LumiMessage(.lumi, signal.text, signal: signal)
        thread.append(alert)
        let reply = LumiMessage(.lumi, "Free at four", replyTo: alert.id)
        thread.append(reply)
        thread.append(LumiMessage(.lumi, "Other", signal: LumiSignal(key: "b", text: "Other")))
        XCTAssertEqual(thread.signal(for: reply.id), signal)
        XCTAssertNil(thread.signal(for: UUID()))
        XCTAssertTrue(thread.context(for: "route", endingAt: reply.id).isEmpty)
    }

    func testLongReplyChainKeepsItsLocalSourceAndUnansweredQuestionsStayPrivate() {
        var chat = LumiConversation()
        let source = LumiSignal(key: "calendar", text: "Overlap")
        var row = LumiMessage(.lumi, source.text, signal: source)
        chat.append(row)
        for _ in 0..<20 {
            row = LumiMessage(.lumi, "Reply", replyTo: row.id)
            chat.append(row)
        }
        XCTAssertEqual(chat.signal(for: row.id), source)
        let localQuestion = LumiMessage(.user, "When am I free?", localSource: row.id)
        chat.append(localQuestion)
        XCTAssertEqual(chat.signal(for: localQuestion.id), source)
        let newTopic = LumiMessage(.user, "New topic", replyTo: row.id)
        chat.append(newTopic)
        let modelReply = LumiMessage(.lumi, "General answer", replyTo: newTopic.id)
        chat.append(modelReply)
        XCTAssertNil(chat.signal(for: modelReply.id))
        XCTAssertTrue(chat.context(for: "model", endingAt: modelReply.id).isEmpty)
        let cancelled = LumiMessage(.user, "Cancelled")
        chat.append(cancelled)
        XCTAssertTrue(chat.context(for: "model", endingAt: cancelled.id).isEmpty)
        let question = LumiMessage(.user, "Next")
        chat.append(question)
        chat.confirmSend(question.id, on: "model")
        let answer = LumiMessage(.lumi, "Done", replyTo: question.id, routeID: "model")
        chat.append(answer)
        XCTAssertEqual(chat.context(for: "model", endingAt: answer.id).map(\.text), ["Next", "Done"])
    }

    func testContextStopsAtLocalDataAndChangedModels() {
        var thread = LumiConversation()
        thread.append(LumiMessage(.user, "First", routeID: "a"))
        thread.append(LumiMessage(.lumi, "Private", signal: .init(key: "b", text: "Private")))
        let question = LumiMessage(.user, "Next", routeID: "a")
        thread.append(question)
        let reply = LumiMessage(.lumi, "Reply", routeID: "a")
        thread.append(reply)
        thread.append(LumiMessage(.notice, "Failure"))
        let turns = thread.context(for: "a", endingAt: reply.id)
        XCTAssertEqual(turns.map(\.text), ["Next", "Reply"])
        XCTAssertEqual(turns.map(\.isUser), [true, false])
        XCTAssertEqual(thread.context(for: "a", endingAt: question.id).map(\.text), ["Next"])
        XCTAssertTrue(thread.context(for: "b", endingAt: reply.id).isEmpty)
        XCTAssertTrue(thread.context(for: nil, endingAt: reply.id).isEmpty)
        XCTAssertTrue(thread.context(for: "a", endingAt: thread.messages.last?.id).isEmpty)
    }

    func testContextAndLocalHistoryAreBounded() {
        var thread = LumiConversation()
        for index in 0..<520 { thread.append(LumiMessage(.user, String(index), routeID: "a")) }
        XCTAssertEqual(thread.messages.count, 500)
        XCTAssertEqual(thread.messages.first?.text, "20")
        XCTAssertEqual(thread.context(for: "a", endingAt: thread.messages.last?.id).count, 10)
        let text = String(repeating: "abc", count: 3_000)
        thread.append(LumiMessage(.user, text, routeID: "a"))
        XCTAssertLessThanOrEqual(thread.context(for: "a", endingAt: thread.messages.last?.id).map(\.text).joined().count, 8_000)
    }

    func testFileRoundTripAndReadState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = LumiArchive(url: dir.appendingPathComponent("chat.json"))
        var thread = try archive.load()
        let first = LumiMessage(.lumi, "Private", date: Date(timeIntervalSince1970: 123))
        thread.append(first)
        try archive.save(thread)
        let attributes = try FileManager.default.attributesOfItem(atPath: archive.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try archive.load().firstUnread, first.id)
        thread.read([first.id], at: Date(timeIntervalSince1970: 130))
        try archive.save(thread)
        XCTAssertEqual(try archive.load(), thread)
        let broken = Data("invalid".utf8)
        try broken.write(to: archive.url)
        XCTAssertThrowsError(try archive.load())
        XCTAssertEqual(try Data(contentsOf: archive.url), broken)
    }

    func testHintAndConversationFitEveryEdgeAndAvoidOrb() {
        for bounds in [CGRect(x: -1440, y: -20, width: 1440, height: 850),
                       CGRect(x: 0, y: 0, width: 320, height: 510)] {
            for side in [IslandPosition.top, .bottom, .left, .right] {
                for fraction: CGFloat in [0, 0.3, 0.5, 0.95, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    let orb = anchor.lumiOrbFrame(in: bounds)
                    let frame = LumiLayout.frame(in: bounds, orb: orb, side: side, avoiding: [])
                    XCTAssertTrue(bounds.contains(frame))
                    XCTAssertFalse(orb.intersects(frame))
                    let gap: CGFloat = switch side {
                    case .left: frame.minX - orb.maxX
                    case .right: orb.minX - frame.maxX
                    case .top: orb.minY - frame.maxY
                    case .bottom: frame.minY - orb.maxY
                    }
                    XCTAssertEqual(gap, EdgeInputLayout.gap)
                    XCTAssertEqual(LumiLayout.headerSpace - LumiLayout.hintHeight, 8)
                    XCTAssertGreaterThanOrEqual(frame.width, 250)
                }
            }
        }
    }

    func testAvoidsOpenTranslationWhenSpaceIsAvailable() {
        let area = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let orb = CGRect(x: 0, y: 400, width: 48, height: 48)
        let obstacle = CGRect(x: 50, y: 420, width: 360, height: 160)
        let frame = LumiLayout.frame(in: area, orb: orb, side: .left, avoiding: [obstacle])
        XCTAssertFalse(frame.intersects(obstacle))
        XCTAssertTrue(area.contains(frame))
    }

    #if os(macOS)
    @MainActor
    func testNotifyRestoresOnlyLocalTargetAndNoMessageText() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let event = LumiController.notification(for: id)
        let hub = LocalNotificationHub(directory: dir)
        let accepted = await hub.receive(event)
        XCTAssertTrue(accepted)
        XCTAssertEqual(hub.current?.body, "New message")
        XCTAssertNil(event.link)
        XCTAssertNil(event.compactBody)
        let restored = LocalNotificationHub(directory: dir)
        await restored.load()
        XCTAssertNil(restored.current)
        var opened: UUID?
        restored.openLumi = { opened = $0 }
        let row = try XCTUnwrap(restored.history.first)
        restored.activate(row)
        XCTAssertEqual(opened, id)
        let data = Data("{\"title\":\"Lumi\",\"lumiMessageID\":\"\(id)\"}".utf8)
        let payload = try JSONDecoder().decode(NotifyPayload.self, from: data)
        let script = NotifyScript(id: "builtin.lumi", name: "Lumi", command: ["/bin/echo"])
        XCTAssertNil(try LocalNotificationEvent.make(payload, script: script).lumiMessageID)
        hub.dismiss()
    }
    #endif
}
