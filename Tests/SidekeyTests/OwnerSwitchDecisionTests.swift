#if WHYTAP_OWNER_SWITCH_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerSwitchDecisionTests: XCTestCase {
    private func session() -> SwitchSession {
        let session = SwitchSession(switcher: LayoutSwitcher(
            layouts: SwitchSessionTests.layouts, models: SwitchSessionTests.models, active: 0))
        session.ownerContext = OwnerSwitchContext(language: "ru", pid: 123)
        return session
    }

    private func type(_ word: String, in session: SwitchSession) throws -> OwnerSwitchDecision {
        let presses = try XCTUnwrap(SwitchSessionTests.layouts[0].presses(typing: word))
        for press in presses {
            XCTAssertNil(session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1).decision)
        }
        let output = session.keyDown(keyCode: SwitchSession.spaceKey, modifiers: .init(), now: 2)
        return try XCTUnwrap(output.decision)
    }

    func testRealDecisionsAndUndoDoNotRecordUnsubmittedWords() throws {
        let session = session()
        let replacement = try type("ghbdtn", in: session)
        XCTAssertEqual(replacement.metadata.action, "replace")
        XCTAssertEqual(replacement.metadata.from, "en")
        XCTAssertEqual(replacement.metadata.to, "ru")
        XCTAssertEqual(replacement.expected, "привет")
        let undo = try XCTUnwrap(session.keyDown(keyCode: 51, modifiers: .init(), now: 3).decision)
        XCTAssertEqual(undo.metadata.action, "undo")
        XCTAssertEqual(undo.expected, "ghbdtn")
        let kept = try type("ghbdtn", in: session)
        XCTAssertEqual(kept.metadata.action, "keep")
        let manual = try XCTUnwrap(session.keyDown(keyCode: 6, modifiers: .init(option: true), now: 4).decision)
        XCTAssertEqual(manual.metadata.action, "manual")
        XCTAssertEqual(manual.expected, "привет")
        XCTAssertNil(session.keyDown(keyCode: 49, modifiers: .init(), now: 5).decision)
        XCTAssertNil(session.keyDown(keyCode: 36, modifiers: .init(), now: 6).decision)
        let rows = [replacement, undo, kept, manual].map(\.metadata)
        XCTAssertEqual(Set(rows.map(\.id)).count, 4)
        let json = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        XCTAssertFalse(json.contains("ghbdtn"))
        XCTAssertFalse(json.contains("привет"))
    }

    func testOrdinarySessionHasNoDecisionCapture() throws {
        let session = session()
        session.ownerContext = nil
        for key: UInt16 in [5, 4, 11, 2, 17, 45, 49] {
            XCTAssertNil(session.keyDown(keyCode: key, modifiers: .init(), now: 1).decision)
        }
    }

    func testSubmissionOnlyContainsMatchedFinalWords() throws {
        let change = try type("ghbdtn", in: session())
        func row(_ value: String?) -> OwnerSwitchSubmission {
            OwnerSwitchSubmission(decision: change, final: value, message: UUID(), at: Date(),
                                  app: "fixture", trigger: "return")
        }
        XCTAssertEqual(row("привет").id, change.metadata.id)
        XCTAssertEqual(row("привет").outcome, "asDecided")
        XCTAssertEqual(row("ghbdtn").outcome, "original")
        XCTAssertEqual(row("приветик").outcome, "edited")
        XCTAssertEqual(row("приветик").final, "приветик")
        XCTAssertNil(row(nil).final)
        XCTAssertNil(row("secret123").final)
        XCTAssertNil(row("https://example.com").final)
        XCTAssertNil(row("слово и соседи").final)
        let json = String(decoding: try JSONEncoder().encode(row("приветик")), as: UTF8.self)
        XCTAssertFalse(json.contains("ghbdtn"))
    }

    func testReturnNeedsStableClearAndNoInterveningEdit() {
        var gate = OwnerSwitchSend()
        XCTAssertEqual(gate.inspect(empty: false, changed: false, trigger: "return", now: 0), .observe)
        XCTAssertEqual(gate.inspect(empty: true, changed: true, trigger: nil, now: 0.1), .observe)
        XCTAssertEqual(gate.inspect(empty: true, changed: false, trigger: nil, now: 0.2), .submit("return"))
        for trigger in [nil, "return"] {
            gate = OwnerSwitchSend()
            _ = gate.inspect(empty: false, changed: false, trigger: trigger, now: 0)
            _ = gate.inspect(empty: false, changed: true, trigger: nil, now: 0.1)
            _ = gate.inspect(empty: true, changed: true, trigger: nil, now: 0.2)
            XCTAssertEqual(gate.inspect(empty: true, changed: false, trigger: nil, now: 0.4), .discard)
        }
    }

    func testButtonAndEventOrdering() {
        XCTAssertTrue(OwnerSwitchSend.isSendLabel("Отправить сообщение"))
        XCTAssertTrue(OwnerSwitchSend.isSendLabel("Send message (Enter)"))
        XCTAssertFalse(OwnerSwitchSend.isSendLabel("Send later"))
        var gate = OwnerSwitchSend()
        _ = gate.inspect(empty: true, changed: true, trigger: nil, now: 1)
        XCTAssertEqual(gate.inspect(empty: true, changed: false, trigger: "sendButton", now: 1.09),
                       .submit("sendButton"))
        gate = OwnerSwitchSend()
        _ = gate.inspect(empty: false, changed: false, trigger: "sendButton", now: 0)
        _ = gate.inspect(empty: true, changed: true, trigger: nil, now: 2)
        XCTAssertEqual(gate.inspect(empty: true, changed: false, trigger: nil, now: 2.2), .discard)
        gate = OwnerSwitchSend()
        _ = gate.inspect(empty: true, changed: true, trigger: "return", now: 0)
        XCTAssertEqual(gate.inspect(empty: false, changed: true, trigger: nil, now: 0.05), .discard)
    }
}
#endif

#if WHYTAP_OWNER_SWITCH_JOURNAL && DEBUG
import AppKit

extension OwnerSwitchDecisionTests {
    @MainActor
    func testHiddenComposerWritesOnlyItsSubmittedWordAndDiscardsCanceledDraft() throws {
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = OwnerSwitchLog(directory: directory)
        let session = session()
        let journal = OwnerSwitchJournal(testing: try XCTUnwrap(session.ownerContext), log: log)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: .zero)
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertFalse(window.isVisible)
        for word in ["secret", "google", "ghbdtn"] {
            journal.showComposer(view, google: word == "google")
            let decision = try type(word, in: session)
            view.string = "neighbour " + decision.expected + " "
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            journal.local(decision, view: view)
            if word != "secret" { journal.submitComposer(view, text: view.string) }
            journal.dismissComposer(view)
        }
        log.flush()
        let data = try Data(contentsOf: directory.appendingPathComponent("events.jsonl"))
        let text = String(decoding: data, as: UTF8.self)
        let rows = try text.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        XCTAssertEqual(rows.compactMap { $0["event"] as? String }, ["decision", "decision", "decision", "submission"])
        XCTAssertEqual(rows.last?["final"] as? String, "привет")
        XCTAssertEqual(rows.last?["id"] as? String, rows.dropLast().last?["id"] as? String)
        for omitted in ["secret", "google", "ghbdtn", "neighbour"] { XCTAssertFalse(text.contains(omitted)) }
    }
}
#endif
