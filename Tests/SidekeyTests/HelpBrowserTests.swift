import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class HelpBrowserTests: XCTestCase {
    func testAllListsEveryShortcutOnceAndTopicsKeepThemReachable() {
        var config = HotkeyConfiguration.defaults
        config.toolShortcuts = [.brightness: .combo(.optionFive), .screenshot: .combo(.optionD)]
        for connected in [true, false] {
            let rows = HelpWindowContent.hotkeyRows(for: config, includeAgent: connected)
            let all = HelpResults(rows: rows, topic: .shortcuts, query: "  ")
            let topics = HelpTopic.allCases.filter { $0 != .quick && $0 != .shortcuts }
            let byTopic = topics.flatMap { topic in
                HelpResults(rows: rows, topic: topic, query: "").sections.flatMap(\.rows)
            }
            XCTAssertEqual(all.sections.flatMap(\.rows), byTopic)
            XCTAssertEqual(byTopic.map(\.id).sorted(), rows.map(\.id).sorted())
            XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
            XCTAssertEqual(rows.contains { $0.id.hasPrefix("Useful Links") }, connected)
            XCTAssertEqual(rows.contains { $0.id == "Agent — voice" }, connected)
            XCTAssertTrue(rows.contains { $0.id == "Connection — allow" })
            XCTAssertTrue(rows.contains { $0.id == "Tool — Display" })
        }
    }

    func testSearchTracksRemapsPunctuationAndSharedKeys() {
        var config = HotkeyConfiguration.defaults
        func ids(_ query: String) -> [String] {
            let rows = HelpWindowContent.hotkeyRows(for: config)
            return HelpResults(rows: rows, topic: .history, query: query).sections.flatMap(\.rows).map(\.id)
        }
        for query in ["⌥M", "option m", "Alt+M", "OPT M"] {
            XCTAssertEqual(ids(query).first, "Meeting record", query)
        }
        config.meetingRecordShortcut = .combo(.optionPeriod)
        XCTAssertFalse(ids("⌥M").contains("Meeting record"))
        XCTAssertEqual(ids("⌥.").first, "Meeting record")
        XCTAssertEqual(ids("option period").first, "Meeting record")
        config.screenshotArrowBindings = ScreenshotArrowBindings(saved: ["up": "download"])
        let rows = HelpWindowContent.hotkeyRows(for: config)
        let up = rows.first { $0.id == "Screenshot — ↑" }
        XCTAssertEqual(up?.displayTitle, "Shot — Download")
        XCTAssertTrue(ids("download").contains("Screenshot — ↑"))
        XCTAssertEqual(ids("⌘Z").first, "Screenshot — undo")
        XCTAssertFalse(ids("⌘Z").contains("Screenshot — redo"))
        XCTAssertTrue(ids("⇧→").contains("Screenshot — move crop"))
        XCTAssertFalse(ids("⇧→").contains("Screenshot — move text"))
        XCTAssertEqual(ids("cmd+shift+z").first, "Screenshot — redo")
        XCTAssertEqual(ids("Пробел").first, "Drop — voice")
        XCTAssertEqual(ids("right command").prefix(2), ["Agent — text", "Agent — voice"])
        XCTAssertTrue(ids("Esc").contains("Close Help"))
        XCTAssertTrue(ids("⌘F").contains("Search Help"))
        let right = ids("→")
        XCTAssertTrue(right.contains("Useful Links — open"))
        XCTAssertTrue(right.contains("Screenshot — →"))
        XCTAssertTrue(right.contains("Screenshot — move text"))
        XCTAssertEqual(ids("right arrow"), right)
        XCTAssertEqual(ids("стрелка вправо"), right)
        XCTAssertFalse(right.contains("Google — text"))
        XCTAssertFalse(right.contains("Agent — voice"))
        XCTAssertFalse(right.contains("Switch — take back"))
    }

    func testSearchCanFindAnAnswerWithoutAHotkeyOrAnAgent() {
        let rows = HelpWindowContent.hotkeyRows(for: .defaults, includeAgent: false)
        func matches(_ query: String) -> HelpResults {
            HelpResults(rows: rows, topic: .shortcuts, query: query)
        }
        XCTAssertEqual(matches("не вставляется").answers.first?.destination, .feature(.history))
        XCTAssertEqual(matches("Как записать встречу?").sections.first?.rows.first?.id, "Meeting record")
        XCTAssertEqual(matches("как включить диктовку").answers.first?.destination, .feature(.drop))
        XCTAssertEqual(matches("как вставить несколько").answers.first?.destination, .feature(.history))
        XCTAssertEqual(matches("не работает микрофон").answers.first?.destination, .feature(.drop))
        XCTAssertEqual(matches("copy text").answers.first?.destination, .feature(.screenshots))
        XCTAssertEqual(matches("подключить агент").answers.first?.destination, .feature(.agent))
        XCTAssertEqual(matches("recording").answers.first?.destination, .tab(.notes))
        XCTAssertEqual(matches("скриншот скачать").sections.first?.rows.first?.id, "Screenshot — download")
        XCTAssertEqual(matches("no-such-key-3844").count, 0)
    }

    func testSearchFindsUnassignedToolsWithoutOfferingAnAction() {
        let rows = HelpWindowContent.hotkeyRows(for: .defaults)
        for (query, tool) in [("субтитры", HoverTool.subtitles), ("brightness", .brightness), ("vocab", .vocab)] {
            let results = HelpResults(rows: rows, topic: .meetings, query: query)
            XCTAssertTrue(results.tools.contains { $0.destination == .tool(tool) }, query)
            XCTAssertFalse(results.sections.flatMap(\.rows).contains { $0.tool == tool }, query)
        }
        XCTAssertNil(HelpAnswer.tool(.quit))
        XCTAssertNil(HelpAnswer.tool(.help))
        XCTAssertEqual(HelpAnswer.tool(.caseVault)?.destination, .feature(.caseVault))
        XCTAssertTrue(HelpResults(rows: rows, topic: .quick, query: "How do I copy text?").answers
            .first?.destination == .feature(.screenshots))
    }

    func testAssignedToolGoesWithItsEditorAndSearchUnderstandsItsAliases() {
        var configuration = HotkeyConfiguration.defaults
        configuration.toolShortcuts[.screenshot] = .combo(.optionD)
        let rows = HelpWindowContent.hotkeyRows(for: configuration)
        let section = HelpResults(rows: rows, topic: .screenshots, query: "").sections.first
        XCTAssertTrue(section?.rows.contains { $0.tool == .screenshot } == true)
        XCTAssertTrue(HelpResults(rows: rows, topic: .quick, query: "скриншот")
            .sections.flatMap(\.rows).contains { $0.tool == .screenshot })
        XCTAssertFalse(HelpResults(rows: rows, topic: .quick, query: "⌥D").answersFirst)
    }

    func testClearingSearchRestoresTopicAndClosingResetsTheVisit() throws {
        let controller = HelpWindowController()
        let window = try XCTUnwrap(controller.window as? HelpWindow)
        defer { window.close() }
        let state = try XCTUnwrap(window.navigation)
        state.select(.meetings)
        state.query = "history"
        XCTAssertTrue(state.isSearching)
        window.cancelOperation(nil)
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.topic, .meetings)
        state.query = "shot"
        state.select(.dictation)
        XCTAssertEqual(state.query, "")
        state.unopenedURL = HelpWindowContent.helpCenterURL
        window.close()
        XCTAssertNil(state.unopenedURL)
        XCTAssertEqual(state.topic, .quick)
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }

    func testSearchFieldReceivesFocusFindsAgainAndHandlesTwoEscapes() throws {
        let controller = HelpWindowController()
        let window = try XCTUnwrap(controller.window as? HelpWindow)
        defer { window.close() }
        controller.show()
        let state = try XCTUnwrap(window.navigation)
        let field = try XCTUnwrap(state.searchField)
        state.select(.meetings)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("paste", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(state.query, "paste")
        let find = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "а", charactersIgnoringModifiers: "а",
                                                isARepeat: false, keyCode: UInt16(kVK_ANSI_F)))
        XCTAssertTrue(window.performKeyEquivalent(with: find))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 5))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(state.topic, .meetings)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(state.topic, .quick)
    }

    func testClickOnSearchAnswerOpensOnlyItsSettingsAndClosesHelp() throws {
        var opened: [HelpDestination] = []
        let controller = HelpWindowController { opened.append($0) }
        let window = try XCTUnwrap(controller.window as? HelpWindow)
        defer { window.close() }
        // AppKit constrains a title bar to a real display. Remove only that chrome in the fixture.
        window.styleMask = .borderless
        window.setContentSize(HelpWindowContent.windowSize)
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        let view = try XCTUnwrap(window.contentView)
        window.navigation?.query = "не вставляется"
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(opened.isEmpty)
        // Click the middle of the answer text, well away from the small disclosure label.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 420, y: view.frame.height - 174), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(click)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let deadline = Date().addingTimeInterval(2)
        while opened.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        XCTAssertEqual(opened, [.feature(.history)])
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testSettingsLinksReachTheirActualScreens() {
        let settings = SettingsWindowController()
        defer { settings.close() }
        for feature in [AppFeature.drop, .history, .screenshots] {
            HelpDestination.feature(feature).open(in: settings)
            XCTAssertEqual(settings.selectedTab, .features)
            XCTAssertEqual(settings.selection.shownFeature, feature)
        }
        for tab in [SettingsWindowTab.hotkeys, .permissions, .apiAndModels, .notes] {
            HelpDestination.tab(tab).open(in: settings)
            XCTAssertEqual(settings.selectedTab, tab.resolved)
        }
        // Settings owns tool destinations, which may be a tool pane or a dedicated feature screen.
        HelpDestination.tool(.subtitles).open(in: settings)
        XCTAssertTrue(settings.selection.focusedTool == .subtitles ||
                      settings.selection.shownFeature == .translateSubtitles)
    }

    func testRenderHelp() throws {
        guard let directory = ProcessInfo.processInfo.environment["WHYTAP_HELP_RENDER_DIR"] else { return }
        let controller = HelpWindowController()
        let window = try XCTUnwrap(controller.window as? HelpWindow)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        let state = try XCTUnwrap(window.navigation)

        func render(_ name: String, _ topic: HelpTopic, query: String = "",
                    size: NSSize = HelpWindowContent.windowSize, dark: Bool = false) throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(size)
            state.select(topic)
            state.query = query
            view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.size, size)
            XCTAssertEqual(state.searchField?.stringValue, query)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }

        try render("quick-light", .quick)
        try render("quick-dark", .quick, dark: true)
        try render("dictation", .dictation, dark: true)
        try render("tools", .tools)
        try render("subtitles", .shortcuts, query: "субтитры", dark: true)
        try render("ocr", .quick, query: "copy text")
        try render("recording", .quick, query: "recording")
        try render("shot", .screenshots)
        try render("right", .shortcuts, query: "→")
        try render("record", .quick, query: "Как записать встречу?")
        try render("history", .history)
        try render("typing", .typing, dark: true)
        try render("meetings", .meetings, dark: true)
        try render("all", .shortcuts, size: NSSize(width: 960, height: 720))
        try render("small", .screenshots, size: HelpWindowContent.minimumSize)
        try render("key", .meetings, query: "⌥M", dark: true)
        try render("question", .quick, query: "не вставляется")
        try render("none", .quick, query: String(repeating: "example", count: 70), size: HelpWindowContent.minimumSize, dark: true)
        XCTAssertFalse(window.isVisible)
    }
}
