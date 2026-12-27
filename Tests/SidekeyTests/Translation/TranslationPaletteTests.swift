import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Sidekey

/// The real panel with synthetic text, a fake service and a private pasteboard.
/// The hosted views lay out off screen, without global monitors.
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
        controller.edgePanels.anchorOverride = { nil }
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

    func testHotkeyPrefillsBeforeEditingAndDropThenWaitsForReturn() async throws {
        try XCTSkipUnless(OnScreenWindowGuard.shared.isInstalled)
        controller.monitorGlobalMouse = { _, _ in nil }
        controller.edgePanels.anchorOverride = { EdgeAnchor(side: .right, fraction: 0.5) }
        defer { controller.dismiss(.text) }
        board.clearContents()
        board.setString("unrelated-file.pdf", forType: .string)
        let changes = board.changeCount
        await replace("old draft")
        controller.dismiss(.text)
        XCTAssertTrue(window.makeFirstResponder(nil))

        let shortcut = HotkeyShortcut.combo(HotkeyTapCombo(keyCode: UInt32(kVK_ANSI_A),
                                                           modifiers: UInt32(optionKey), keyTitle: "A"))
        let binding = try XCTUnwrap(ToolHotkeyBinding.resolve([.translate: shortcut]).first)
        XCTAssertEqual(binding.shortcut, shortcut)
        let mode = try XCTUnwrap(HoverSlotRouter.effect(for: binding.tool).hotkeyTranslationToggle)
        let selected = "Встретимся у музея 🏛️"
        // Use AppKit's accessibility provider on an unmounted read-only
        // view. No window, system-wide AX lookup or permission is needed.
        let source = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 80))
        source.isEditable = false
        source.isSelectable = true
        source.string = "Начало. " + selected + " Конец."
        source.setSelectedRange((source.string as NSString).range(of: selected))
        controller.toggle(mode) {
            XCTAssertFalse(self.window.isVisible)
            XCTAssertFalse(self.controller.presentation.isTextPresented)
            XCTAssertFalse(self.window.firstResponder === self.editor)
            return TranslationSelection.selectedText(attribute: { key in
                switch key {
                case kAXRoleAttribute: return source.accessibilityRole()?.rawValue as CFString?
                case kAXSubroleAttribute: return source.accessibilitySubrole()?.rawValue as CFString?
                case NSAccessibility.Attribute.containsProtectedContent.rawValue:
                    return NSNumber(value: source.isAccessibilityProtectedContent())
                case kAXSelectedTextAttribute: return source.accessibilitySelectedText() as CFString?
                default: XCTFail("Unexpected attribute: \(key)"); return nil
                }
            }, stringForRange: { _ in XCTFail("Native selection expected"); return nil })
        }
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(controller.text.input, selected)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: selected.utf16.count, length: 0))
        // No run loop turn between opening and the first keystroke.
        editor.insertText(",", replacementRange: NSRange(location: NSNotFound, length: 0))
        let drop = try XCTUnwrap(DropLocalEditor(focusedIn: window, isPresented: { $0.isVisible }))
        XCTAssertTrue(drop.insert(" у входа."))
        await settle()
        let draft = selected + ", у входа."
        XCTAssertEqual(controller.text.input, draft)
        XCTAssertEqual(editor.string, draft)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: draft.utf16.count, length: 0))
        XCTAssertTrue(requests.isEmpty)
        XCTAssertFalse(controller.text.isTranslating)
        XCTAssertTrue(controller.text.result.isEmpty)
        try snapshot("selection-and-drop")

        try sendReturn()
        await settle()
        XCTAssertEqual(requests, [draft])
        controller.toggle(mode) { XCTFail("Closing must not read a selection"); return "unexpected" }
        XCTAssertFalse(window.isVisible)

        controller.toggle(mode) { selected }
        await settle()
        XCTAssertEqual(editor.string, selected)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: selected.utf16.count, length: 0))
        XCTAssertTrue(controller.text.result.isEmpty)
        XCTAssertEqual(requests, [draft])
        try snapshot("selection-only")
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertEqual(board.string(forType: .string), "unrelated-file.pdf")
    }

    func testEmptySelectionClickAndSubtitlesPreserveTheDraft() async throws {
        try XCTSkipUnless(OnScreenWindowGuard.shared.isInstalled)
        controller.monitorGlobalMouse = { _, _ in nil }
        defer { controller.dismiss(.text); controller.dismiss(.subtitles) }
        await replace("draft")
        for selection in [nil, "", " \n "] {
            controller.toggle(.text) { selection }
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertEqual(controller.text.input, "draft")
            controller.toggle(.text)
        }
        controller.toggle(.subtitles) { XCTFail("Subtitles must not read a selection"); return "unexpected" }
        controller.show(.text) // Tool click, search and link
        await settle()
        XCTAssertEqual(editor.string, "draft")
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(controller.subtitleWindow.isVisible)
    }

    private func sendReturn(_ modifiers: NSEvent.ModifierFlags = []) throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
    }

    func testEdgeFollowsRingWhileEditingAndKeepsNotchSize() async throws {
        let notch = window.frame
        let nativeEditor = editor
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        controller.edgePanels.anchorOverride = { anchor }
        controller.resize(for: .text)
        await settle()
        let initial = window.frame
        XCTAssertEqual(initial.size, EdgeTranslationLayout.editorSize)
        XCTAssertEqual(initial.height, 84)
        XCTAssertFalse(window.hasShadow)
        XCTAssertLessThan(initial.width, notch.width)
        XCTAssertLessThan(initial.height, notch.height)
        let ring = anchor.inputLayout(in: controller.islandScreen()).ring
        XCTAssertEqual(initial.maxY, ring.maxY, accuracy: 1)
        XCTAssertEqual(initial.maxX + EdgeInputLayout.gap, ring.minX, accuracy: 1)
        await replace(paragraph)
        XCTAssertGreaterThan(window.frame.height, initial.height)
        XCTAssertEqual(window.frame.maxY, initial.maxY, accuracy: 1)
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
        controller.edgePanels.anchorOverride = { nil }
        controller.resize(for: .text)
        await settle()
        XCTAssertEqual(window.frame.size, notch.size)
        XCTAssertTrue(window.hasShadow)
        controller.edgePanels.anchorOverride = { anchor }
        controller.resize(for: .text)
        await settle()
        XCTAssertEqual(window.frame.width, 415)
        XCTAssertEqual(window.frame.height, initial.height)
    }

    func testCompactWrappedAndPastedText() async throws {
        let initial = window.frame
        XCTAssertEqual(initial.size, NSSize(width: 560, height: 140))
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
        XCTAssertEqual(inputFrame.width, 560)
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
        let positions: [(String, NSRect, NSPoint)] = [
            ("screen", main, NSPoint(x: main.midX, y: main.midY)),
            ("drag", main, NSPoint(x: 880, y: 510)),
            ("edge", main, NSPoint(x: 440, y: 100)),
            ("top", main, NSPoint(x: 440, y: 800)),
            ("second", other, NSPoint(x: -750, y: 570)),
            ("selected", other, NSPoint(x: other.midX, y: other.midY)),
        ]

        for (name, screen, point) in positions {
            if name == "selected" {
                controller.islandScreen = { other }
                controller.resize(for: .text)
                controller.presentation.isTextPresented = true
            } else if name != "screen" {
                // AppKit frame after dragging the compact palette by its background.
                window.setFrameOrigin(NSPoint(x: point.x - window.frame.width / 2,
                                               y: point.y - window.frame.height / 2))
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
        try snapshot("url")
        await replace(String(repeating: paragraph + " ", count: 120))
        XCTAssertEqual(window.frame, capped)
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
        XCTAssertGreaterThanOrEqual(viewport.contentSize.height, 4 * 26)
        try snapshot("breaks")
        editor.deleteBackward(nil)
        await settle()
        XCTAssertEqual(controller.text.input, "Привет!\n\nЗавтра?")
        XCTAssertEqual(viewport.contentSize.height, 3 * 26)
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        await settle()
        XCTAssertEqual(controller.text.input, "")
        XCTAssertEqual(window.frame.height, 140)
        XCTAssertTrue(requests.isEmpty)
    }

    func testTypingSelectionReplacementAndEscape() async throws {
        for word in paragraph.split(separator: " ") {
            editor.insertText(String(word) + " ", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        await settle()
        XCTAssertEqual(controller.text.input, paragraph + " ")
        XCTAssertGreaterThan(window.frame.height, 140)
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
        let expected = controller.subtitleFrame()
        controller.resize(for: .subtitles)
        await settle()
        XCTAssertEqual(controller.subtitleWindow.frame, expected)
        XCTAssertTrue(controller.frameTracker.isEnabled)
        XCTAssertTrue(controller.presentation.isTextPresented)
        XCTAssertEqual(window.frame.width, 560)
        XCTAssertGreaterThan(window.frame.height, 300)
        XCTAssertEqual(editor.string, itinerary)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertTrue(requests.isEmpty)
    }
}
