import Carbon.HIToolbox
import XCTest
@testable import Sidekey

/// A panel (Raycast, Spotlight) has the keyboard while another app stays in
/// front. Nothing here reads or changes another application.
// WHY: docs/decisions/2026-12-29-switch-panels.md
final class SwitchPanelTests: XCTestCase {
    private let raycast = SwitchPanel(pid: 400, quiet: false)
    private let terminal = SwitchPanel(pid: 500, quiet: true)

    private func session() -> SwitchSession {
        SwitchSession(switcher: LayoutSwitcher(layouts: SwitchSessionTests.layouts, models: SwitchSessionTests.models, active: 0))
    }

    /// Types the keys of `text` in the English layout and returns the last outcome.
    @discardableResult
    private func type(_ text: String, into session: SwitchSession) throws -> SwitchKeyOutcome {
        var last = SwitchKeyOutcome.pass
        for press in try XCTUnwrap(SwitchSessionTests.layouts[0].presses(typing: text)) {
            last = session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1)
        }
        return last
    }

    // MARK: Who has the keyboard

    func testReadingNamesThePanelOverTheAppInFront() {
        let apps: [pid_t: String] = [10: "ru.keepcoder.Telegram", 400: "com.raycast.macos", 500: "com.googlecode.iterm2",
                                     600: "com.1password.1password", 700: "com.apple.SecurityAgent"]
        func read(_ owner: pid_t, _ front: pid_t? = 10, hasCursor: Bool = true) -> SwitchKeyboardOwner.Reading {
            SwitchKeyboardOwner.reading(.init(pid: owner, hasCursor: hasCursor), front: front, whytap: 99) { apps[$0] }
        }
        XCTAssertEqual(read(10), .front)
        XCTAssertEqual(read(400), .panel(raycast))
        XCTAssertEqual(read(500), .panel(terminal), "a terminal's hotkey window is still a terminal")
        XCTAssertEqual(read(600), .panel(SwitchPanel(pid: 600, quiet: true)))
        XCTAssertEqual(read(700), .panel(SwitchPanel(pid: 700, quiet: true)))
        XCTAssertEqual(read(800), .panel(SwitchPanel(pid: 800, quiet: true)), "an unknown process is left alone")
        XCTAssertEqual(read(99), .front, "Whytap's own panels have their own route")
        XCTAssertEqual(read(400, hasCursor: false), .front, "the Dock can be named for a moment")
        XCTAssertEqual(read(400, nil), .unknown)
        XCTAssertEqual(SwitchKeyboardOwner.reading(nil, front: 10, whytap: 99) { apps[$0] }, .unknown)
    }

    func testAnEditGoesOnlyToTheWindowTheWordWasTypedIn() {
        for reading in [SwitchKeyboardOwner.Reading.front, .panel(raycast), .panel(terminal), .unknown] {
            XCTAssertEqual(reading.allowsEdit(in: nil), reading == .front || reading == .unknown)
            XCTAssertEqual(reading.allowsEdit(in: raycast), reading == .panel(raycast) || reading == .unknown)
        }
    }

    func testInAPanelOnlyTheExactTextAllowsAnEdit() {
        let word = SwitchEdit(original: "ghbdtn", text: "привет ", layout: 1, undoable: true)
        for suffix in [SwitchKeyDelivery.Suffix.matches, .changed, .unavailable] {
            XCTAssertEqual(suffix.permits(word, in: raycast, beforeReturn: false), suffix == .matches)
            XCTAssertEqual(suffix.permits(word, in: nil, beforeReturn: false), suffix != .changed, "the app in front works as before")
        }
    }

    func testTheOwnerIsAskedOnlyWhereThePanelCanHaveChanged() {
        var watch = SwitchOwnerWatch()
        let letter = UInt16(kVK_ANSI_G)
        XCTAssertTrue(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 1), "nothing is known at the start")
        for (step, key) in [letter, SwitchSession.spaceKey, SwitchSession.backspaceKey, letter].enumerated() {
            XCTAssertFalse(watch.shouldAsk(keyCode: key, modifiers: .init(shift: true), now: 1.1 + Double(step) / 10))
        }
        for key in [kVK_Return, kVK_Escape, kVK_Tab, kVK_ANSI_KeypadEnter, kVK_DownArrow, kVK_F5] {
            XCTAssertFalse(watch.shouldAsk(keyCode: UInt16(key), modifiers: .init(), now: 2))
            XCTAssertTrue(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 2.1), "after key \(key)")
        }
        for modifiers in [SwitchSession.Modifiers(command: true), .init(control: true), .init(option: true)] {
            XCTAssertFalse(watch.shouldAsk(keyCode: SwitchSession.spaceKey, modifiers: modifiers, now: 2.2))
            XCTAssertTrue(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 2.3))
        }
        watch.mayHaveMoved()
        XCTAssertTrue(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 2.4))
        XCTAssertFalse(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 3.3))
        XCTAssertTrue(watch.shouldAsk(keyCode: letter, modifiers: .init(), now: 4.4), "after a pause")
    }

    // MARK: Following the words

    func testAPanelOverAnyAppTakesWords() throws {
        for destination in [SwitchSession.Destination.external, .quiet] {
            let session = session()
            session.destination = destination
            session.keyboardMoved(to: .panel(raycast))
            XCTAssertTrue(session.followsKeys)
            XCTAssertEqual(try type("ghbdtn ", into: session).edit?.text, "привет ", "\(destination)")
        }
    }

    func testAQuietAppStaysQuietInFrontAndAsAPanel() throws {
        let front = session()
        front.destination = .quiet
        front.keyboardMoved(to: .front)
        XCTAssertEqual(try type("ghbdtn ", into: front), .pass)
        XCTAssertNil(front.counts["keys"], "its keys are not even followed")

        for destination in [SwitchSession.Destination.external, .quiet] {
            let over = session()
            over.destination = destination
            over.keyboardMoved(to: .panel(terminal))
            XCTAssertEqual(try type("ghbdtn ", into: over), .pass)
            XCTAssertNil(over.counts["keys"])
        }
    }

    func testAPanelNeverOverridesWhytapsEditorsOrAnotherSwitcher() throws {
        for destination in [SwitchSession.Destination.local, .paused] {
            let session = session()
            session.destination = destination
            session.keyboardMoved(to: .panel(raycast))
            XCTAssertFalse(session.followsKeys)
            XCTAssertEqual(try type("ghbdtn ", into: session), .pass)
        }
    }

    func testWordsAndUndoStayWithTheirWindow() throws {
        let session = session()
        try type("ghb", into: session)
        session.keyboardMoved(to: .panel(raycast))
        let change = try XCTUnwrap(type("dtn ", into: session).edit)
        XCTAssertEqual(change.original, "dtn", "the first half was typed elsewhere")
        XCTAssertTrue(session.canTakeBack)
        session.keyboardMoved(to: .panel(raycast))
        XCTAssertTrue(session.canTakeBack, "the same panel changes nothing")
        session.keyboardMoved(to: .front)
        XCTAssertFalse(session.canTakeBack)
        XCTAssertNil(session.panel)
    }

    func testNoAnswerKeepsTheWordAndARejectedEditDropsThePanel() throws {
        for reading in [SwitchKeyboardOwner.Reading.front, .panel(raycast)] {
            let session = session()
            session.keyboardMoved(to: reading)
            try type("ghb", into: session)
            session.keyboardMoved(to: .unknown)
            XCTAssertEqual(try type("dtn ", into: session).edit?.original, "ghbdtn")
            // Closed without an answer: the old panel must not hold on.
            session.rejectedEdit(restoring: 0, because: .changed)
            XCTAssertNil(session.panel)
            XCTAssertTrue(session.followsKeys)
        }
    }

    func testAnotherAppInFrontForgetsThePanel() {
        let session = session()
        session.keyboardMoved(to: .panel(raycast))
        session.destination = .quiet
        XCTAssertNil(session.panel)
        XCTAssertFalse(session.followsKeys)
    }

    func testARejectedEditLeavesItsReasonAndNoText() throws {
        for reason in SwitchSession.Rejection.allCases {
            let session = session()
            XCTAssertNotNil(try type("ghbdtn ", into: session).edit)
            session.rejectedEdit(restoring: 0, because: reason)
            XCTAssertEqual(session.counts["rejected \(reason.rawValue)"], 1)
            XCTAssertFalse(session.trace.joined().contains("ghbdtn"))
            XCTAssertFalse(session.trace.joined().contains("привет"))
        }
    }
}
