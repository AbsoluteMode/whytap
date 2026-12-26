import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditTerminalTests: XCTestCase {
    @MainActor
    private final class Screen {
        let app = AutoPasteEngine.RememberedTarget(pid: 477, name: "Terminal")
        var prefix = "Предыдущее сообщение\n❯ то, что вставлено через ⌘V 👋 "
        var input = ""
        var suffix = "\n────────────────\nstatus\n\n\n"
        var value: String { prefix + input + suffix }
        var caret: NSRange?
        var focused = true
        var terminal = true
        var chat = false
        var remote = false
        var clipboard = ""
        var changeCount = 0
        var moves = [Int]()
        var pastes = [String]()
        var onMove: (() -> Void)?
        var beforePaste: (() -> Void)?
        var hasLines = true
        var reads = [NSRange]()
        var measured = [NSRange]()
        var bounds: ((NSRange) -> CGRect?)?

        func row(_ index: Int) -> NSRange? {
            guard hasLines, index >= 0, index < value.utf16.count else { return nil }
            return (value as NSString).lineRange(for: NSRange(location: index, length: 1))
        }

        func target(_ text: String) throws -> DropEditTarget {
            var field = DropEditTarget.Field(selection: {
                self.caret ?? NSRange(location: self.prefix.utf16.count + self.input.utf16.count, length: 0)
            }, count: { self.value.utf16.count }, text: { span in
                self.reads.append(span)
                guard NSMaxRange(span) <= self.value.utf16.count else { return nil }
                return (self.value as NSString).substring(with: span)
            }, select: { _ in XCTFail("A Terminal selection is only for copying"); return false },
            bounds: { span in self.measured.append(span); return self.bounds?(span) }, focused: { self.focused })
            if terminal {
                field.terminalRow = row
                field.chatCommand = { self.chat }
            }
            return try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: text))
        }

        func chatTarget(_ speech: String = "В пятницу.") throws -> DropEditTarget {
            let rail = String(repeating: "─", count: 60) + "\n"
            chat = true
            prefix = rail + "> Из буфера. "
            suffix = "\n" + rail + "status\n\n"
            let pending = try target(speech)
            input = speech
            return pending
        }

        func chatEngine() -> AutoPasteEngine {
            AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { self.app },
                activate: { _ in XCTFail("Do not chase focus"); return false },
                isTerminated: { _ in false }, permissionGranted: { _ in true },
                pasteboardWrite: { value in
                    self.clipboard = value
                    self.changeCount += 1
                    return (self.changeCount - 1, self.changeCount)
                }, postEvent: { _, _, _ in XCTFail("No global event") },
                postEventToPid: { key, down, _, pid in
                    XCTAssertEqual(pid, self.app.pid)
                    XCTAssertTrue(key == 9 || key == 55)
                    if key == 55 && down { self.beforePaste?() }
                    if key == 9 && down {
                        self.pastes.append(self.clipboard)
                        if let caret = self.caret {
                            self.input = (self.input as NSString).substring(to: caret.location - self.prefix.utf16.count)
                        }
                        self.input += self.clipboard
                        self.caret = nil
                    }
                }, sleepUs: { _ in }, asyncSleepMs: { _ in await Task.yield() },
                nowMs: { 0 }, logEmit: { _, _ in },
                pasteboardSnapshot: { self.remote ? nil : PasteboardSnapshot(items: []) },
                targetBundleID: { _ in "com.apple.Terminal" },
                postUnicode: { keys, pid in
                    XCTAssertEqual(pid, self.app.pid)
                    let left = "\u{1b}[1;2D"
                    guard let steps = (1...5).first(where: { keys == String(repeating: left, count: $0) }) else {
                        XCTFail("Unexpected input"); return false
                    }
                    self.moves.append(steps)
                    let offset = self.caret.map { $0.location - self.prefix.utf16.count } ?? self.input.utf16.count
                    let remaining = (self.input as NSString).substring(to: offset).dropLast(steps)
                    self.caret = NSRange(location: self.prefix.utf16.count + remaining.utf16.count, length: 0)
                    self.onMove?()
                    return true
                }, currentChangeCount: { self.changeCount }, restoreTiming: .init(fallbackMs: 1))
        }
    }

    func testChatReplacesOnlyTheDictatedTailAndCanContinue() async throws {
        let editor = Screen()
        let target = try editor.chatTarget()
        let prefix = editor.prefix
        let engine = editor.chatEngine()
        let result = await target.replace(with: "В субботу.", using: engine)
        let corrected = try XCTUnwrap(result)
        XCTAssertEqual(corrected.previousDictation, "В субботу.")
        XCTAssertEqual(editor.moves, [5, 3])
        XCTAssertEqual(editor.pastes, ["субботу."])
        XCTAssertEqual(editor.input, "В субботу.")
        let third = await corrected.replace(with: "В субботу. Утром.", using: engine, appendOnly: true)
        XCTAssertEqual(third?.previousDictation, "В субботу. Утром.")
        XCTAssertEqual(editor.pastes, ["субботу.", " Утром."])
        XCTAssertEqual(editor.prefix, prefix)
        await engine.waitForPendingRestore()
    }

    func testLiveChatEditAndCancelKeepTheManualPasteOutOfBothWrites() async throws {
        let editor = Screen()
        let target = try editor.chatTarget()
        let original = editor.value
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let route = DropEditRequest.Route(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))
        let engine = editor.chatEngine()
        session.offer(target) { route }
        session.begin(recipient: editor.app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        XCTAssertEqual(context.target.previousDictation, "В пятницу.")
        let edit = DropEditRequest.Result(action: .edit, text: "В субботу.", chunk: nil, formatting: .plain)
        let applied = await session.applyLive(edit, to: context, using: engine) { true }
        XCTAssertTrue(applied)
        XCTAssertEqual(context.target.previousDictation, "В субботу.")
        let restored = await session.rollbackLive(context, using: engine) { true }
        XCTAssertTrue(restored)
        XCTAssertEqual(editor.value, original)
        XCTAssertEqual(editor.pastes, ["субботу.", "пятницу."])
        await engine.waitForPendingRestore()
    }

    func testChatShorteningAndUnicodePreserveAnUnchangedManualPrefix() async throws {
        for (original, replacement, steps, paste) in [
            ("Раз. Два.", "Раз.", 6, "."),
            ("Встреча 🦊.", "Встреча 🐈!", 2, "🐈!"),
            ("Тест", "Тест.", 0, "."),
            ("Было", "Стало", 4, "Стало")
        ] {
            let editor = Screen()
            let target = try editor.chatTarget(original)
            let engine = editor.chatEngine()
            let updated = await target.replace(with: replacement, using: engine)
            XCTAssertEqual(updated?.previousDictation, replacement)
            XCTAssertEqual(editor.moves.reduce(0, +), steps)
            XCTAssertEqual(editor.pastes, [paste])
            XCTAssertEqual(editor.input, replacement)
            await engine.waitForPendingRestore()
        }
    }

    func testChatSelectionRequiresCommandPromptAndSafePaste() async throws {
        XCTAssertTrue(DropEditTerminal.isChatCommand("folder — agy — title — 80×24"))
        XCTAssertTrue(DropEditTerminal.isChatCommand("folder — shell ▸ agy — 80×24"))
        XCTAssertFalse(DropEditTerminal.isChatCommand("agy — zsh — 80×24"))
        XCTAssertFalse(DropEditTerminal.isChatCommand("folder — agy ▸ zsh — 80×24"))
        XCTAssertFalse(DropEditTerminal.isChatCommand("folder — agy-demo — 80×24"))
        for mode in ["shell", "missing rail", "remote clipboard", "newline", "escape"] {
            let editor = Screen()
            let target = try editor.chatTarget()
            var change = "В субботу."
            switch mode {
            case "shell": editor.chat = false
            case "missing rail": editor.prefix = editor.prefix.replacingOccurrences(of: "─", with: "-")
            case "remote clipboard": editor.remote = true
            case "newline": change += "\n"
            case "escape": change += "\u{1b}[D"
            default: XCTFail()
            }
            let result = await target.replace(with: change, using: editor.chatEngine())
            XCTAssertNil(result, mode)
            XCTAssertTrue(editor.moves.isEmpty, mode)
            XCTAssertTrue(editor.pastes.isEmpty, mode)
            XCTAssertEqual(editor.input, "В пятницу.")
        }
    }

    func testShiftLeftCrossesTheGutterWithoutSelectingManualWords() throws {
        let editor = Screen()
        let text = "План на пятницу."
        let offset = editor.prefix.utf16.count
        let range = NSRange(location: offset, length: text.utf16.count)
        for (input, gap) in [("План на\n  пятницу.", 2), ("План на \n  пятницу.", 3)] {
            editor.input = input
            let end = offset + input.utf16.count
            let screen = try XCTUnwrap(DropEditTerminal(range: range, text: text,
                expectedCount: NSMaxRange(range) + 30, count: end + 30,
                caret: NSRange(location: end, length: 0),
                read: { (editor.value as NSString).substring(with: $0) }, row: editor.row))
            let change = try XCTUnwrap(DropEditTerminal.ChatChange(from: text, to: "Новый план.",
                                                                  range: range, screen: screen))
            XCTAssertEqual(change.positions[8], offset + 8 + gap)
            XCTAssertEqual(change.positions[9], offset + 7)
            XCTAssertEqual(change.landing.location, offset)
            XCTAssertEqual(change.steps, text.count)
        }
    }

    func testOnlyAShortenedLineCanRetainClearedCellsOutsideTheCorrection() async throws {
        let editor = Screen()
        let target = try editor.chatTarget("Раз.")
        editor.suffix = " " + editor.suffix
        XCTAssertEqual(target.check(), .length)
        let actual = await target.confirmed(afterShortening: true)
        let pinned = try XCTUnwrap(actual)
        XCTAssertEqual(pinned.previousDictation, "Раз.")
        XCTAssertTrue(pinned.matches())
        editor.suffix.replaceSubrange(editor.suffix.startIndex...editor.suffix.startIndex, with: "!")
        XCTAssertEqual(pinned.check(), .content)
        let invalid = await target.confirmed(afterShortening: true)
        XCTAssertNil(invalid)
    }

    func testChatDoesNotPasteAcrossChangesDuringSelectionOrBeforeV() async throws {
        for mode in ["focus", "command", "clipboard", "content", "selection", "ignored", "before V"] {
            let editor = Screen()
            let target = try editor.chatTarget()
            editor.onMove = { [unowned editor] in
                switch mode {
                case "focus": editor.focused = false
                case "command": editor.chat = false
                case "clipboard": editor.changeCount += 1
                case "content": editor.input = "В субботу."
                case "selection": editor.caret = NSRange(location: editor.prefix.utf16.count - 1, length: 0)
                case "ignored": editor.caret = nil
                default: break
                }
            }
            if mode == "before V" { editor.beforePaste = { [unowned editor] in editor.caret = nil } }
            let result = await target.replace(with: "В понедельник.", using: editor.chatEngine())
            XCTAssertNil(result, mode)
            XCTAssertEqual(editor.moves, ["before V", "ignored"].contains(mode) ? [5, 2] : [5], mode)
            XCTAssertTrue(editor.pastes.isEmpty, mode)
            XCTAssertEqual(editor.input, mode == "content" ? "В субботу." : "В пятницу.")
        }
    }

    func testWrappedPasteConfirmsOnlyDictationAndMapsItsLettersAcrossRows() async throws {
        let editor = Screen()
        let speech = "Встреча в пятницу. Напомни утром!"
        let pending = try editor.target(speech)
        editor.input = "Встреча в \n  пятницу. На\n  помни утром!"
        editor.suffix.removeLast(2) // Two blank screen rows became part of the input.
        let confirmed = await pending.confirmed()
        let target = try XCTUnwrap(confirmed)
        XCTAssertEqual(target.previousDictation, speech)
        XCTAssertEqual(target.range, NSRange(location: editor.prefix.utf16.count, length: speech.utf16.count))
        XCTAssertTrue(target.matches())
        XCTAssertTrue(editor.reads.allSatisfy { $0.location >= editor.prefix.utf16.count })
        let display = target.forDisplay()
        for word in ["Встреча", "пятницу", "помни", "утром"] {
            let logical = (speech as NSString).range(of: word)
            _ = display.field.bounds(NSRange(location: target.range.location + logical.location, length: logical.length))
            XCTAssertEqual(editor.measured.last, (editor.value as NSString).range(of: word))
        }
        editor.input = editor.input.replacingOccurrences(of: "пятницу", with: "субботу")
        XCTAssertEqual(target.check(), .content)
    }

    func testLongHighlightUsesConfirmedRowsAndOnlyMeasuresTheirEdges() async throws {
        let editor = Screen()
        let parts = Array(repeating: String(repeating: "а", count: 60), count: 12)
        let pending = try editor.target(parts.joined())
        editor.input = parts.joined(separator: "\n  ")
        let anchor = editor.prefix.utf16.count
        editor.bounds = { span in
            let local = span.location - anchor
            guard local >= 0, local % 63 < 60 else { return nil }
            return CGRect(x: (local % 63) * 7, y: (local / 63) * 14, width: 7, height: 14)
        }
        let confirmed = await pending.confirmed()
        let display = try XCTUnwrap(confirmed).forDisplay()
        editor.measured.removeAll()
        let lines = await display.lineRects()
        XCTAssertEqual(lines.map(\.local), parts.indices.map { NSRange(location: $0 * 60, length: 60) })
        XCTAssertEqual(lines.map(\.rect), parts.indices.map { CGRect(x: 0, y: $0 * 14, width: 420, height: 14) })
        XCTAssertLessThanOrEqual(editor.measured.count, 2 * parts.count + 2)
    }

    func testTerminalMustVerifyRowsCaretAndOriginalFieldEveryTime() async throws {
        let editor = Screen()
        let pending = try editor.target("one two")
        editor.input = "one \n  two"
        let confirmed = await pending.confirmed()
        let target = try XCTUnwrap(confirmed)
        editor.caret = NSRange(location: editor.prefix.utf16.count + 7, length: 0)
        XCTAssertEqual(target.check(), .selection)
        editor.caret = nil
        editor.focused = false
        XCTAssertEqual(target.check(), .focus)
        editor.focused = true
        editor.input = "one\n   two"
        XCTAssertEqual(target.check(), .content)
        editor.input = "one \n  two"
        editor.suffix.append("!")
        XCTAssertEqual(target.check(), .length)
    }

    func testChatPromptDrawsAnUndrawnSpaceOrMovesTheFirstWordToAnotherRow() async throws {
        for (before, after) in [(">\n", "> "), ("> текст\n", "> текст   "), ("> пример\n", "> пример\n  "),
                                ("> вставка слово", "> вставка \n  слово")] {
            let editor = Screen()
            editor.prefix = before
            let speech = "Короткая реплика"
            let suffix = editor.suffix
            // An undrawn prompt space uses the row's terminator. When
            // the word wraps instead, a blank screen row is consumed.
            if before.last == "\n", !after.contains("\n") { editor.suffix.removeFirst() }
            let target = try editor.target(speech)
            editor.prefix = after
            editor.suffix = suffix
            editor.input = speech
            let confirmed = await target.confirmed()
            let bound = try XCTUnwrap(confirmed, before)
            XCTAssertTrue(bound.matches())
            XCTAssertEqual(bound.previousDictation, speech)
            _ = bound.forDisplay().field.bounds(bound.range)
            XCTAssertEqual(editor.measured.last, (editor.value as NSString).range(of: speech))
        }
    }

    func testChangedPromptCannotExplainAnArbitraryShift() async throws {
        let screen = Screen()
        screen.prefix = "> текст\n"
        let target = try screen.target("Фраза")
        screen.prefix = "> текст! "
        screen.input = "Фраза"
        let confirmed = await target.confirmed()
        XCTAssertNil(confirmed)
    }

    func testEditorNameAloneCannotRelaxDraftVerification() async throws {
        let editor = Screen()
        editor.terminal = false
        let pending = try editor.target("one two")
        editor.input = "one \n  two"
        let result = await pending.confirmed()
        XCTAssertNil(result)
    }

    func testMappingRequiresExactUTF16AndAProvenLineBreakAtTheOriginalOffset() {
        let editor = Screen()
        func screen(_ recorded: String, _ rendered: String, consumed: Int = 0,
                    selected: Int = 0, shifted: Int = 0) -> DropEditTerminal? {
            editor.input = rendered
            let range = NSRange(location: editor.prefix.utf16.count, length: recorded.utf16.count)
            let end = editor.prefix.utf16.count + rendered.utf16.count
            return DropEditTerminal(range: range, text: recorded, expectedCount: NSMaxRange(range) + 20,
                count: end + 20 - consumed, caret: NSRange(location: end + shifted, length: selected),
                read: { span in (editor.value as NSString).substring(with: span) }, row: editor.row)
        }
        XCTAssertNotNil(screen("за  домом", "за\n    домом", consumed: 1))
        XCTAssertNotNil(screen("👋 на месте", "👋 на ме\nсте"))
        XCTAssertNil(screen("one two", "one\ntwo"))
        XCTAssertNil(screen("one two", "one\n\t two"))
        XCTAssertNil(screen("abc", "a\n> bc"))
        XCTAssertNil(screen("abc", "abc\n  "))
        XCTAssertNil(screen("abc", "ab\n  c", selected: 1))
        XCTAssertNil(screen("abc", "ab\n  c", shifted: 1))
        XCTAssertNil(screen("abc", "ab\n  c", consumed: 2))
        XCTAssertNil(screen("abc", "ab\n  c", consumed: -1))
        XCTAssertNil(screen("abc", "abc\n abc"))
        XCTAssertNil(screen("é.", "e\u{301}\n."))
        editor.hasLines = false
        XCTAssertNil(screen("abc", "ab\n  c"))
    }

    func testOfferAfterManualPasteCanBeClaimedAndExtendedAcrossTwoRepeats() async throws {
        let editor = Screen()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let route = DropEditRequest.Route(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))
        var speech = "Первая фраза."
        let target = try editor.target(speech)
        editor.input = "Первая\n   фраза."
        editor.suffix.removeLast()
        var pasted = ""
        var changeCount = 0
        let engine = AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { editor.app },
            activate: { _ in XCTFail("Do not chase focus"); return false },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { value in
                pasted = value
                changeCount += 1
                return (changeCount - 1, changeCount)
            }, postEvent: { _, _, _ in XCTFail("No global event") },
            postEventToPid: { key, down, _, pid in
                XCTAssertEqual(pid, editor.app.pid)
                if key == 9 && down {
                    editor.input += "\n  " + pasted
                    editor.suffix.removeLast()
                }
            }, sleepUs: { _ in }, asyncSleepMs: { _ in await Task.yield() },
            nowMs: { 0 }, logEmit: { _, _ in }, currentChangeCount: { changeCount },
            restoreTiming: .init(fallbackMs: 1))
        session.offer(target) { route }
        for part in [" Вторая.", " Третья."] {
            for _ in 0..<100 where !session.offersEdit { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(session.offersEdit)
            session.begin(recipient: editor.app, at: .now)
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            XCTAssertEqual(context.target.previousDictation, speech)
            speech += part
            let delivered = await session.apply(.init(action: .append, text: speech, chunk: part,
                                                      formatting: .plain), to: context, using: engine) { true }
            XCTAssertTrue(delivered)
            XCTAssertEqual(pasted, part)
        }
        XCTAssertTrue(editor.reads.allSatisfy { $0.location >= editor.prefix.utf16.count })
        await engine.waitForPendingRestore()
    }
}
