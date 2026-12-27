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

    func testOnlyAvailableDirectionsAreShownAndRouted() {
        let modes = HistoryHoverView.modeOrder
        for (mode, left, right): (HistoryStripMode, HistoryStripMode?, HistoryStripMode?) in [
            (.agent, nil, .drop), (.drop, .agent, .clipboard), (.clipboard, .drop, nil)
        ] {
            let tabs = HistorySourceNavigation(sources: modes, current: mode)
            XCTAssertEqual(tabs.neighbor(-1), left)
            XCTAssertEqual(tabs.neighbor(1), right)
        }
        let reduced = HistorySourceNavigation(sources: [.agent, .clipboard], current: .agent)
        XCTAssertEqual(reduced.neighbor(1), .clipboard)
        XCTAssertNil(reduced.neighbor(-1))
        XCTAssertNil(HistorySourceNavigation(sources: [], current: .drop).neighbor(1))
    }

    func testRoutedKeysFlashOnRealMovesAndStopAtTheEnds() {
        let keys = HistoryHoverKeyMonitor()
        defer { keys.stop() }
        keys.update(mode: .drop, cards: rows)
        XCTAssertEqual(keys.activeCard, rows.first)
        XCTAssertFalse(keys.handle(keyCode: 125, modifiers: [.command, .shift]))
        XCTAssertTrue(keys.handle(keyCode: 126))
        XCTAssertNil(keys.pressedKey)
        XCTAssertTrue(keys.handle(keyCode: 125, modifiers: .command))
        XCTAssertEqual(keys.pressedKey, HistoryNavigationHints.down)
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        XCTAssertEqual(keys.activeCard, rows.last)
        XCTAssertTrue(keys.handle(keyCode: 126))
        XCTAssertEqual(keys.pressedKey, HistoryNavigationHints.up)
        keys.followPointer(at: .init(x: -99_999, y: -99_999))
        XCTAssertNil(keys.pressedKey)
        keys.hoveredCard = rows[0]
        keys.canPaste = false
        XCTAssertFalse(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertEqual(keys.mode, .agent)
        XCTAssertNil(keys.activeCard)
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronLeft)
        XCTAssertTrue(keys.handle(keyCode: 123, isRepeat: true))
        XCTAssertEqual(keys.mode, .agent)
        XCTAssertTrue(keys.handle(keyCode: 124))
        XCTAssertEqual(keys.mode, .drop)
        XCTAssertEqual(keys.pressedKey, HotkeyGlyph.chevronRight)
        keys.update(mode: .clipboard, cards: [])
        XCTAssertNil(keys.pressedKey)
    }

    func testLateAndRapidFeedsNeverPasteAStaleRow() {
        let keys = HistoryHoverKeyMonitor()
        defer { keys.stop() }
        keys.onPaste = { _ in XCTFail("A pending or replaced source cannot paste a stale entry") }
        keys.update(mode: .drop, cards: rows)
        XCTAssertTrue(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertFalse(keys.handle(keyCode: 36))
        keys.update(mode: .agent, cards: rows)
        XCTAssertNil(keys.activeCard)
        XCTAssertTrue(keys.handle(keyCode: 124))
        keys.update(mode: .drop, cards: [])
        XCTAssertFalse(keys.handle(keyCode: 76))
        keys.update(mode: .drop, cards: rows)
        XCTAssertEqual(keys.keyboardFocus, rows.first)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(keys.handle(keyCode: 36))
        keys.canPaste = false
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        keys.canPaste = true
        XCTAssertTrue(keys.handle(keyCode: 36))
        keys.canPaste = true // The destination changed to another eligible app.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(keys.handle(keyCode: 36))
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertTrue(keys.handle(keyCode: 126))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(keys.handle(keyCode: 36))
        keys.stop()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
    }

    func testToolboxRemainsPointerOnly() {
        let keys = HistoryHoverKeyMonitor()
        keys.update(mode: .drop, cards: rows, autoSelect: false)
        XCTAssertNil(keys.activeCard)
    }

    func testEachPasteKeyPulsesBeforeDispatchAndRepeatsDoNotPasteAgain() {
        for code: UInt16 in [36, 76] {
            let keys = HistoryHoverKeyMonitor()
            keys.update(mode: .drop, cards: rows)
            var pastes: [[HistoryStripCard]] = []
            let expected = HistoryNavigationHints.enter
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
        let otherWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        otherWindow.isReleasedWhenClosed = false
        let keys = HistoryHoverKeyMonitor()
        keys.start { $0 === panel }
        defer { keys.stop(); panel.close(); otherWindow.close() }
        keys.update(mode: .drop, cards: rows)
        XCTAssertTrue(keys.handle(keyCode: 125))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: otherWindow)
        XCTAssertEqual(keys.pressedKey, HistoryNavigationHints.down)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertNil(keys.pressedKey)
        XCTAssertTrue(keys.handle(keyCode: 125, isRepeat: true))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertNil(keys.pressedKey)
        XCTAssertFalse(panel.isVisible)
    }

    func testPressedAndRestingHintsHaveTheSameFootprint() {
        for key in [HotkeyGlyph.chevronLeft, HotkeyGlyph.chevronRight,
                    HistoryNavigationHints.up, HistoryNavigationHints.down] {
            let idle = NSHostingView(rootView: HistoryNavigationHints(key: key, pressed: nil)).fittingSize
            let pressed = NSHostingView(rootView: HistoryNavigationHints(key: key, pressed: key)).fittingSize
            XCTAssertEqual(idle, pressed)
            XCTAssertLessThanOrEqual(idle.width, 13)
            XCTAssertLessThanOrEqual(idle.height, 14)
        }
        XCTAssertEqual(HistoryNavigationHints.enter.spokenName, "Return or keypad Enter")
    }
}

