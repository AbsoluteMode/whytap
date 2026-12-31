import AppKit
import XCTest
@testable import Sidekey

/// The real panel with synthetic text, a fake service and a private pasteboard.
/// No call to show(): the hosted views lay out off screen, without global monitors.
@MainActor
final class TranslationPaletteTests: XCTestCase {
    private let suite = "TranslationPalette-" + UUID().uuidString
    private var controller: TranslationWindowController!
    private var board: NSPasteboard!
    private var window: NSWindow { controller.window }
    private var editor: TranslationInputEditor { controller.presentation.inputEditor! }
    private var viewport: NSScrollView { editor.enclosingScrollView! }
    private let paragraph = "В субботу музей открыт до восьми вечера. У главного входа встретимся в пять, а потом пройдём через парк к набережной."
    private let itinerary = """
    В субботу музей открыт до восьми вечера. У главного входа встретимся в пять, а потом пройдём через парк к набережной.

    Билеты я купил на всю группу. В кассу можно не заходить, просто покажите код на телефоне. Рюкзаки придётся оставить в гардеробе.

    Если пойдёт дождь, после экскурсии зайдём в кафе напротив музея. Там есть большой стол у окна с видом на реку. На всякий случай я забронировал его на семь вечера.
    """
    private let translation = """
    The museum is open until eight on Saturday. Let’s meet at the main entrance at five, then walk through the park to the river.

    I bought tickets for the whole group. Just show the code on your phone at the entrance. Leave your backpacks in the cloakroom.

    If it rains, we can go to the café opposite the museum after the tour. I booked the big table overlooking the river for seven, just in case.
    """
    private var requests = [String]()

    override func setUp() async throws {
        _ = NSApplication.shared
        board = NSPasteboard(name: .init(suite))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(560, forKey: TranslationWindowController.textWidthKey)
        let model = TextTranslationModel(makeService: { [unowned self] in
            self.requests.append(self.controller.text.input)
            return Response(answer: self.translation)
        })
        controller = TranslationWindowController(textModel: model, defaults: defaults, pasteboard: board,
                                                  openSettings: { _ in }, activityChanged: { _ in })
        controller.edgePanels.anchorOverride = { EdgeAnchor(side: .right, fraction: 0.5) }
        model.restore(languages: ["en", "ru"], chosen: "en")
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        controller.displays = { [.init(id: "test", frame: screen)] }
        controller.islandScreen = { screen }
        controller.resize(for: .text)
        controller.prepareTextInput()
        await settle()
        XCTAssertTrue(window.firstResponder === editor)
    }

    override func tearDown() async throws {
        controller?.window.close()
        controller = nil
        board?.releaseGlobally()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private struct Response: TextTranslating {
        let answer: String
        func translate(_ text: String, target: TranslationTarget) async throws -> String { answer }
    }

    private func settle() async {
        for _ in 0..<4 {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func replace(_ string: String) async {
        editor.insertText(string, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await settle()
        XCTAssertEqual(controller.text.input, string)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: string.utf16.count, length: 0))
    }

    private func snapshot(_ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_TRANSLATION_RENDER_DIR"] else { return }
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }

    private func resultScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll !== viewport { return scroll }
        return view.subviews.lazy.compactMap(resultScrollView).first
    }

    private func sendReturn(_ modifiers: NSEvent.ModifierFlags = []) throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
    }

    func testEdgeFollowsRingWhileEditingAndKeepsTheChosenWidthOnSideChanges() async throws {
        let nativeEditor = editor
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        controller.edgePanels.anchorOverride = { anchor }
        controller.resize(for: .text)
        await settle()
        let initial = window.frame
        XCTAssertEqual(initial.size, EdgeTranslationLayout.editorSize)
        XCTAssertEqual(initial.height, 84)
        XCTAssertFalse(window.hasShadow)
        let ring = anchor.renderedCommandRing(in: controller.islandScreen())
        XCTAssertEqual(initial.midY, ring.midY, accuracy: 1)
        XCTAssertEqual(initial.maxX + EdgeInputLayout.gap, ring.minX, accuracy: 1)
        await replace(paragraph)
        XCTAssertGreaterThan(window.frame.height, initial.height)
        XCTAssertEqual(window.frame.midY, initial.midY, accuracy: 1)
        let draftHeight = window.frame.height
        try sendReturn()
        await settle()
        XCTAssertEqual(controller.text.result, translation)
        XCTAssertGreaterThan(window.frame.height, draftHeight)
        XCTAssertTrue(nativeEditor === editor)
        XCTAssertTrue(controller.islandScreen().contains(window.frame))
        await replace("")
        XCTAssertEqual(window.frame, initial)
        window.setContentSize(NSSize(width: 415, height: initial.height))
        await settle()
        for side in [IslandPosition.left, .top, .bottom, .right] {
            controller.edgePanels.anchorOverride = { EdgeAnchor(side: side, fraction: 0.5) }
            controller.resize(for: .text)
            await settle()
            XCTAssertEqual(controller.presentation.edge.side, side)
            XCTAssertEqual(window.frame.width, 415)
            XCTAssertEqual(window.frame.height, initial.height)
            XCTAssertFalse(window.hasShadow)
            XCTAssertTrue(nativeEditor === editor)
        }
    }

