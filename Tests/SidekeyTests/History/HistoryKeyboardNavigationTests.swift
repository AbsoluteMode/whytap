import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class HistoryKeyboardNavigationTests: XCTestCase {
    private func card(_ id: Int) -> HistoryStripCard {
        .clipboard(.init(id: Int64(id), createdAt: Date(timeIntervalSince1970: Double(id)),
                         payload: .text("Entry \(id)\nSecond line")))
    }

    func testFreshPanelConsumesBothHorizontalArrowsWithoutWrapping() throws {
        let app = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 312, height: HistoryHoverView.requiredContentHeight),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var modes: [HistoryStripMode] = []
        for (code, character): (UInt16, String) in [(123, "\u{f702}"), (124, "\u{f703}")] {
            let keys = HistoryHoverKeyMonitor()
            keys.onSelectMode = { modes.append($0) }
            keys.onPaste = { _ in XCTFail("No entry is active") }
            keys.start { $0 === panel }
            defer { keys.stop() }
            keys.update(mode: .drop, cards: [])
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            app.sendEvent(event)
            app.sendEvent(event) // Stop at the outermost source without beeping.
        }
        XCTAssertEqual(modes, [.agent, .clipboard])
    }

    func testLocalMonitorSharesMarksWithClicksAndConsumesCommandEnterOnlyOnce() throws {
        let app = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 310, height: 190),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let keys = HistoryHoverKeyMonitor()
        defer { keys.stop(); panel.close() }
        let marks = HistoryPasteSelection()
        let rows = (1...3).map(card)
        var pastes: [[HistoryStripCard]] = []
        keys.onToggleSelection = marks.toggle
        keys.onClearSelection = marks.clear
        keys.selectedCards = { marks.cards }
        keys.onPaste = { pastes.append($0) }
        keys.start { $0 === panel }
        keys.update(mode: .clipboard, cards: rows)
        func send(_ code: UInt16, _ flags: NSEvent.ModifierFlags, repeatKey: Bool = false) throws {
            let character: String
            switch code {
            case 125: character = "\u{f701}"
            case 126: character = "\u{f700}"
            case 76: character = "\u{3}"
            case 53: character = "\u{1b}"
            default: character = "\r"
            }
            app.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: repeatKey, keyCode: code)))
        }
        marks.toggle(rows[2]) // Existing Command-click.
        keys.canPaste = false
        try send(36, .command)
        try send(36, .command, repeatKey: true)
        XCTAssertEqual(marks.cards, [rows[2], rows[0]])
        XCTAssertEqual(keys.keyboardFocus, rows[0])
        XCTAssertFalse(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 125))
        try send(76, [.command, .numericPad])
        try send(76, [.command, .numericPad], repeatKey: true)
        XCTAssertEqual(marks.cards, [rows[2], rows[0], rows[1]])
        marks.toggle(rows[0])
        XCTAssertEqual(marks.position(of: rows[1]), 2)
        try send(36, .command)
        XCTAssertEqual(marks.cards, [rows[2]])
        keys.update(mode: .drop, cards: [])
        try send(36, .command)
        XCTAssertEqual(marks.cards, [rows[2]])
        XCTAssertTrue(pastes.isEmpty)
        keys.canPaste = true
        try send(76, .numericPad)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertEqual(pastes, [[rows[2]]])
        XCTAssertTrue(keys.handle(keyCode: 53))
        XCTAssertTrue(marks.isEmpty)
        XCTAssertFalse(keys.handle(keyCode: 53))
        keys.update(mode: .clipboard, cards: rows)
        // Keep Command held across every key until both marks are ready.
        let arrows: NSEvent.ModifierFlags = [.command, .function, .numericPad]
        pastes.removeAll()
        try send(36, .command)
        try send(125, arrows)
        try send(125, arrows, repeatKey: true)
        XCTAssertEqual(keys.activeCard, rows[2])
        XCTAssertEqual(marks.cards, [rows[0]])
        try send(76, [.command, .numericPad])
        XCTAssertEqual(marks.cards, [rows[0], rows[2]])
        try send(126, arrows)
        try send(126, arrows, repeatKey: true)
        XCTAssertEqual(keys.activeCard, rows[0])
        try send(36, .command) // Remove and re-add the first mark at the end.
        XCTAssertEqual(marks.cards, [rows[2]])
        try send(36, .command)
        try send(125, arrows)
        XCTAssertEqual(keys.activeCard, rows[1])
        XCTAssertEqual(marks.cards, [rows[2], rows[0]])
        try send(36, [], repeatKey: true)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(pastes.isEmpty)
        try send(36, [])
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertEqual(pastes, [[rows[2], rows[0]]])
        try send(53, [])
        XCTAssertTrue(marks.isEmpty)

        let editor = NSTextView(frame: panel.contentLayoutRect)
        panel.contentView = editor
        XCTAssertTrue(panel.makeFirstResponder(editor))
        try send(125, arrows)
        XCTAssertEqual(keys.activeCard, rows[1], "A text editor owns its navigation")
        try send(36, .command)
        XCTAssertTrue(marks.isEmpty, "A text editor owns its shortcuts")
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
    }

    func testChangingMarksCancelsAnAlreadyQueuedPasteOfTheSameRow() {
        let keys = HistoryHoverKeyMonitor()
        defer { keys.stop() }
        let marks = HistoryPasteSelection()
        keys.selectedCards = { marks.cards }
        keys.onToggleSelection = marks.toggle
        keys.onPaste = { _ in XCTFail("The selection changed after Return") }
        keys.update(mode: .clipboard, cards: [card(1)])
        XCTAssertTrue(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertEqual(marks.cards, [card(1)])
    }

    func testArrowsFollowPointerThenKeepKeyboardChoiceWhileRowsScroll() {
        let keys = HistoryHoverKeyMonitor()
        let rows = (1...3).map(card)
        keys.update(mode: .clipboard, cards: rows)
        XCTAssertEqual(keys.keyboardFocus, rows.first)
        keys.hoveredCard = rows[0]
        XCTAssertTrue(keys.handle(keyCode: 125, modifiers: [.function, .numericPad]))
        XCTAssertEqual(keys.activeCard, rows[1])
        keys.hoveredCard = rows[0]
        XCTAssertEqual(keys.activeCard, rows[1])
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        XCTAssertEqual(keys.activeCard, rows.last)
        keys.followPointer(at: NSPoint(x: -99_999, y: -99_999))
        XCTAssertEqual(keys.activeCard, rows[0])
        XCTAssertTrue(keys.handle(keyCode: 126))
        XCTAssertEqual(keys.keyboardFocus, rows[0])
        XCTAssertEqual(keys.activeCard, rows[0])
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertEqual(keys.activeCard, rows[1])
        keys.update(mode: .clipboard, cards: [])
        XCTAssertNil(keys.activeCard)
        XCTAssertFalse(keys.handle(keyCode: 36))
    }

    func testTabsSwitchEvenWithMarksAndAnEmptySource() {
        let keys = HistoryHoverKeyMonitor()
        var modes: [HistoryStripMode] = []
        let marked = card(1)
        keys.selectedCards = { [marked] }
        keys.onSelectMode = { modes.append($0) }
        keys.onPaste = { _ in XCTFail("Changing source must not paste") }
        keys.update(mode: .clipboard, cards: [marked])
        XCTAssertTrue(keys.handle(keyCode: 123))
        keys.update(mode: .drop, cards: [marked]) // Previous rows while loading.
        XCTAssertNil(keys.keyboardFocus)
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertNil(keys.activeCard)
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertEqual(modes, [.drop, .agent, .drop, .clipboard])
        XCTAssertEqual(keys.selectedCards(), [marked])
        let drop = HistoryStripCard.drop(.init(id: 1, createdAt: Date(), formattedText: "New", targetApp: nil))
        keys.update(mode: .drop, cards: [drop])
        XCTAssertEqual(keys.activeCard, drop)
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertTrue(keys.handle(keyCode: 126))
        XCTAssertEqual(keys.activeCard, drop)
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertEqual(modes.last, .clipboard)
    }

    func testOnlyReturnAndKeypadEnterPaste() {
        let row = card(1)
        let marks = [card(3), card(2)]
        for code: UInt16 in [36, 76] {
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: code, hovered: row, selection: []), .paste([row]))
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: code, hovered: row, selection: marks), .paste(marks))
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: code, hovered: row, selection: [], canPaste: false),
                           .pass)
        }
        for code: UInt16 in [36, 76, 53, 123, 124, 125, 126] {
            let expected: HistoryKeyAction
            switch code {
            case 36, 76: expected = .toggleSelection
            case 125: expected = .move(1)
            case 126: expected = .move(-1)
            default: expected = .pass
            }
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: code, hovered: row, selection: marks,
                                                     modifiers: [.command, .capsLock, .numericPad]), expected)
            for modifier: NSEvent.ModifierFlags in [.control, .option, .shift, [.command, .control],
                                                    [.command, .option], [.command, .shift]] {
                XCTAssertEqual(HistoryKeyDecision.action(keyCode: code, hovered: row, selection: marks,
                                                         modifiers: modifier), .pass)
            }
        }
        for selection in [[], marks] {
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: 123, hovered: row, selection: selection), .switchSource(-1))
            XCTAssertEqual(HistoryKeyDecision.action(keyCode: 124, hovered: row, selection: selection), .switchSource(1))
        }
    }

    func testPointerCannotReachClippedHistoryRowsOrPartsOfRows() {
        let list = CGRect(x: 8, y: 44, width: 296, height: HistoryHoverView.viewportHeight(forCardCount: 10))
        let first = CGRect(x: 8, y: 44, width: 296, height: HistoryHoverView.rowHeight)
        let stride = HistoryHoverView.rowHeight + HistoryHoverView.rowSpacing
        let point = CGPoint(x: 30, y: 12)
        for index in 0..<10 {
            let frame = first.offsetBy(dx: 0, dy: CGFloat(index) * stride)
            let geometry = HistoryRowGeometry(row: frame, viewport: list)
            XCTAssertEqual(geometry.contains(localPoint: point), index < 5)
            XCTAssertEqual(geometry.visible, index < 5 ? frame : nil)
        }
        let partial = HistoryRowGeometry(row: first.offsetBy(dx: 0, dy: -16), viewport: list)
        XCTAssertFalse(partial.contains(localPoint: point))
        XCTAssertTrue(partial.contains(localPoint: CGPoint(x: 30, y: 20)))
        XCTAssertEqual(partial.visible?.minY, list.minY)
        XCTAssertEqual(partial.visible?.height, HistoryHoverView.rowHeight - 16)
    }

    func testFirstEntryPreviewsImmediatelyAndKeyboardScrollPastesTheVisibleCard() throws {
        let rows = (1...12).map(card)
        var monitor: HistoryHoverKeyMonitor?
        var preview: HistoryHoverPreviewAnchor?
        var publishedFrames: [CGRect] = []
        var pastes: [[HistoryStripCard]] = []
        let view = HistoryHoverView(
            mode: .constant(.clipboard), cards: rows, targetAppName: "Notes",
            onSelectMode: { _ in }, onCopy: { _ in XCTFail("Navigation is not a copy") },
            onPreviewAnchorChange: { card, frame in
                if let frame {
                    publishedFrames.append(frame)
                    preview = HistoryHoverPreviewAnchor(card: card, rowFrame: frame)
                } else if preview?.card == card { preview = nil }
            }, onPaste: { pastes.append($0) }, onKeyMonitorReady: { monitor = $0 }
        )
        .frame(width: 312, height: HistoryHoverView.requiredContentHeight, alignment: .top)
        .coordinateSpace(name: HistoryHoverView.hoverZoneSpaceName)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 312, height: HistoryHoverView.requiredContentHeight),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { monitor?.stop(); window.contentView = nil; window.close() }
        func settle(_ delay: TimeInterval = 0.1) {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: delay))
            host.layoutSubtreeIfNeeded()
        }
        func render(_ name: String) throws {
            guard let output = ProcessInfo.processInfo.environment["WHYTAP_HISTORY_RENDER_DIR"] else { return }
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("keyboard-\(name).png"))
        }
        settle()
        let keys = try XCTUnwrap(monitor)
        XCTAssertEqual(keys.activeCard, rows.first)
        XCTAssertEqual(preview?.card, rows.first)
        // Even a stale hover from a hidden row must never publish an anchor.
        keys.hoveredCard = rows[7]
        settle()
        XCTAssertEqual(preview?.card, rows.first)
        keys.hoveredCard = nil
        XCTAssertTrue(keys.handle(keyCode: 126))
        settle()
        XCTAssertEqual(preview?.card, rows.first)
        try render("first")
        for i in 1...7 {
            XCTAssertTrue(keys.handle(keyCode: 125))
            settle()
            XCTAssertEqual(preview?.card, rows[i])
        }
        XCTAssertTrue(keys.handle(keyCode: 126))
        settle()
        XCTAssertEqual(preview?.card, rows[6])
        for _ in 0..<2 { XCTAssertTrue(keys.handle(keyCode: 125)) }
        settle(0.35)
        let visible = try XCTUnwrap(preview)
        XCTAssertEqual(visible.card, rows[8])
        XCTAssertGreaterThan(visible.rowFrame.minY, 34)
        XCTAssertLessThanOrEqual(visible.rowFrame.maxY, 240)
        for frame in publishedFrames {
            XCTAssertGreaterThanOrEqual(frame.minY, 43)
            XCTAssertLessThanOrEqual(frame.maxY, 240)
        }
        try render("row")
        keys.hoveredCard = rows[0] // A clipped row under a stationary pointer.
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        settle()
        XCTAssertEqual(keys.selectedCards(), [visible.card])
        XCTAssertEqual(keys.keyboardFocus, visible.card)
        XCTAssertEqual(preview?.card, visible.card)
        XCTAssertTrue(keys.handle(keyCode: 126))
        settle()
        XCTAssertEqual(preview?.card, rows[7])
        XCTAssertTrue(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 36, isRepeat: true))
        settle()
        XCTAssertEqual(pastes, [[rows[8]]])
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
    }
}