extension HistoryNavigationHintsTests {
    private struct Fixture: View {
        let clipboard: [HistoryStripCard]
        let drops: [HistoryStripCard]
        let agents: [HistoryStripCard]
        let report: (HistoryHoverKeyMonitor) -> Void
        let onPaste: ([HistoryStripCard]) -> Void
        @State private var mode: HistoryStripMode = .clipboard

        var body: some View {
            HistoryHoverView(mode: $mode, cards: mode == .clipboard ? clipboard : mode == .drop ? drops : agents,
                targetAppName: "ChatGPT", onSelectMode: { _ in }, onCopy: { _ in XCTFail("Unexpected copy") },
                onPreviewAnchorChange: { _, _ in }, onPaste: onPaste, onKeyMonitorReady: report)
        }
    }

    func testFirstRowAndRapidSourceRoundTripInMountedHistory() throws {
        let captions = ["Покажи, как выглядит история", "Перенесём созвон на завтра",
                        "Собери три варианта макета", "Каждой записи нужно своё место", "Заберу документы в пятницу"]
        let answers = ["Записал встречу на четверг", "План готов. Осталось согласовать сроки с командой.",
                       "В файле нашёл три правки", "Собрал заметки по проекту", "Короткое резюме по созвону"]
        let base = try XCTUnwrap(Calendar.current.date(from: .init(year: 2026, month: 12, day: 25, hour: 18, minute: 39)))
        func date(_ i: Int) -> Date { base.addingTimeInterval(-Double(i) * 121) }
        let drops = captions.enumerated().map { i, name in
            HistoryStripCard.drop(.init(id: Int64(i), createdAt: date(i), formattedText: name, targetApp: nil))
        }
        let agents = answers.enumerated().map { i, name in
            HistoryStripCard.agent(.init(id: Int64(i), createdAt: date(i), title: nil, responseMarkdown: name, links: []))
        }
        let clipboard: [HistoryStripCard] = try (0...4).map { i in
            let payload: ClipboardHistoryEntryPayload
            switch i {
            case 0, 1:
                let image = NSImage(size: .init(width: 64, height: 44), flipped: false) { rect in
                    let colors: [NSColor] = i == 0 ? [.systemTeal, .systemIndigo] : [.systemYellow, .systemRed]
                    NSGradient(colors: colors)?.draw(in: rect, angle: 90)
                    let shape = NSImage(systemSymbolName: i == 0 ? "mountain.2.fill" : "sun.horizon.fill",
                                        accessibilityDescription: nil)
                    shape?.draw(in: rect.insetBy(dx: 14, dy: 8))
                    return true
                }
                payload = .image(.init(uuid: UUID(), fileExtension: "png", thumbnailData: try XCTUnwrap(image.tiffRepresentation)))
            case 2: payload = .fileURLs([URL(fileURLWithPath: "/demo/Studio-reels.zip")])
            case 3: payload = .text("https://example.com/design/history/navigation")
            default: payload = .text("Обсудить изменения на встрече в четверг")
            }
            return .clipboard(.init(id: Int64(i), createdAt: date(i), payload: payload))
        }
        var monitor: HistoryHoverKeyMonitor?
        var pastes: [[HistoryStripCard]] = []
        let width: CGFloat = 310
        let height = HistoryHoverView.edgeHeight(count: 5, selected: false, canPaste: true)
        let view = Fixture(clipboard: clipboard, drops: drops, agents: agents,
                           report: { monitor = $0 }, onPaste: { pastes.append($0) })
            .frame(width: width, height: height, alignment: .top)
            .coordinateSpace(name: HistoryHoverView.hoverZoneSpaceName)
            .background(EdgeControlSurface.tint(opaque: true))
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .padding(12)
            .background(Color(red: 0.115, green: 0.135, blue: 0.17))
            .environment(\.islandEdgeStyle, true)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSPanel(contentRect: CGRect(x: -20_000, y: -20_000, width: width + 24, height: height + 24),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { monitor?.stop(); window.contentView = nil; window.close() }
        func settle(_ delay: TimeInterval = 0.08) {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: delay))
            host.layoutSubtreeIfNeeded()
        }
        func snapshot(_ name: String, duringPress: Bool = false) throws {
            let path = ProcessInfo.processInfo.environment["WHYTAP_HISTORY_RENDER_DIR"]
            guard duringPress || path != nil else { return }
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            if duringPress {
                // Check the header and the leading edge of each entry. The
                // synthetic image thumbnails intentionally retain their color.
                let scale = CGFloat(image.pixelsWide) / host.bounds.width
                var tinted = 0
                for y in Int(20 * scale)..<Int(253 * scale) {
                    let right = y < Int(55 * scale) || name.hasPrefix("marked-") ? 315 : 132
                    for x in Int(18 * scale)..<Int(CGFloat(right) * scale) {
                        guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if pixel.blueComponent - pixel.redComponent > 0.10 { tinted += 1 }
                    }
                }
                XCTAssertEqual(tinted, 0, "Unexpected blue feedback in \(name)")
            }
            guard let path else { return }
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("history-\(name).png"))
        }
        settle()
        let keys = try XCTUnwrap(monitor)
        XCTAssertEqual(keys.activeCard, clipboard.first)
        try snapshot("clipboard")
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertNil(keys.activeCard)
        XCTAssertTrue(keys.handle(keyCode: 124))
        settle()
        XCTAssertEqual(keys.activeCard, clipboard.first)
        XCTAssertTrue(keys.handle(keyCode: 123))
        settle(0.05)
        try snapshot("key-drop", duringPress: true)
        settle(0.21)
        XCTAssertEqual(keys.activeCard, drops.first)
        try snapshot("drop")
        XCTAssertTrue(keys.handle(keyCode: 125))
        settle(0.06)
        XCTAssertEqual(keys.activeCard, drops[1])
        try snapshot("down", duringPress: true)
        XCTAssertTrue(keys.handle(keyCode: 126))
        settle(0.05)
        try snapshot("up", duringPress: true)
        XCTAssertTrue(keys.handle(keyCode: 123))
        settle(0.05)
        try snapshot("key-agent", duringPress: true)
        settle(0.21)
        XCTAssertEqual(keys.activeCard, agents.first)
        try snapshot("agent")
        XCTAssertTrue(keys.handle(keyCode: 123))
        XCTAssertTrue(pastes.isEmpty)
        XCTAssertEqual(keys.activeCard, agents.first)
        XCTAssertTrue(keys.handle(keyCode: 76))
        settle()
        XCTAssertEqual(pastes, [[agents[0]]])
        XCTAssertFalse(window.isVisible || window.isKeyWindow)

        // Local AppKit events on the 310 pt Edge surface. Exercise the
        // actual chevron hit targets, the missing ends and the tab titles.
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        func click(_ x: CGFloat, expect card: HistoryStripCard, line: UInt = #line) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: NSPoint(x: x, y: host.bounds.height - 37), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                settle(0.04)
            }
            XCTAssertEqual(keys.activeCard?.id, card.id, line: line)
            try snapshot("click-\(Int(x))", duringPress: true)
        }
        try click(76, expect: agents[0])      // No left arrow on Agent.
        try click(128, expect: drops[0])      // Agent →
        try click(165, expect: agents[0])     // ← Drop
        try click(187, expect: drops[0])      // Drop title
        try click(210, expect: clipboard[0])  // Drop →
        try click(307, expect: clipboard[0])  // No right arrow on Clipboard.
        try click(234, expect: drops[0])      // ← Clipboard
        try click(272, expect: clipboard[0])  // Clipboard title
        try click(102, expect: agents[0])     // Agent title
        XCTAssertEqual(pastes, [[agents[0]]])

        // Mark out of display order. The focus bar stays independent of the
        // numbered badges, even as the first badge is removed and restored.
        for _ in 0..<2 { XCTAssertTrue(keys.handle(keyCode: 125)) }
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        for _ in 0..<2 { XCTAssertTrue(keys.handle(keyCode: 126)) }
        XCTAssertTrue(keys.handle(keyCode: 76, modifiers: [.command, .numericPad]))
        XCTAssertTrue(keys.handle(keyCode: 125))
        settle(0.21)
        XCTAssertEqual(keys.selectedCards(), [agents[2], agents[0]])
        XCTAssertEqual(keys.keyboardFocus, agents[1])
        try snapshot("marked-two", duringPress: true)
        XCTAssertTrue(keys.handle(keyCode: 125))
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        settle(0.21)
        XCTAssertEqual(keys.selectedCards(), [agents[0]])
        XCTAssertEqual(keys.keyboardFocus, agents[2])
        try snapshot("marked-one", duringPress: true)
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        XCTAssertTrue(keys.handle(keyCode: 124))
        settle()
        XCTAssertTrue(keys.handle(keyCode: 76, modifiers: [.command, .numericPad]))
        XCTAssertTrue(keys.handle(keyCode: 124))
        settle()
        XCTAssertTrue(keys.handle(keyCode: 36, modifiers: .command))
        let marked = [agents[0], agents[2], drops[0], clipboard[0]]
        XCTAssertEqual(keys.selectedCards(), marked)
        XCTAssertEqual(pastes, [[agents[0]]])
        XCTAssertTrue(keys.handle(keyCode: 36))
        settle()
        XCTAssertEqual(pastes, [[agents[0]], marked])
    }
}