    func testCompactWrappedAndPastedText() async throws {
        let initial = window.frame
        XCTAssertEqual(initial.size, EdgeTranslationLayout.editorSize)
        try snapshot("empty")
        await replace("До встречи в субботу!")
        XCTAssertEqual(window.frame, initial)
        try snapshot("short")
        await replace(paragraph)
        XCTAssertGreaterThan(window.frame.height, initial.height)
        XCTAssertEqual(window.frame.midY, initial.midY, accuracy: 1)
        try snapshot("paragraph")
        board.clearContents()
        XCTAssertTrue(board.setString(itinerary, forType: .string))
        editor.selectAll(nil)
        XCTAssertTrue(editor.readSelection(from: board, type: .string))
        await settle()
        XCTAssertEqual(controller.text.input, itinerary)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: itinerary.utf16.count, length: 0))
        let inputFrame = window.frame
        XCTAssertEqual(inputFrame.width, EdgeTranslationLayout.editorSize.width)
        try snapshot("long")
        XCTAssertGreaterThan(viewport.contentSize.height, 200)
        XCTAssertLessThanOrEqual(viewport.contentSize.height, 270)
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        XCTAssertTrue(requests.isEmpty)
        try sendReturn()
        await settle()
        try snapshot("answer")
        XCTAssertEqual(requests, [itinerary])
        XCTAssertGreaterThan(window.frame.height, inputFrame.height)
        XCTAssertEqual(window.frame.width, inputFrame.width)
        XCTAssertEqual(controller.text.result, translation)
        let resultScroll = try XCTUnwrap(resultScrollView(in: try XCTUnwrap(window.contentView)))
        let document = try XCTUnwrap(resultScroll.documentView)
        XCTAssertGreaterThan(document.frame.height, resultScroll.contentSize.height)
        let start = resultScroll.documentVisibleRect
        let input = editor.visibleRect
        document.scroll(NSPoint(x: 0, y: document.bounds.maxY))
        await settle()
        XCTAssertGreaterThan(resultScroll.documentVisibleRect.minY, start.minY)
        XCTAssertEqual(editor.visibleRect, input)
        document.scroll(.zero)
        await settle()
        XCTAssertEqual(resultScroll.documentVisibleRect, start)
        await replace("Спасибо!")
        XCTAssertEqual(window.frame.size, initial.size)
        XCTAssertEqual(editor.visibleRect.minY, 0)
        XCTAssertEqual(requests.count, 1)
    }

    func testPanelCenterThroughRepeatedPastesResultsAndDrags() async throws {
        let main = controller.islandScreen()
        let other = NSRect(x: -1280, y: 120, width: 1280, height: 800)
        controller.displays = { [.init(id: "main", frame: main), .init(id: "other", frame: other)] }
        let lines = (1...15).map { "Строка \($0) из 15" }.joined(separator: "\n")
        func attachedCenter(in screen: NSRect) -> NSPoint {
            let anchor = controller.edgePanels.anchor
            let ring = anchor.renderedCommandRing(in: screen)
            return NSPoint(x: ring.minX - EdgeInputLayout.gap - window.frame.width / 2, y: ring.midY)
        }
        let positions: [(String, NSRect, NSPoint)] = [
            ("screen", main, attachedCenter(in: main)),
            ("drag", main, NSPoint(x: 880, y: 510)),
            ("edge", main, NSPoint(x: 440, y: 100)),
            ("top", main, NSPoint(x: 440, y: 800)),
            ("second", other, NSPoint(x: -750, y: 570)),
            ("selected", other, attachedCenter(in: other)),
        ]

        controller.edgePanels.willShow(controller.textPanel, mode: .text, opening: true)
        defer { controller.edgePanels.hidden(controller.textPanel, mode: .text) }
        for (name, screen, point) in positions {
            if name == "selected" {
                controller.islandScreen = { other }
                controller.resize(for: .text)
                controller.presentation.isTextPresented = true
            } else if name != "screen" {
                // AppKit frame after dragging the compact palette by its background.
                window.setFrameOrigin(NSPoint(x: point.x - window.frame.width / 2,
                                               y: point.y - window.frame.height / 2))
                controller.edgePanels.moved(controller.textPanel, mode: .text, manual: true)
            }
            func check(_ step: String) throws {
                let frame = window.frame
                let half = frame.height / 2
                let y = min(max(point.y, screen.minY + 24 + half), screen.maxY - 24 - half)
                XCTAssertEqual(frame.midX, point.x, accuracy: 0.5, "\(name) \(step)")
                XCTAssertEqual(frame.midY, y, accuracy: 0.5, "\(name) \(step)")
                XCTAssertTrue(screen.contains(frame), "\(name) \(step)")
                if ProcessInfo.processInfo.environment["WHYTAP_TRANSLATION_RENDER_DIR"] != nil {
                    print("FRAME", name, step, frame.minX, frame.minY, frame.width, frame.height,
                          frame.midX, frame.midY, "target", point.x, y)
                    if name == "screen" { try snapshot("position-" + step) }
                }
            }

            try check("compact")
            for cycle in 1...2 {
                await replace(lines)
                try check("input-\(cycle)")
                try sendReturn()
                await settle()
                XCTAssertEqual(controller.text.result, translation)
                try check("result-\(cycle)")
                await replace("Привет!")
                try check("short-\(cycle)")
            }
        }
        XCTAssertEqual(requests.count, 2 * positions.count)
    }

    func testURLAndOverLimitInputAreNeverTruncatedOrSent() async throws {
        await replace("https://example.org/" + String(repeating: "abc", count: 300))
        XCTAssertGreaterThan(editor.frame.height, viewport.contentSize.height)
        XCTAssertEqual(editor.frame.width, viewport.contentSize.width)
        let capped = window.frame
        let inputSize = viewport.contentSize
        let line = try XCTUnwrap(editor.layoutManager).defaultLineHeight(for: XCTUnwrap(editor.font))
        XCTAssertEqual(inputSize.height, ceil(line * CGFloat(TranslationPaletteLayout.maximumLines)))
        try snapshot("url")
        await replace(String(repeating: paragraph + " ", count: 120))
        // The warning replaces the 28 pt language chips with a full result row.
        // Only that row grows. The editor remains capped at ten visible lines.
        let extra = EdgeInputLayout.diameter - EdgeTranslationLayout.targetHeight
        XCTAssertEqual(window.frame, capped.insetBy(dx: 0, dy: -extra / 2))
        XCTAssertEqual(viewport.contentSize, inputSize)
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        XCTAssertFalse(controller.text.canTranslate)
        try sendReturn()
        await settle()
        try snapshot("limit")
        XCTAssertTrue(requests.isEmpty)
    }

    func testNarrowerAndWiderReflowPreservesSelectionAndCaret() async throws {
        await replace(String(repeating: paragraph + " ", count: 8))
        let selection = editor.selectedRange()
        let initialHeight = editor.frame.height
        window.setContentSize(NSSize(width: 360, height: window.frame.height))
        await settle()
        XCTAssertGreaterThan(editor.frame.height, initialHeight)
        XCTAssertEqual(window.frame.width, 360)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        try snapshot("narrow")
        window.setContentSize(NSSize(width: 700, height: window.frame.height))
        await settle()
        XCTAssertLessThan(editor.frame.height, initialHeight)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        await replace(paragraph)
        let wide = window.frame.height
        window.setContentSize(NSSize(width: 360, height: wide))
        await settle()
        XCTAssertGreaterThan(window.frame.height, wide)
        XCTAssertEqual(window.frame.width, 360)
    }

    func testScrollPositionAndResultOnAShortDisplay() async throws {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 360)
        controller.displays = { [.init(id: "short", frame: frame)] }
        controller.islandScreen = { frame }
        window.setFrameOrigin(NSPoint(x: 50, y: 40))
        await replace(String(repeating: paragraph + " ", count: 10))
        XCTAssertTrue(frame.contains(window.frame))
        XCTAssertLessThanOrEqual(window.frame.height, frame.height - 48)
        try snapshot("small")
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        editor.scrollToBeginningOfDocument(nil)
        await settle()
        XCTAssertEqual(editor.visibleRect.minY, 0)
        let selected = editor.selectedRange()
        try sendReturn(.command)
        await settle()
        try snapshot("small-answer")
        XCTAssertFalse(controller.text.result.isEmpty)
        XCTAssertTrue(frame.contains(window.frame))
        XCTAssertGreaterThan(viewport.contentSize.height, 85)
        XCTAssertEqual(editor.visibleRect.minY, 0)
        XCTAssertEqual(editor.selectedRange(), selected)
        try XCTSkipUnless(OnScreenWindowGuard.shared.isInstalled)
        window.orderFrontRegardless() // intercepted by OnScreenWindowGuard for the visible-only copy target
        let hit = try XCTUnwrap(controller.hitTargets.frame(of: .copy, in: window))
        XCTAssertGreaterThan(hit.height, 85)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: hit.midX, y: hit.midY),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(click)
        }
        XCTAssertEqual(board.string(forType: .string), translation)
        XCTAssertEqual(editor.visibleRect.minY, 0)
        editor.scrollToEndOfDocument(nil)
        await settle()
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
        XCTAssertEqual(requests.count, 1)
    }

    func testReturnResultKeepsVisibleCaretOnAShortDisplay() async throws {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 420)
        controller.displays = { [.init(id: "short", frame: frame)] }
        controller.islandScreen = { frame }
        window.setFrameOrigin(NSPoint(x: 50, y: 40))
        await replace(String(repeating: paragraph + " ", count: 10))
        let oldHeight = viewport.contentSize.height
        try sendReturn()
        await settle()
        try snapshot("small-caret")
        XCTAssertTrue(frame.contains(window.frame))
        XCTAssertLessThan(viewport.contentSize.height, oldHeight)
        XCTAssertGreaterThanOrEqual(editor.visibleRect.maxY, editor.bounds.maxY - 1)
    }

    func testExplicitLineBreaksAndShrinkWhenEditing() async throws {
        await replace("Привет!\n\nЗавтра?\n")
        let line = try XCTUnwrap(editor.layoutManager).defaultLineHeight(for: try XCTUnwrap(editor.font))
        XCTAssertGreaterThanOrEqual(viewport.contentSize.height, 4 * line)
        try snapshot("breaks")
        editor.deleteBackward(nil)
        await settle()
        XCTAssertEqual(controller.text.input, "Привет!\n\nЗавтра?")
        XCTAssertEqual(viewport.contentSize.height, 3 * line)
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        await settle()
        XCTAssertEqual(controller.text.input, "")
        XCTAssertEqual(window.frame.height, EdgeTranslationLayout.editorSize.height)
        XCTAssertTrue(requests.isEmpty)
    }

    func testTypingSelectionReplacementAndEscape() async throws {
        for word in paragraph.split(separator: " ") {
            editor.insertText(String(word) + " ", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        await settle()
        XCTAssertEqual(controller.text.input, paragraph + " ")
        XCTAssertGreaterThan(window.frame.height, EdgeTranslationLayout.editorSize.height)
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        editor.insertText("И в", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(controller.presentation.isTextPresented)
        XCTAssertTrue(requests.isEmpty)
    }

    func testLayingOutSubtitlesWhileTextLayoutIsPendingPreservesBothFramesAndFocus() async throws {
        editor.insertText(itinerary, replacementRange: NSRange(location: NSNotFound, length: 0))
        let expected = EdgeTranslationLayout.frame(for: .subtitles,
            proposed: CGRect(origin: .zero, size: EdgeTranslationLayout.captionSize(setup: true)),
            in: controller.islandScreen(), anchor: controller.edgePanels.anchor, other: nil)
        controller.resize(for: .subtitles)
        await settle()
        XCTAssertEqual(controller.subtitleWindow.frame, expected)
        XCTAssertTrue(controller.frameTracker.isEnabled)
        XCTAssertTrue(controller.presentation.isTextPresented)
        XCTAssertEqual(window.frame.width, EdgeTranslationLayout.editorSize.width)
        XCTAssertGreaterThan(window.frame.height, EdgeTranslationLayout.editorSize.height + 180)
        XCTAssertEqual(editor.string, itinerary)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertTrue(requests.isEmpty)
    }
}
