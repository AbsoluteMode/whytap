import ApplicationServices
import Carbon.HIToolbox
import XCTest
@testable import Sidekey

/// These events are inspected in memory. Nothing goes to another application.
final class SwitchKeyDeliveryTests: XCTestCase {
    static let bursts = [
        (0, "ghbdtn rfr ltkf ", "привет, как дела "),
        (1, "првиет как дела спсибо все хорошо ", "привет, как дела спасибо все хорошо "),
        (1, "я думаю что оптравь мне файл ", "я думаю, что отправь мне файл ")
    ]

    func testCorrectionsCanBeConsumedBeforeEveryFollowingKeyInABurst() throws {
        let layouts = SwitchSessionTests.layouts
        for gap in [0.0, 0.03, 0.06, 0.12] {
            for (layout, input, expected) in Self.bursts {
                let session = SwitchSession(switcher: LayoutSwitcher(
                    layouts: layouts, models: SwitchSessionTests.models, active: layout))
                session.writing = LayoutWriting(typos: true, punctuation: true)
                var field = ""
                let presses = try XCTUnwrap(layouts[layout].presses(typing: input))
                for (i, press) in presses.enumerated() {
                    let glyph = layouts[session.activeLayout].render([press])
                    let outcome = session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift),
                                                  printed: glyph, now: 1 + Double(i) * gap)
                    if let edit = outcome.edit {
                        XCTAssertTrue(field.hasSuffix(edit.original), input)
                        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: press.key, keyDown: true))
                        let delta = outcome.keepsLayout ? edit.changedSuffix : edit
                        let events = try XCTUnwrap(SwitchKeyDelivery.events(for: delta, replacing: key))
                        for event in events where event.type == .keyDown {
                            if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Delete) {
                                _ = try XCTUnwrap(field.popLast())
                            } else {
                                var length = 0
                                var units = [UniChar](repeating: 0, count: 8)
                                event.keyboardGetUnicodeString(maxStringLength: units.count,
                                                               actualStringLength: &length, unicodeString: &units)
                                field += String(decoding: units.prefix(length), as: UTF16.self)
                            }
                        }
                    }
                    if !outcome.swallow { field += glyph }
                }
                XCTAssertEqual(field, expected, "\(gap) \(input)")
            }
        }
    }

    func testReturnRemainsTheOnlySubmitEvent() throws {
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true))
        key.flags = [.maskShift, .maskAlternate]
        key.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        key.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
        let edit = SwitchEdit(original: "ghbdtn", text: "привет", layout: 1, undoable: false)
        let events = try XCTUnwrap(SwitchKeyDelivery.events(for: edit, replacing: key))
        XCTAssertEqual(events.count, 24)
        var characters = ""
        for (index, event) in events.enumerated() {
            XCTAssertEqual(event.type, index.isMultiple(of: 2) ? .keyDown : .keyUp)
            XCTAssertTrue(event.flags.isEmpty)
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventAutorepeat), 0)
            XCTAssertEqual(event.getIntegerValueField(.eventTargetUnixProcessID), Int64(getpid()))
            XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), SpaceHoldMonitor.syntheticEventTag)
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(index < 12 ? kVK_Delete : kVK_ANSI_A))
            var length = 0
            var units = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
            if event.type == .keyDown { characters += String(decoding: units.prefix(length), as: UTF16.self) }
        }
        XCTAssertEqual(characters, String(repeating: "\u{7f}", count: 6) + "привет")
        XCTAssertEqual(key.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_Return))
        XCTAssertEqual(key.getIntegerValueField(.keyboardEventAutorepeat), 1)
        let newline = SwitchEdit(original: "ghbdtn", text: "привет\r", layout: 1, undoable: false)
        XCTAssertNil(SwitchKeyDelivery.events(for: newline, replacing: key))
    }

    func testValidateFullOriginalEvenWhenOnlyTheSuffixChanges() {
        let edit = SwitchEdit(original: "hello world", text: "hello, world ", layout: 0, undoable: true)
        XCTAssertEqual(edit.changedSuffix.original, " world")
        let prefix = "🎤 ✅ "
        let selection = CFRange(location: (prefix + edit.original).utf16.count, length: 0)
        for actual in ["hello world", "other world", "wrong world"] {
            let check = SwitchKeyDelivery.check(edit.original, selection: selection) { range in
                XCTAssertEqual(range.location, prefix.utf16.count)
                XCTAssertEqual(range.length, edit.original.utf16.count)
                return actual
            }
            XCTAssertEqual(check.permits(edit, beforeReturn: false), actual == edit.original)
        }
        for range in [CFRange(location: 4, length: 0), CFRange(location: 20, length: 1)] {
            XCTAssertEqual(SwitchKeyDelivery.check(edit.original, selection: range) { _ in
                XCTFail("No text should be requested")
                return nil
            }, .changed)
        }
    }

    func testUnreadableFieldsNeverRewritePairsOrChangeTextOnSubmit() {
        let unreadable = SwitchKeyDelivery.Suffix.unavailable
        for original in ["hello world", "привет как ", "сказал, что то странное"] {
            let edit = SwitchEdit(original: original, text: "x", layout: 0, undoable: true)
            XCTAssertFalse(unreadable.permits(edit, beforeReturn: false))
        }
        for original in ["ghbdtn", "Switcher "] {
            let edit = SwitchEdit(original: original, text: "x", layout: 0, undoable: true)
            XCTAssertTrue(unreadable.permits(edit, beforeReturn: false))
            XCTAssertFalse(unreadable.permits(edit, beforeReturn: true))
            XCTAssertFalse(SwitchKeyDelivery.Suffix.changed.permits(edit, beforeReturn: false))
        }
    }

    func testRejectedExternalEditRestoresLayoutAndDropsPendingUndo() throws {
        let layouts = SwitchSessionTests.layouts
        let session = SwitchSession(switcher: LayoutSwitcher(layouts: layouts, models: SwitchSessionTests.models, active: 0))
        for boundary in [SwitchSession.spaceKey, SwitchSession.returnKey] {
            for key in try XCTUnwrap(layouts[0].presses(typing: "ghbdtn")) {
                _ = session.keyDown(keyCode: key.key, modifiers: .init(), now: 1)
            }
            let change = session.keyDown(keyCode: boundary, modifiers: .init(), now: 2)
            XCTAssertEqual(change.edit?.layout, 1)
            session.rejectedEdit(restoring: 0)
            XCTAssertEqual(session.activeLayout, 0)
            XCTAssertFalse(session.canTakeBack)
            XCTAssertEqual(session.keyDown(keyCode: 51, modifiers: .init(), now: 3), .pass)
        }
    }
}
