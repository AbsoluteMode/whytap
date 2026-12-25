import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class HistoryNavigationHintsTests: XCTestCase {
    private let rows: [HistoryStripCard] = (1...3).map {
        .drop(.init(id: Int64($0), createdAt: Date(timeIntervalSince1970: 0),
                    formattedText: "Sample \($0)", targetApp: nil))
    }

    func testOnlyRoutedKeysFlashAndKeyboardRepeatsMoveThePreview() {
        let keys = HistoryHoverKeyMonitor()
        defer { keys.stop() }
        keys.update(mode: .drop, cards: rows)
        XCTAssertFalse(keys.handle(keyCode: 125, modifiers: .command))
        XCTAssertTrue(keys.handle(keyCode: 126)) // Above the header.
        XCTAssertNil(keys.pressedKey)
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronDown)
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        XCTAssertEqual(keys.activeCard, rows[1])
        XCTAssertTrue(keys.handle(keyCode: 126))
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronUp)
        keys.followPointer(at: .init(x: -99_999, y: -99_999))
        XCTAssertNil(keys.pressedKey)
        keys.hoveredCard = rows[0]
        keys.canPaste = false
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertFalse(keys.handle(keyCode: 36))
        XCTAssertNil(keys.pressedKey)
        keys.hoveredCard = nil
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertEqual(keys.mode, .agent)
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronLeft)
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertEqual(keys.mode, .drop)
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronRight)
        keys.update(mode: .clipboard, cards: [])
        XCTAssertNil(keys.pressedKey)
    }

    func testEachPasteKeyPulsesBeforeDispatchAndRepeatsDoNotPasteAgain() {
        for code: UInt16 in [123, 36, 76] {
            let keys = HistoryHoverKeyMonitor()
            keys.update(mode: .drop, cards: rows)
            keys.hoveredCard = rows[0]
            var pastes: [[HistoryStripCard]] = []
            let expected = code == 123 ? HotkeyGlyph.chevronLeft : HistoryNavigationHints.enter
            keys.onPaste = { [weak keys] cards in
                XCTAssertEqual(keys?.pressedKey, expected)
                pastes.append(cards)
                keys?.stop() // As in the app, dismiss right away.
            }
            XCTAssertTrue(keys.handle(keyCode: code))
            XCTAssertEqual(keys.pressedKey, expected)
            XCTAssertTrue(keys.handle(keyCode: code, isRepeat: true))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
            XCTAssertEqual(pastes, [[rows[0]]])
            XCTAssertNil(keys.pressedKey)
        }
    }

    func testPulseExpiresAndOnlyTheOwningWindowClearsItEarly() {
        let panel = NSPanel(contentRect: .zero, styleMask: .nonactivatingPanel, backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        let keys = HistoryHoverKeyMonitor()
        keys.start { $0 === panel }
        defer { keys.stop(); panel.close() }
        keys.update(mode: .drop, cards: rows)
        XCTAssertTrue(keys.handle(keyCode: 125))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: nil)
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronDown)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertNil(keys.pressedKey)
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertNil(keys.pressedKey)
        XCTAssertFalse(panel.isVisible)
    }

    func testNarrowHeaderAndRowFitWithStableGeometry() {
        let pressed: [KeycapContent?] = [nil, HotkeyGlyph.chevronUp, HotkeyGlyph.chevronDown,
                                         HotkeyGlyph.chevronLeft, HotkeyGlyph.chevronRight,
                                         HistoryNavigationHints.enter]
        for header in [true, false] {
            for marks in [true, false] {
                let sizes = pressed.map { key in
                    NSHostingView(rootView: HistoryNavigationHints(
                        headerActive: header, hasRows: true, canPaste: true, hasMarks: marks, pressed: key
                    )).fittingSize
                }
                for size in sizes {
                    XCTAssertEqual(size, sizes.first)
                    XCTAssertLessThanOrEqual(size.width, 212)
                    XCTAssertLessThanOrEqual(size.height, 14)
                }
            }
        }
        XCTAssertEqual(HistoryNavigationHints.enter.spokenName, "Return or keypad Enter")
        XCTAssertEqual(HistoryNavigationHints.scale(pressed: true, reduceMotion: true),
                       HistoryNavigationHints.scale(pressed: false, reduceMotion: true))
    }
}
