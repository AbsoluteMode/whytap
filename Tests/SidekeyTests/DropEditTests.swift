import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditTests: XCTestCase {
    @MainActor
    private final class Editor {
        let app = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")
        var value = "📌 old."
        var range = NSRange(location: 3, length: 3)
        var focused = true
        var clipboard = ""
        var richPaste: SmartRichTextPaste?
        var changeCount = 0
        var pastes = 0
        var onSettle: (() -> Void)?
        var onSelect: ((NSRange) -> Bool)?
        var onCommandDown: (() -> Void)?
        var onPaste: ((String) -> Void)?
        var onUnicode: ((String) -> Bool)?
        var geometry: (NSRange) -> CGRect? = { _ in nil }
        var field: DropEditTarget.Field {
            DropEditTarget.Field(selection: { self.range }, count: { self.value.utf16.count },
                                 text: { (self.value as NSString).substring(with: $0) },
                                 select: { range in
                                     if let onSelect = self.onSelect { return onSelect(range) }
                                     self.range = range
                                     return true
                                 }, bounds: geometry,
                                 focused: { self.focused })
        }
        func paste(_ text: String) {
            value = (value as NSString).replacingCharacters(in: range, with: text)
            range = NSRange(location: range.location + text.utf16.count, length: 0)
        }
        func drop(_ text: String) throws -> DropEditTarget {
            let item = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: text))
            paste(text)
            return item
        }
        func remoteEngine(bundleID: String = "com.openai.codex") -> AutoPasteEngine {
            AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { self.app },
                activate: { _ in XCTFail("No focus restoration"); return false },
                isTerminated: { _ in false }, permissionGranted: { _ in true },
                pasteboardWrite: { _ in XCTFail("Remote clipboard write"); return nil },
                postEvent: { _, _, _ in XCTFail("Global key") },
                postEventToPid: { _, _, _, _ in XCTFail("Unexpected Cmd+V") }, sleepUs: { _ in },
                asyncSleepMs: { _ in self.onSettle?(); await Task.yield() },
                nowMs: { 0 }, logEmit: { _, _ in }, pasteboardSnapshot: { nil },
                directInsert: { _, _ in XCTFail("Must use the bound field"); return false },
                targetBundleID: { _ in bundleID }, postUnicode: { text, pid in
                    XCTAssertEqual(pid, self.app.pid)
                    self.pastes += 1
                    self.paste(text)
                    return true
                })
        }
        func engine(bundleID: String? = nil) -> AutoPasteEngine {
            AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { self.app },
                activate: { _ in XCTFail("Edit must never restore focus"); return false },
                isTerminated: { _ in false }, permissionGranted: { _ in true },
                pasteboardWrite: { text in
                    self.clipboard = text
                    self.changeCount += 1
                    return (self.changeCount - 1, self.changeCount)
                },
                richPasteboardWrite: { content in
                    self.richPaste = content
                    self.clipboard = content.plainText
                    self.changeCount += 1
                    return (self.changeCount - 1, self.changeCount)
                },
                postEvent: { _, _, _ in XCTFail("No global events for an edit") },
                postEventToPid: { key, down, _, pid in
                    XCTAssertEqual(pid, self.app.pid)
                    if down && key == 55 { self.onCommandDown?() }
                    if down && key == 9 {
                        self.pastes += 1
                        if let onPaste = self.onPaste { onPaste(self.clipboard) }
                        else { self.paste(self.clipboard) }
                    }
                }, sleepUs: { _ in },
                asyncSleepMs: { _ in self.onSettle?(); await Task.yield() },
                nowMs: { 0 }, logEmit: { _, _ in },
                targetBundleID: { _ in bundleID }, postUnicode: { text, pid in
                    XCTAssertEqual(pid, self.app.pid)
                    guard let onUnicode = self.onUnicode else { XCTFail("Unexpected direct input"); return false }
                    return onUnicode(text)
                },
                currentChangeCount: { self.changeCount }, restoreTiming: .init(fallbackMs: 1))
        }
    }

    func testRemoteCodexAppendsUnicodeAndRebindsTheEntireLongDraft() async throws {
        let editor = Editor()
        let engine = editor.remoteEngine()
        let first = try editor.drop(String(repeating: "я", count: 1254))
        let suffix = " " + String(repeating: "Завтра 👩🏽‍💻!\n\n", count: 12)
        let chunks = try XCTUnwrap(DropUnicodeInput.chunks(suffix))
        var attempts = 0
        editor.onSelect = { _ in XCTFail("An append must not select the draft"); return false }
        let appended = await first.replace(with: first.text + suffix, using: engine, appendOnly: true,
                                           formatting: .plain, willPost: { attempts += 1 }, stillCurrent: { true })
        let draft = try XCTUnwrap(appended)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(editor.pastes, chunks.count)
        XCTAssertEqual(editor.value, "📌 " + first.text + suffix + ".")
        XCTAssertEqual(draft.range, NSRange(location: 3, length: first.range.length + suffix.utf16.count))
        XCTAssertTrue(draft.matches())

        editor.onSelect = nil
        let next = await draft.replace(with: "В пятницу", using: engine, willPost: { attempts += 1 })
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(next?.matches(), true)
        XCTAssertEqual(editor.value, "📌 В пятницу.")
    }

    func testRemoteCodexRejectsLongReplacementBeforeSelectionOrPost() async throws {
        let editor = Editor()
        let first = try editor.drop(String(repeating: "я", count: 1254))
        editor.onSelect = { _ in XCTFail("Do not select before preflight"); return false }
        let result = await first.replace(with: "Переписано " + first.text, using: editor.remoteEngine(),
                                         willPost: { XCTFail("No write attempted") })
        XCTAssertNil(result)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertTrue(first.matches())
    }

    func testRemoteCodexStopsWhenCaretMovesWithinTheSameEditorBetweenChunks() async throws {
        let editor = Editor()
        let engine = editor.remoteEngine()
        let first = try editor.drop("Начало")
        let suffix = String(repeating: " Новый текст", count: 10)
        let head = try XCTUnwrap(DropUnicodeInput.chunks(suffix)?.first)
        var attempts = 0
        let newCaret = NSRange(location: 0, length: 0)
        editor.onSettle = { [weak editor] in editor?.range = newCaret }
        let result = await first.replace(with: first.text + suffix, using: engine, appendOnly: true,
                                         willPost: { attempts += 1 })
        XCTAssertNil(result)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, "📌 Начало" + head + ".")
        XCTAssertEqual(editor.range, newCaret)
        XCTAssertTrue(engine.lastOutcome?.partialUnicode == true)
    }

    func testRemoteNativeReplacementUsesOnlyTheBoundField() async throws {
        let editor = Editor()
        var field = editor.field
        var attempts = 0
        var writes = 0
        field.insertDirect = { text in
            XCTAssertEqual(attempts, 1)
            XCTAssertEqual(editor.range, NSRange(location: 3, length: 5))
            writes += 1
            editor.paste(text)
            return true
        }
        let first = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: "Утром"))
        editor.paste(first.text)
        let updated = await first.replace(with: "Вечером", using: editor.remoteEngine(bundleID: "com.apple.TextEdit"),
                                          willPost: { attempts += 1 })
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(updated?.matches(), true)
        XCTAssertEqual(editor.value, "📌 Вечером.")
    }

    func testExactUTF16FragmentCanBeEditedTwiceWithoutRewritingItsNeighbours() async throws {
        let editor = Editor()
        let item = try editor.drop("Привет 👋🏾")
        let engine = editor.engine()
        XCTAssertTrue(item.matches())
        let updated = await item.replace(with: "Добрый день", using: engine)
        XCTAssertEqual(editor.value, "📌 Добрый день.")
        let last = await updated?.replace(with: "Hi", using: engine)
        XCTAssertEqual(editor.value, "📌 Hi.")
        XCTAssertEqual(last?.matches(), true)
        XCTAssertEqual(editor.pastes, 2)
        await engine.waitForPendingRestore()
    }

    func testAppendInsertsOnlySuffixAndNextEditIncludesBothDropsInOnePaste() async throws {
        let editor = Editor()
        let first = try editor.drop("Макет 👩🏽‍💻")
        let engine = editor.engine()
        editor.onSelect = { _ in XCTFail("Appending must leave the caret alone"); return false }
        let suffix = " пришлю завтра"
        editor.onCommandDown = { [weak editor] in XCTAssertEqual(editor?.clipboard, suffix) }
        let appended = await first.replace(with: first.text + suffix, using: engine, appendOnly: true)
        let draft = try XCTUnwrap(appended)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, "📌 Макет 👩🏽‍💻 пришлю завтра.")
        XCTAssertEqual(draft.range, NSRange(location: 3, length: (first.text + suffix).utf16.count))
        XCTAssertTrue(draft.matches())
        XCTAssertFalse(first.matches())

        editor.onSelect = nil
        editor.onCommandDown = { [weak editor] in XCTAssertEqual(editor?.range, draft.range) }
        let updated = await draft.replace(with: "Макет пришлю сегодня, жду комментариев", using: engine)
        XCTAssertEqual(updated?.matches(), true)
        XCTAssertEqual(editor.value, "📌 Макет пришлю сегодня, жду комментариев.")
        XCTAssertEqual(editor.pastes, 2)
        editor.onCommandDown = nil
        await engine.waitForPendingRestore()
    }

    func testSmartAppendFormatsOnlyTheSuffixAndBindsSilkToVisibleText() async throws {
        let editor = Editor()
        let first = try editor.drop("**буквально** 👋")
        let engine = editor.engine()
        let markdown = first.text + " **важно**"
        let visible = first.text + " важно"
        XCTAssertEqual(first.displayedReplacement(markdown, appendOnly: true, formatting: .github), markdown)
        XCTAssertEqual(first.displayedReplacement(markdown, appendOnly: true, formatting: .slack), visible)
        let draft = await first.replace(with: markdown, using: engine, appendOnly: true, formatting: .slack)
        XCTAssertEqual(editor.richPaste?.plainText, " важно")
        XCTAssertEqual(editor.value, "📌 " + visible + ".")
        XCTAssertEqual(draft?.text, visible)
        XCTAssertEqual(draft?.matches(), true)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testSmartAppendKeepsSeparatorBeforeFencedCode() async throws {
        let editor = Editor()
        let first = try editor.drop("Пример")
        let engine = editor.engine()
        let markdown = first.text + " ```swift\nlet a = 1\n```"
        let visible = "Пример let a = 1"
        XCTAssertEqual(first.displayedReplacement(markdown, appendOnly: true, formatting: .telegram), visible)
        let draft = await first.replace(with: markdown, using: engine, appendOnly: true, formatting: .telegram)
        XCTAssertEqual(editor.value, "📌 " + visible + ".")
        XCTAssertEqual(draft?.text, visible)
        XCTAssertEqual(draft?.matches(), true)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testAppendRequiresExactUTF16PrefixAndUnchangedDraftDoesNotPost() async throws {
        let editor = Editor()
        let target = try editor.drop("Café")
        let engine = editor.engine()
        let unchanged = await target.replace(with: target.text, using: engine)
        XCTAssertEqual(unchanged?.matches(), true)
        for changed in ["Tea", "Cafe\u{301} please"] {
            let result = await target.replace(with: changed, using: engine, appendOnly: true)
            XCTAssertNil(result)
        }
        XCTAssertEqual(editor.changeCount, 0)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertTrue(target.matches())
    }

    func testRetiredRepeatCannotPasteDuringSettleOrAfterCommandDown() async throws {
        for append in [true, false] {
            for duringSettle in [true, false] {
                let editor = Editor()
                let target = try editor.drop("abc")
                var active = true
                if duringSettle {
                    editor.onSettle = { active = false }
                    editor.onSelect = { _ in XCTFail("Retired take selected the draft"); return false }
                    editor.onCommandDown = { XCTFail("Retired take posted Command") }
                } else {
                    editor.onCommandDown = { active = false }
                }
                let result = await target.replace(with: append ? "abc def" : "def", using: editor.engine(),
                                                  appendOnly: append, stillCurrent: { active })
                XCTAssertNil(result)
                XCTAssertEqual(editor.pastes, 0)
                XCTAssertTrue(target.matches(), "An aborted edit should restore only its own selection")
            }
        }
    }

    func testBlankWebComposerAcceptsEditAfterPlaceholderBreakDisappears() async throws {
        let editor = Editor()
        editor.value = "\n"
        editor.range = NSRange(location: 0, length: 0)
        let phrase = "Привет, как дела?"
        let original = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: editor.field, text: phrase))
        let engine = editor.engine()

        // The first paste replaces <p><br></p> with <p>…</p> in WebKit.
        editor.value = ""
        editor.paste(phrase)
        let confirmed = await original.confirmed()
        let target = try XCTUnwrap(confirmed)
        XCTAssertTrue(target.matches())
        editor.value += "\n"
        XCTAssertFalse(target.matches(), "The placeholder exception ends at confirmation")
        editor.value = phrase
        let revised = await target.replace(with: "Как ты?", using: engine)
        XCTAssertEqual(revised?.matches(), true)
        XCTAssertEqual(editor.value, "Как ты?")
        await engine.waitForPendingRestore()
    }

    func testWebComposerEmptyLastParagraphPreservesItsPrefix() async throws {
        let editor = Editor()
        let prefix = "Первая строка 👋\n\n"
        editor.value = prefix + "\n"
        editor.range = NSRange(location: prefix.utf16.count, length: 0)
        let original = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: editor.field, text: "Черновик"))
        editor.value = prefix
        editor.paste("Черновик")
        let confirmed = await original.confirmed()
        let target = try XCTUnwrap(confirmed)
        let engine = editor.engine()
        let revised = await target.replace(with: "Вторая строка", using: engine)
        XCTAssertEqual(revised?.matches(), true)
        XCTAssertEqual(editor.value, prefix + "Вторая строка")
        await engine.waitForPendingRestore()
    }

    func testRealNewlineStaysOutsideEditAndOtherCharactersCannotDisappear() async throws {
        let editor = Editor()
        editor.value = "\n"
        editor.range = NSRange(location: 0, length: 0)
        let original = try editor.drop("Hello")
        let confirmed = await original.confirmed()
        let target = try XCTUnwrap(confirmed)
        let engine = editor.engine()
        let revised = await target.replace(with: "Hi", using: engine)
        XCTAssertEqual(revised?.matches(), true)
        XCTAssertEqual(editor.value, "Hi\n")
        await engine.waitForPendingRestore()

        editor.value = "x"
        editor.range = NSRange(location: 0, length: 0)
        let unexpected = try editor.drop("Hello")
        editor.value = "Hello"
        let rejected = await unexpected.confirmed()
        XCTAssertNil(rejected)
    }

    func testEditWaitsForPublishedSelectionBeforeCommandDown() async throws {
        let editor = Editor()
        let target = try editor.drop("Привет")
        let engine = editor.engine()
        var requests = 0
        editor.onSelect = { [weak editor] range in
            requests += 1
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(32))
                editor?.range = range
            }
            return true
        }
        var commands = 0
        editor.onCommandDown = { [weak editor] in
            commands += 1
            XCTAssertEqual(editor?.range, NSRange(location: 3, length: 6))
        }
        let result = await target.replace(with: "Здравствуйте", using: engine)
        XCTAssertEqual(result?.matches(), true)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(commands, 1)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, "📌 Здравствуйте.")
        await engine.waitForPendingRestore()
    }

    func testEditAbortsIfCommandDownChangesSelection() async throws {
        let editor = Editor()
        let target = try editor.drop("abc")
        editor.onCommandDown = { [weak editor] in editor?.range = NSRange(location: 0, length: 0) }
        let result = await target.replace(with: "wrong", using: editor.engine())
        XCTAssertNil(result)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(editor.range, NSRange(location: 0, length: 0))
        XCTAssertEqual(editor.value, "📌 abc.")
    }

    func testDelayedEditKeepsSelectionUntilComposerHandlesTheOnlyPaste() async throws {
        let editor = Editor()
        let target = try editor.drop("Возьми пример is it me.")
        let expected = editor.value.replacingOccurrences(of: "is it me", with: "из readme")
        let engine = editor.engine(bundleID: "com.openai.codex")
        let updated = "Возьми пример из readme."
        var pending: Task<Void, Never>?
        editor.onPaste = { [weak editor] text in
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(750))
                XCTAssertEqual(editor?.range, target.range)
                editor?.paste(text)
            }
        }
        let confirmed = await target.replace(with: updated, using: engine)
        await pending?.value
        editor.onPaste = nil
        XCTAssertEqual(confirmed?.text, updated)
        XCTAssertEqual(editor.value, expected)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testCodexCorrectsOnePhraseInALongDraftWithOneUnicodeEvent() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let engine = editor.engine(bundleID: "com.openai.codex")
        let prefix = "Возьми пример 𝄞 "
        let suffix = " и проверь документацию."
        let first = try editor.drop(prefix + "is it me" + suffix)
        let expected = editor.value.replacingOccurrences(of: "is it me", with: "из readme")
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let claim = await session.claim()
        let context = try XCTUnwrap(claim)
        let ready = await session.prepare(context)
        XCTAssertEqual(ready, .ready)
        let request = DropEditRequest(previous: first.text, speech: "Поменяй is it me на из readme",
                                      mode: .smart, outputLanguage: nil, formatting: .plain)
        let answer = try await request.decode(#"["edit",[["is it me","из readme"]],""]"#, fillerTerms: [])
        var writes = [String]()
        editor.onUnicode = { [weak editor] text in
            XCTAssertEqual(editor?.range, NSRange(location: first.range.location + prefix.utf16.count, length: 8))
            writes.append(text)
            editor?.paste(text)
            return true
        }
        let success = await session.apply(answer, to: context, using: engine) { true }
        editor.onUnicode = nil
        XCTAssertTrue(success)
        XCTAssertEqual(writes, ["из readme"])
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(editor.changeCount, 0)
        XCTAssertEqual(editor.value, expected)
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.target.previousDictation, answer.text)
    }

    func testCodexPatchVerifiesSurroundingDraftAndNeverReplaysIgnoredInput() async throws {
        for mutateBeforePost in [true, false] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop("One is it me")
            let engine = editor.engine(bundleID: "com.openai.codex")
            session.offer(first) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            let claim = await session.claim()
            let context = try XCTUnwrap(claim)
            let request = DropEditRequest(previous: first.text, speech: "Замени is it me на из readme",
                                          mode: .fast, outputLanguage: nil, formatting: .plain)
            let answer = try await request.decode(#"["edit",[["is it me","из readme"]],""]"#, fillerTerms: [])
            editor.onSelect = { [weak editor] range in
                editor?.range = range
                if mutateBeforePost, let editor {
                    editor.value = editor.value.replacingOccurrences(of: "One", with: "Two")
                }
                return true
            }
            var posts = 0
            editor.onUnicode = { _ in posts += 1; return true }
            let delivered = await session.apply(answer, to: context, using: engine) { true }
            XCTAssertFalse(delivered)
            XCTAssertEqual(context.mayHavePosted, !mutateBeforePost)
            if !mutateBeforePost {
                let replay = await session.apply(answer, to: context, using: engine) { true }
                XCTAssertFalse(replay)
                XCTAssertEqual(editor.range, NSRange(location: 7, length: 8))
            }
            XCTAssertEqual(posts, mutateBeforePost ? 0 : 1)
            XCTAssertEqual(editor.pastes, 0)
            XCTAssertEqual(editor.changeCount, 0)
        }
    }

    func testFullDraftPasteForOtherEditorsOrCorrectionsThatCannotUseOneEvent() async throws {
        for (app, correction) in [("com.apple.TextEdit", "из readme"), ("com.openai.codex", "A\nB"),
                                  ("com.openai.codex", String(repeating: "a", count: 33))] {
            let editor = Editor()
            let engine = editor.engine(bundleID: app)
            let first = try editor.drop("Text is it me.")
            let patch = DropEditRequest.Patch(range: NSRange(location: 5, length: 8), replacement: correction)
            let result = "Text " + correction + "."
            let updated = await first.replace(with: result, using: engine, singlePatch: patch)
            XCTAssertEqual(updated?.text, result)
            XCTAssertEqual(editor.clipboard, result)
            XCTAssertEqual(editor.pastes, 1)
            await engine.waitForPendingRestore()
        }
    }

    func testWaitingForSelectionDoesNotPasteOverANewCopy() async throws {
        let editor = Editor()
        let target = try editor.drop("abc")
        editor.onSelect = { [weak editor] range in
            if range.length == 0 { editor?.range = range; return true }
            Task { @MainActor in
                editor?.clipboard = "new copy"
                editor?.changeCount += 1
                editor?.range = range
            }
            return true
        }
        editor.onCommandDown = { XCTFail("No keys after the clipboard changes") }
        let result = await target.replace(with: "wrong", using: editor.engine())
        XCTAssertNil(result)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(editor.clipboard, "new copy")
        XCTAssertEqual(editor.range, NSRange(location: 6, length: 0))
        XCTAssertEqual(editor.value, "📌 abc.")
    }

    func testRejectsCaretMovementFocusChangeAndSameLengthMutationDuringPaste() async throws {
        for change in 0...2 {
            let editor = Editor()
            let item = try editor.drop("abc")
            editor.onSettle = {
                switch change {
                case 0: editor.range.location -= 1
                case 1: editor.focused = false
                default: editor.value = "📌 abd."
                }
                editor.onSettle = nil
            }
            let result = await item.replace(with: "overwritten", using: editor.engine())
            XCTAssertNil(result)
            XCTAssertEqual(editor.pastes, 0)
            XCTAssertEqual(editor.range.length, 0)
        }
    }

    func testGlyphsWithoutBlockGeometryRespectGraphemesAndOffsets() async throws {
        let editor = Editor()
        let emoji = "👩🏽‍💻"
        let second = 3 + emoji.utf16.count
        var seen = [NSRange]()
        editor.geometry = { r in
            seen.append(r)
            if r.location == 3 && r.length == emoji.utf16.count {
                return CGRect(x: 7, y: 302, width: 21, height: 18)
            }
            if r.location == second && r.length == 2 { return CGRect(x: 28, y: 302, width: 9, height: 18) }
            return nil
        }
        let target = try editor.drop(emoji + "е\u{301}")
        let lines = await target.lineRects()
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.local, NSRange(location: 0, length: emoji.utf16.count + 2))
        XCTAssertEqual(lines.first?.rect, CGRect(x: 7, y: 302, width: 30, height: 18))
        XCTAssertEqual(seen, [NSRange(location: 3, length: emoji.utf16.count), NSRange(location: second, length: 2)])
    }

    func testUseInsertionPositionsWhenLetterBoundsAreMissing() async throws {
        let editor = Editor()
        editor.geometry = { r in
            guard r.length == 0 else { return nil }
            return CGRect(x: [2, 15, 20, 32][r.location - 3], y: 510, width: 0, height: 19)
        }
        let item = try editor.drop("Мак")
        let caret = editor.range
        let lines = await item.lineRects()
        XCTAssertEqual(lines.first?.rect, CGRect(x: 2, y: 510, width: 30, height: 19))
        XCTAssertEqual(lines.first?.local, NSRange(location: 0, length: 3))
        XCTAssertEqual(editor.range, caret)
        XCTAssertEqual(item.trackingBounds?.minX, 2)
    }

    func testMeasuredLettersGetOnlyANonactivatingUnderlineAfterLayoutSettles() async throws {
        let editor = Editor()
        var available = false
        editor.geometry = { r in
            guard available, r.length == 1 else { return nil }
            return CGRect(x: r.location * 10 + 50, y: 100, width: 10, height: 20)
        }
        let item = try editor.drop("тест")
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(item)
        try await Task.sleep(for: .milliseconds(10))
        available = true
        await glow.waitForLayout()
        let panel = try XCTUnwrap(glow.panel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertEqual(panel.frame.minX, 79)
        XCTAssertEqual(panel.frame.maxY, try XCTUnwrap(NSScreen.screens.first).frame.maxY - 98)
        let layers = try XCTUnwrap(panel.contentView?.layer?.sublayers)
        XCTAssertEqual(layers.count, 1)
        let mask = try XCTUnwrap(layers.first?.mask)
        XCTAssertNil(mask.contents)
        let rules = try XCTUnwrap(mask.sublayers as? [CAGradientLayer])
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.frame.width, 40)
        glow.hide()
        XCTAssertNil(glow.panel)
        XCTAssertTrue(item.matches())
    }

    func testDelayedChildRecoversWhenEditorBoundsStayAtZero() async throws {
        let editor = Editor()
        var ready = false
        var field = editor.field
        field.bounds = { _ in .zero }
        field.nestedBounds = { _, _ in
            guard ready else { return nil }
            return .init(bounds: { CGRect(x: 40 + $0.location * 9, y: 175, width: $0.length * 9, height: 19) })
        }
        let item = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: "Late"))
        editor.paste(item.text)
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(item)
        await glow.waitForLayout()
        XCTAssertNil(glow.panel)
        ready = true
        try await Task.sleep(for: .milliseconds(65))
        glow.refreshIfMoved(item)
        await glow.waitForLayout()
        XCTAssertTrue(glow.panel?.isVisible == true)
        glow.hide()
        glow.refreshIfMoved(item)
        await glow.waitForLayout()
        XCTAssertNil(glow.panel)
    }

    func testReflowContinuesTheSweepAndCompletionFollowsItsField() async throws {
        let editor = Editor()
        var top = 170
        var advance = 8
        editor.geometry = { CGRect(x: 80 + $0.location * advance, y: top, width: $0.length * advance, height: 19) }
        let item = try editor.drop("Updated")
        let glow = DropEditGlow()
        defer { glow.hide() }
        for finishing in [false, true] {
            glow.show(item, finishing: finishing)
            await glow.waitForLayout()
            let panel = try XCTUnwrap(glow.panel)
            let layer = try XCTUnwrap(panel.contentView?.layer)
            XCTAssertEqual(layer.sublayers?.count, 1)
            let mask = try XCTUnwrap(layer.sublayers?.first?.mask)
            XCTAssertNil(mask.contents)
            XCTAssertEqual(mask.sublayers?.count, 1)
            XCTAssertTrue(mask.sublayers?.first is CAGradientLayer)
            let y = panel.frame.minY
            top += 16
            glow.refreshIfMoved(item)
            await glow.waitForLayout()
            XCTAssertTrue(glow.panel === panel)
            XCTAssertTrue(panel.contentView?.layer === layer)
            XCTAssertEqual(panel.frame.minY, y - 16)
            func sweep(_ root: CALayer) -> CFTimeInterval? {
                root.sublayers?.last?.sublayers?.last?.animation(forKey: "sweep")?.beginTime
            }
            let origin = sweep(layer)
            let fade = layer.animation(forKey: "finish")?.beginTime
            XCTAssertEqual(fade != nil, finishing)
            advance += 1
            glow.refreshIfMoved(item)
            await glow.waitForLayout()
            let replacement = try XCTUnwrap(glow.panel?.contentView?.layer)
            XCTAssertTrue(panel === glow.panel)
            XCTAssertFalse(layer === replacement)
            XCTAssertEqual(replacement.animation(forKey: "finish")?.beginTime, fade)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertEqual(try XCTUnwrap(sweep(replacement)), try XCTUnwrap(origin), accuracy: 0.002)
            }
        }
    }

    func testCancellationCannotBringBackAGradientDuringLayoutRetry() async throws {
        let editor = Editor()
        let item = try editor.drop("тест")
        let glow = DropEditGlow()
        glow.show(item)
        await Task.yield()
        glow.hide()
        try await Task.sleep(for: .milliseconds(45))
        XCTAssertNil(glow.panel)
    }

    func testDoNotPaintTheWholeFieldWhenEveryLetterReportsTheSameBox() async throws {
        let editor = Editor()
        editor.geometry = { _ in CGRect(x: 50, y: 88, width: 570, height: 90) }
        let target = try editor.drop("только моя фраза")
        let lines = await target.lineRects()
        XCTAssertTrue(lines.isEmpty)
    }

    func testLongDropFallsBackToLineBoundsWithoutQueryingEveryLetter() async throws {
        let editor = Editor()
        var queries = 0
        editor.geometry = { r in
            queries += 1
            guard r.length == 1 else { return nil }
            let offset = r.location - 3
            return CGRect(x: offset % 80 * 7, y: offset / 80 * 18, width: 7, height: 18)
        }
        let target = try editor.drop(String(repeating: "а", count: 800))
        let lines = await target.lineRects()
        XCTAssertEqual(lines.count, 10)
        XCTAssertEqual(lines.last?.local, NSRange(location: 720, length: 80))
        XCTAssertLessThan(queries, 160)
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(target)
        await glow.waitForLayout()
        let mask = try XCTUnwrap(glow.panel?.contentView?.layer?.sublayers?.last?.mask)
        XCTAssertNil(mask.contents)
        XCTAssertEqual(mask.sublayers?.count, lines.count)
    }

    func testChromiumStaticTextSuppliesPositionsButEditorOwnsReplacement() async throws {
        let editor = Editor()
        let phrase = "Привет 👋🏾"
        let prefix = "Другая строка. 📌 "
        editor.value = prefix
        editor.range = NSRange(location: prefix.utf16.count, length: 0)
        // Chromium reports a zero-size box at the display edge for every range.
        editor.geometry = { _ in CGRect(x: 0, y: 1117, width: 0, height: 0) }
        let leafStart = "📌 ".utf16.count
        var field = editor.field
        var y: CGFloat = 306
        var lookups = 0
        field.nestedBounds = { range, text in
            if text.isEmpty { return nil }
            lookups += 1
            let caret = NSRange(location: leafStart + phrase.utf16.count, length: 0)
            return DropEditTarget.Field.mapBounds(range: range, text: text, caret: caret, string: { local in
                XCTAssertEqual(local, NSRange(location: leafStart, length: phrase.utf16.count))
                return phrase
            }, bounds: { local in
                XCTAssertGreaterThanOrEqual(local.location, leafStart)
                XCTAssertLessThanOrEqual(NSMaxRange(local), caret.location)
                return CGRect(x: CGFloat(300 + 9 * local.location), y: y, width: CGFloat(9 * local.length), height: 19)
            }).map { .init(bounds: $0) }
        }
        let target = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: phrase))
        editor.paste(phrase)
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(target)
        await glow.waitForLayout()
        let panel = try XCTUnwrap(glow.panel)
        XCTAssertEqual(panel.frame.minX, CGFloat(300 + 9 * leafStart - 1))
        XCTAssertTrue(target.matches())
        let lowerY = panel.frame.minY
        glow.refreshIfMoved(target)
        XCTAssertEqual(lookups, 1)
        XCTAssertTrue(glow.panel === panel)
        y -= 25
        glow.refreshIfMoved(target)
        await glow.waitForLayout()
        XCTAssertEqual(glow.panel?.frame.minY, lowerY + 25)
        XCTAssertEqual(lookups, 2)
        XCTAssertEqual(target.range.location, prefix.utf16.count)
        let engine = editor.engine()
        let update = await target.replace(with: "Добрый день", using: engine)
        XCTAssertEqual(update?.matches(), true)
        XCTAssertEqual(editor.value, prefix + "Добрый день")
        await engine.waitForPendingRestore()
    }

    func testBlockFramesKeepOnlyUnderlinesThroughNativeSelection() async throws {
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        let text = "Утром пришлю макет и пару вариантов. Пожалуйста, выбери один до вечера."
        var field = editor.field
        field.bounds = { _ in .zero }
        var top: CGFloat = 290
        field.nestedBounds = { range, value in
            XCTAssertEqual(value, text)
            XCTAssertEqual(range.length, 71)
            return .init(bounds: { _ in .zero }, block: {
                .init(rect: CGRect(x: 340, y: top + 3, width: 246, height: 67),
                      paragraph: CGRect(x: 340, y: top, width: 285, height: 72))
            })
        }
        let target = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: text))
        editor.paste(text)
        let display = target.forDisplay()
        let lines = await display.lineRects()
        XCTAssertEqual(lines.map(\.local), [NSRange(location: 0, length: 25), NSRange(location: 26, length: 29),
                                            NSRange(location: 56, length: 15)])
        for (i, line) in lines.enumerated() {
            XCTAssertEqual(line.rect.minY, 293 + 24 * CGFloat(i), accuracy: 0.5)
            XCTAssertEqual(line.rect.width, [217, 246, 122][i], accuracy: 1)
            XCTAssertEqual(line.resolvedFont?.pointSize, 16)
        }
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(target)
        await glow.waitForLayout()
        let panel = try XCTUnwrap(glow.panel)
        let root = try XCTUnwrap(panel.contentView?.layer)
        let mask = try XCTUnwrap(root.sublayers?.first?.mask)
        XCTAssertNil(mask.contents)
        XCTAssertEqual(mask.sublayers?.count, 3)
        XCTAssertTrue(target.matches())
        let oldFrame = display.trackingBounds
        top += 20
        XCTAssertNotEqual(display.trackingBounds, oldFrame)
        top -= 20
        editor.onSelect = { range in
            XCTAssertEqual(root.sublayers?.count, 1)
            XCTAssertTrue(root.sublayers?.first?.mask === mask)
            XCTAssertNil(mask.contents)
            editor.range = range
            return true
        }
        defer { editor.onSelect = nil }
        let engine = editor.engine()
        let updated = await target.replace(with: "Как ты?", using: engine)
        XCTAssertEqual(updated?.matches(), true)
        XCTAssertEqual(editor.value, "Как ты?")
        await engine.waitForPendingRestore()
    }

    func testBlockOnlyLayoutRespectsThePrefixAndRejectsAnUnverifiedOffset() async throws {
        let editor = Editor()
        editor.value = "Привет!"
        editor.range = NSRange(location: 7, length: 0)
        let text = "Пришли макет сегодня."
        var field = editor.field
        field.bounds = { _ in .zero }
        var start = 7
        field.nestedBounds = { _, value in
            .init(bounds: { _ in .zero }, block: {
                .init(rect: CGRect(x: 340, y: 290, width: value.isEmpty ? 54 : 213, height: 17),
                      paragraph: CGRect(x: 340, y: 290, width: 470, height: 17))
            }, localStart: start)
        }
        let target = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: text))
        editor.paste(text)
        let lines = await target.forDisplay().lineRects()
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.rect.minX, 394)
        XCTAssertEqual(lines.first?.resolvedFont?.pointSize, 14)
        start = 6
        let rejected = await target.forDisplay().lineRects()
        XCTAssertTrue(rejected.isEmpty)
        XCTAssertEqual(editor.value, "Привет!" + text)
    }

    func testBlockOnlyLayoutDoesNotUseAnUnrelatedFieldRectangle() {
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 0, y: 0, width: 600, height: 17),
                                             paragraph: CGRect(x: 0, y: 0, width: 600, height: 17))
        XCTAssertTrue(block.lines(for: "Привет!").isEmpty)
        XCTAssertTrue(block.lines(for: "  ").isEmpty)
        XCTAssertTrue(block.lines(for: String(repeating: "A", count: 4097)).isEmpty)
    }

    func testStaticTextRequiresTheExactSuffixAndNeverMeasuresOutsideTheDrop() {
        let range = NSRange(location: 12, length: 4)
        func map(_ caret: NSRange?, _ value: String) -> DropEditTarget.Field.Bounds? {
            DropEditTarget.Field.mapBounds(range: range, text: "тест", caret: caret,
                string: { _ in value }, bounds: { _ in .zero })
        }
        let cursor = NSRange(location: 8, length: 0)
        XCTAssertNil(map(cursor, "текс"))
        XCTAssertNil(map(nil, "тест"))
        XCTAssertNil(map(NSRange(location: 8, length: 1), "тест"))
        XCTAssertNil(map(NSRange(location: 3, length: 0), "тест"))
        XCTAssertNil(map(NSRange(location: 17, length: 0), "тест"))
        let valid = map(cursor, "тест")
        XCTAssertNotNil(valid?(range))
        XCTAssertNil(valid?(NSRange(location: 11, length: 1)))
        XCTAssertNil(valid?(NSRange(location: 15, length: 2)))
    }

    func testWrappedLinesExcludeAdjacentText() async throws {
        let editor = Editor()
        editor.geometry = { range in
            if range.length > 6 { return CGRect(x: 0, y: 0, width: 90, height: 40) }
            return CGRect(x: (range.location % 9) * 10, y: (range.location / 9) * 20, width: range.length * 10, height: 20)
        }
        let item = try editor.drop("Hello world")
        let lines = await item.lineRects()
        XCTAssertEqual(lines.map(\.local), [NSRange(location: 0, length: 5), NSRange(location: 6, length: 5)])
        XCTAssertEqual(lines.map(\.rect), [CGRect(x: 30, y: 0, width: 50, height: 20),
                                          CGRect(x: 0, y: 20, width: 50, height: 20)])
    }
}

extension DropEditTests {
    private var repeatRoute: DropEditRequest.Route {
        .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))
    }

    func testTenSecondsIsMeasuredAtStartAndEachDeliveryRearmsTheWholeDraft() async throws {
        let editor = Editor()
        let engine = editor.engine()
        var clock = ContinuousClock.now
        let session = DropEditSession(enabled: { true }, now: { clock })
        defer { session.reset() }
        let first = try editor.drop("Встреча в среду.")
        session.offer(first) { self.repeatRoute }
        for (utterance, reply, expected) in [
            ("Приходите пораньше.", #"["append",[],""]"#, "Встреча в среду. Приходите пораньше."),
            ("Нет, в пятницу", #"["edit",[["среду","пятницу"]],""]"#, "Встреча в пятницу. Приходите пораньше."),
            ("Замени пятницу на четверг и добавь Берите макет.", #"["both",[["пятницу","четверг"]],"Берите макет."]"#,
             "Встреча в четверг. Приходите пораньше. Берите макет.")
        ] {
            clock = clock.advanced(by: .seconds(10))
            session.begin(recipient: editor.app, at: clock)
            clock = clock.advanced(by: .seconds(45))
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            XCTAssertEqual(editor.value, "📌 " + context.target.text + ".")
            let request = DropEditRequest(previous: context.target.text, speech: utterance, mode: .fast,
                                          outputLanguage: nil, formatting: .plain)
            let result = try await request.decode(reply, fillerTerms: [])
            let ready = await session.prepare(context)
            XCTAssertEqual(ready, .ready)
            let delivered = await session.apply(result, to: context, using: engine) { true }
            XCTAssertTrue(delivered)
            XCTAssertEqual(editor.value, "📌 " + expected + ".")
        }
        XCTAssertEqual(editor.pastes, 3)
        session.begin(recipient: editor.app, at: clock.advanced(by: .milliseconds(10_001)))
        XCTAssertFalse(session.hasRepeat)
        await engine.waitForPendingRestore()
    }

    func testOrdinaryDropWhenDisabledUnconfiguredMovedOrUnrelated() async throws {
        let editor = Editor()
        var enabled = false
        let session = DropEditSession(enabled: { enabled })
        defer { session.reset() }
        let first = try editor.drop("One")
        session.offer(first) { XCTFail("Disabled must skip even the lookup"); return nil }
        session.begin(recipient: editor.app, at: .now)
        XCTAssertFalse(session.hasRepeat)
        enabled = true
        session.offer(first) { nil }
        session.begin(recipient: editor.app, at: .now)
        let missing = await session.claim()
        XCTAssertNil(missing)
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: .init(pid: editor.app.pid + 1, name: "Other"), at: .now)
        XCTAssertFalse(session.hasRepeat)
        session.offer(first) { self.repeatRoute }
        try await Task.sleep(for: .milliseconds(25))
        editor.range.location -= 1
        session.begin(recipient: editor.app, at: .now)
        let moved = await session.claim()
        XCTAssertNil(moved)
        XCTAssertFalse(session.hasRepeat)
    }

    func testTemporarySpaceIsToleratedButChangesAfterClaimCannotRedirectACommand() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("One")
        session.offer(first) { self.repeatRoute }
        try await Task.sleep(for: .milliseconds(25))
        let original = editor.value, caret = editor.range
        editor.paste(" ")
        try await Task.sleep(for: .milliseconds(160))
        session.begin(recipient: editor.app, at: .now)
        try await Task.sleep(for: .milliseconds(15))
        editor.value = original
        editor.range = caret
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        let ready = await session.prepare(context)
        XCTAssertEqual(ready, .ready)
        session.pauseForRetry()
        let retry = await session.claim()
        XCTAssertEqual(retry?.target.text, "One")
        let retried = await session.prepare(context)
        XCTAssertEqual(retried, .ready)
        editor.value = "📌 Two."
        let delivered = await session.apply(.init(action: .edit, text: "Three", chunk: nil, formatting: .plain),
                                            to: context, using: engine) { true }
        XCTAssertFalse(delivered)
        XCTAssertTrue(session.hasRepeat)
        let changed = await session.prepare(context)
        XCTAssertEqual(changed, .content)
        session.reset()
        XCTAssertFalse(session.hasRepeat)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testNoOpKeepsWindowAndAnExpiredTakeCannotPostItsLateAnswer() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("One")
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        let unchanged = await session.apply(.init(action: .edit, text: "One", chunk: nil, formatting: .plain),
                                            to: context, using: engine) { true }
        XCTAssertTrue(unchanged)
        XCTAssertEqual(DropEditDiagnostics.Outcome(delivered: unchanged, mayHavePosted: context.mayHavePosted), .unchanged)
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.target.text, "One")
        session.reset()
        let stale = await session.apply(.init(action: .edit, text: "Two", chunk: nil, formatting: .plain),
                                        to: context, using: engine) { true }
        XCTAssertFalse(stale)
        XCTAssertEqual(editor.pastes, 0)
    }
}

extension DropEditTests {
    private func longDraft(in editor: Editor, session: DropEditSession,
                           initial: String = "") async throws -> DropEditSession.Context {
        editor.value = initial
        editor.range = NSRange(location: 0, length: 0)
        let first = try editor.drop(String(repeating: "я", count: 1254))
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: ContinuousClock.now.advanced(by: .seconds(2)))
        let context = await session.claim()
        return try XCTUnwrap(context)
    }

    func testToggleDropRespectsSpaceTypedDuringRecordingOrBeforeAnotherTake() async throws {
        for (size, suffix, beforeStart) in [(30, " ", false), (246, " ", false),
                                            (30, "\n", false), (30, " — ", false),
                                            (30, " ", true), (30, "ок", true)] {
            let editor = Editor()
            editor.value = "📌 "
            editor.range = NSRange(location: editor.value.utf16.count, length: 0)
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop(String(repeating: "я", count: size))
            session.offer(first) { self.repeatRoute }
            try await Task.sleep(for: .milliseconds(25))
            // A toggle shortcut starts capture. Space is ordinary typing.
            if beforeStart { editor.paste(suffix) }
            session.begin(recipient: editor.app, at: ContinuousClock.now.advanced(by: .seconds(2)))
            let repeatValue = await session.claim()
            let context = try XCTUnwrap(repeatValue)
            if !beforeStart { editor.paste(suffix) }
            let boundary = editor.value
            let check = await session.prepare(context)
            XCTAssertEqual(check, .ready)
            guard check == .ready else { continue }
            let isFresh = !suffix.allSatisfy(\.isWhitespace)
            XCTAssertEqual(context.isNewDraft, isFresh)
            XCTAssertEqual(context.target.previousDictation, isFresh ? "" : first.text)
            XCTAssertEqual(NSMaxRange(context.target.range), editor.range.location)
            editor.onSelect = { _ in XCTFail("No selection for an append"); return false }
            let engine = editor.engine()
            let next = "Откроем макет."
            let request = DropEditRequest(previous: context.target.previousDictation, speech: next,
                                          mode: .fast, outputLanguage: nil, formatting: .plain)
            let result = isFresh
                ? DropEditRequest.Result(action: .append, text: next, chunk: next, formatting: .plain)
                : try await request.decode(#"["append",[],""]"#, fillerTerms: [])
            let delivered = await session.apply(result, to: context, using: engine) { true }
            XCTAssertTrue(delivered)
            let duplicate = await session.apply(result, to: context, using: engine) { true }
            XCTAssertFalse(duplicate)
            XCTAssertEqual(editor.pastes, 1)
            let insertion = suffix == "ок" ? " " + next : next
            XCTAssertEqual(editor.value, boundary + insertion)
            XCTAssertEqual(editor.clipboard, insertion)
            session.begin(recipient: editor.app, at: .now)
            let followUp = await session.claim()
            XCTAssertEqual(followUp?.target.previousDictation, suffix == " " ? first.text + " " + next : insertion)
            await engine.waitForPendingRestore()
        }
    }

    func testTypedSeparatorsKeepEditAndBothOnTheOriginalDictation() async throws {
        for separator in [" ", "  ", "\n"] {
            let editor = Editor()
            editor.value = "Заголовок\n"
            editor.range = NSRange(location: editor.value.utf16.count, length: 0)
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop("Макет в среду.")
            session.offer(first) { self.repeatRoute }
            for (speech, reply, prior, expected) in [
                ("Исправь день на пятницу.", #"["edit",[["среду","пятницу"]],""]"#,
                 first.text, "Макет в пятницу." + separator),
                ("Замени пятницу на субботу и добавь Берите ручки.", #"["both",[["пятницу","субботу"]],"Берите ручки."]"#,
                 "Макет в пятницу.", "Макет в субботу." + separator + "Берите ручки.")
            ] {
                session.begin(recipient: editor.app, at: .now)
                let claim = await session.claim()
                let context = try XCTUnwrap(claim)
                if editor.pastes == 0 { editor.paste(separator) }
                let check = await session.prepare(context)
                XCTAssertEqual(check, .ready)
                XCTAssertFalse(context.isNewDraft)
                XCTAssertEqual(context.target.previousDictation, prior)
                let request = DropEditRequest(previous: context.target.previousDictation, speech: speech,
                                              mode: .fast, outputLanguage: nil, formatting: .plain)
                let result = try await request.decode(reply, fillerTerms: [])
                let delivered = await session.apply(result, to: context, using: engine) { true }
                XCTAssertTrue(delivered)
                XCTAssertEqual(editor.value, "Заголовок\n" + expected)
            }
            XCTAssertEqual(editor.pastes, 2)
            await engine.waitForPendingRestore()
        }
    }

    func testStaleSpaceAndDelayedCaretDoNotRedirectARepeat() async throws {
        for temporary in [true, false] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let context = try await longDraft(in: editor, session: session)
            let original = editor.value, caret = editor.range
            editor.paste(" ")
            if !temporary { editor.range = caret }
            let publish = Task { @MainActor in
                try await Task.sleep(for: .milliseconds(15))
                if temporary { editor.value = original }
                editor.range = NSRange(location: editor.value.utf16.count, length: 0)
            }
            let check = await session.prepare(context)
            try await publish.value
            XCTAssertEqual(check, .ready)
            XCTAssertEqual(context.target.previousDictation, original)
            XCTAssertEqual(context.target.text, original + (temporary ? "" : " "))
        }
    }

    func testManualContinuationRequiresTheSameFieldFragmentAndTerminalCaret() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let interior = try editor.drop("Фрагмент")
        editor.paste(" ")
        XCTAssertNil(interior.afterTyping(), "Text followed the original insertion")
        let context = try await longDraft(in: editor, session: session)
        let original = editor.value
        editor.range.location -= 1
        XCTAssertEqual(context.target.check(), .selection)
        XCTAssertEqual(context.target.check().retryMessage, "Move the cursor back")
        editor.range.location += 1
        editor.paste("  ")
        editor.range.location -= 1
        XCTAssertEqual(context.target.check(), .length)
        XCTAssertNil(context.target.afterTyping())
        editor.range.length = 1
        XCTAssertNil(context.target.afterTyping())
        editor.range = NSRange(location: editor.value.utf16.count, length: 0)
        editor.value = "о" + original.dropFirst() + "  "
        XCTAssertNil(context.target.afterTyping())
        editor.value = original + "  "
        editor.paste(String(repeating: "и", count: 31))
        XCTAssertNil(context.target.afterTyping())
        editor.value = original + " "
        editor.range = NSRange(location: editor.value.utf16.count, length: 0)
        editor.focused = false
        let check = await session.prepare(context)
        XCTAssertEqual(check, .focus)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testTypingAfterInferenceOrOnRetryCannotReinterpretAnEdit() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let context = try await longDraft(in: editor, session: session)
        let check = await session.prepare(context)
        XCTAssertEqual(check, .ready)
        editor.paste(" ")
        let answer = DropEditRequest.Result(action: .edit, text: "Макет.", chunk: nil, formatting: .plain)
        let delivered = await session.apply(answer, to: context, using: editor.engine()) { true }
        XCTAssertFalse(delivered)
        session.pauseForRetry()
        let retry = await session.prepare(context)
        XCTAssertEqual(retry, .length)
        XCTAssertEqual(retry.retryMessage, "Draft changed")
        XCTAssertEqual(context.pending?.text, answer.text)
        XCTAssertFalse(context.isNewDraft)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testTypedTailIsReverifiedAtPostAndCancellationRetiresTheResponse() async throws {
        for suffix in [" ", "ок"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            let context = try await longDraft(in: editor, session: session)
            let original = editor.value
            editor.paste(suffix)
            let check = await session.prepare(context)
            XCTAssertEqual(check, .ready)
            let next = "Дальше."
            let result = DropEditRequest.Result(action: .append, text: context.target.previousDictation + " " + next,
                                                chunk: next, formatting: .plain)
            editor.onCommandDown = { editor.value = original + String(repeating: "-", count: suffix.utf16.count) }
            let sent = await session.apply(result, to: context, using: engine) { true }
            XCTAssertFalse(sent)
            XCTAssertFalse(context.mayHavePosted)
            XCTAssertEqual(context.target.check(), .content)
            editor.onCommandDown = nil
            editor.value = original + suffix
            session.pauseForRetry()
            let retry = try XCTUnwrap(context.pending)
            session.reset()
            let replay = await session.apply(retry, to: context, using: engine) { true }
            XCTAssertFalse(replay)
            XCTAssertEqual(editor.pastes, 0)
            await engine.waitForPendingRestore()
        }
    }

    func testOnlyPostingMeasuresTheNewInsertionAfterTypedWords() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        var field = editor.field
        field.bounds = { _ in .zero }
        var measurements = 0
        field.nestedBounds = { _, value in
            if value.isEmpty { measurements += 1 }
            return .init(bounds: { _ in .zero }, block: {
                .init(rect: CGRect(x: 340, y: 290, width: value.isEmpty ? 54 : 213, height: 17),
                      paragraph: CGRect(x: 340, y: 290, width: 470, height: 17))
            }, localStart: 7)
        }
        let first = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: field, text: "Утро.",
                                                  continuation: session.continuation))
        editor.paste(first.text)
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        editor.paste("а ")
        session.begin(recipient: editor.app, at: .now)
        let claim = await session.claim()
        let context = try XCTUnwrap(claim)
        let check = await session.prepare(context)
        XCTAssertEqual(check, .ready)
        XCTAssertEqual(measurements, 0)
        let engine = editor.engine()
        let next = "Пришли макет сегодня."
        let result = DropEditRequest.Result(action: .append, text: next, chunk: next, formatting: .plain)
        let posted = await session.apply(result, to: context, using: engine) { true }
        XCTAssertTrue(posted)
        XCTAssertEqual(measurements, 1)
        session.begin(recipient: editor.app, at: .now)
        let following = await session.claim()
        let target = try XCTUnwrap(following?.target)
        let lines = await target.forDisplay().lineRects()
        XCTAssertEqual(lines.first?.rect.minX, 394)
        XCTAssertEqual(target.previousDictation, next)
        await engine.waitForPendingRestore()
    }

    func testTypedTailNeverReplaysPartialRemoteInsertion() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let context = try await longDraft(in: editor, session: session)
        editor.paste("ок ")
        let original = editor.value
        let check = await session.prepare(context)
        XCTAssertEqual(check, .ready)
        let next = String(repeating: "Новый абзац. ", count: 15)
        let engine = editor.remoteEngine()
        editor.onSettle = { [weak editor] in editor?.range.location = 0 }
        let result = DropEditRequest.Result(action: .append, text: next, chunk: next, formatting: .plain)
        let delivered = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(delivered)
        XCTAssertTrue(context.mayHavePosted)
        XCTAssertTrue(engine.lastOutcome?.partialUnicode == true)
        let retried = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(retried)
        let head = try XCTUnwrap(DropUnicodeInput.chunks(next)?.first)
        XCTAssertEqual(editor.value, original + head)
        XCTAssertEqual(editor.pastes, 1)
    }

    func testAudioRetryBeforeFirstRequestCannotAdoptLaterTyping() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let context = try await longDraft(in: editor, session: session)
        session.pauseForRetry()
        editor.paste(" ")
        let check = await session.prepare(context)
        XCTAssertEqual(check, .length)
        XCTAssertEqual(check.retryMessage, "Draft changed")
        XCTAssertFalse(context.isNewDraft)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testHintAndRecordingTrackVerifiedWhitespaceButNeverTypedWords() async throws {
        for suffix in [" ", "ок"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            var measured = false
            editor.geometry = { _ in measured = true; return nil }
            let first = try editor.drop("Проект.")
            session.offer(first) { self.repeatRoute }
            try await waitForHint(session, true)
            editor.paste(suffix)
            try await Task.sleep(for: .milliseconds(260))
            XCTAssertEqual(session.offersEdit, suffix == " ")
            measured = false
            session.begin(recipient: editor.app, at: .now)
            let claim = await session.claim()
            XCTAssertNotNil(claim)
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertEqual(measured, suffix == " ")
            XCTAssertFalse(session.offersEdit)
        }
    }

    func testClearingComposerBeforeSecondDropSkipsEditEvenWhileHintIsVisible() async throws {
        for placeholder in ["", "\n"] {
            let editor = Editor()
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop("Не та фраза.")
            session.offer(first) { self.repeatRoute }
            try await waitForHint(session, true)
            editor.value = placeholder
            editor.range = NSRange(location: 0, length: 0)
            session.begin(recipient: editor.app, at: .now)
            let claim = await session.claim()
            XCTAssertNil(claim)
            XCTAssertFalse(session.hasRepeat)
            XCTAssertFalse(session.offersEdit)
        }
    }

    func testStableClearRetiresOfferEvenIfEditorReportsTheOldDraftAgain() async throws {
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("Не та фраза.")
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        try await waitForHint(session, false)
        try await Task.sleep(for: .milliseconds(350))
        editor.paste(first.text)
        session.begin(recipient: editor.app, at: .now)
        let claim = await session.claim()
        XCTAssertNil(claim)
    }

    func testClearCanBeConfirmedAcrossTheStartOfRecording() async throws {
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        var clock = ContinuousClock.now
        let session = DropEditSession(enabled: { true }, now: { clock })
        defer { session.reset() }
        let phrase = "Старый текст."
        var restoreAfterRead = false
        let field = editor.field
        let delayed = DropEditTarget.Field(selection: field.selection, count: {
            let count = field.count()
            if restoreAfterRead {
                restoreAfterRead = false
                editor.paste(phrase)
            }
            return count
        }, text: field.text, select: field.select, bounds: field.bounds, focused: field.focused)
        let first = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: delayed, text: phrase))
        editor.paste(phrase)
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        try await waitForHint(session, false)
        // The first sample during recording confirms the blank. Further
        // reads would return the previous draft and its original caret.
        clock = clock.advanced(by: .milliseconds(160))
        restoreAfterRead = true
        session.begin(recipient: editor.app, at: clock)
        let claim = await session.claim()
        XCTAssertFalse(restoreAfterRead)
        XCTAssertNil(claim)
    }

    func testBlankDraftNeedsStableProofAndNeverCarriesTheSentTextIntoAnotherRequest() async throws {
        // A web composer may keep its initial line break after the first
        // paste and publish the deletion only after the next Drop starts.
        for (initial, placeholder) in [("", ""), ("", "\n"), ("\n", ""), ("\n", "\n")] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let context = try await longDraft(in: editor, session: session, initial: initial)
            editor.value = placeholder
            editor.range = NSRange(location: 0, length: 0)
            let state = await session.prepare(context)
            XCTAssertEqual(state, .ready)
            guard state == .ready else { continue }
            XCTAssertTrue(context.isNewDraft)
            XCTAssertTrue(context.target.previousDictation.isEmpty)
            let engine = editor.engine()
            let next = "Новая фраза."
            let delivered = await session.apply(.init(action: .append, text: next, chunk: next, formatting: .plain),
                                                to: context, using: engine) { true }
            XCTAssertTrue(delivered)
            XCTAssertEqual(editor.value, next + placeholder)
            XCTAssertEqual(editor.pastes, 1)
            session.begin(recipient: editor.app, at: .now)
            let followUp = await session.claim()
            XCTAssertEqual(followUp?.target.text, next)
            await engine.waitForPendingRestore()
        }
    }

    func testClearingLargerDraftCannotReinterpretAMidRecordingEdit() async throws {
        let editor = Editor()
        for (initial, caret) in [("x", 0), ("x", 1), ("x\n\n", 2), ("\n", 0)] {
            editor.value = initial
            editor.range = NSRange(location: caret, length: 0)
            let first = try editor.drop("Фраза")
            if initial == "\n" { editor.value = first.text + "x" }
            let confirmed = await first.confirmed()
            let target = try XCTUnwrap(confirmed)
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            XCTAssertNil(target.blankInsertion())
        }
    }

    func testTemporaryBlankAndFocusDelayWaitForTheOriginalText() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let context = try await longDraft(in: editor, session: session)
        let text = editor.value, caret = editor.range
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        editor.focused = false
        let publish = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(16))
            editor.focused = true
            try await Task.sleep(for: .milliseconds(45))
            editor.value = text
            editor.range = caret
        }
        let state = await session.prepare(context)
        try await publish.value
        XCTAssertEqual(state, .ready)
        XCTAssertFalse(context.isNewDraft)
        XCTAssertEqual(context.target.text, text)
    }

    func testEmptyEditorNeverReinterpretsAParkedCommandOrUnrelatedField() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let context = try await longDraft(in: editor, session: session)
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        editor.focused = false
        let unfocused = await session.prepare(context)
        XCTAssertEqual(unfocused, .focus)
        editor.focused = true
        let sent = await session.prepare(context)
        XCTAssertEqual(sent, .empty)
        XCTAssertFalse(context.isNewDraft)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testRefusedPasteKeepsResultAndRetryDoesNotDuplicateHistory() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let context = try await longDraft(in: editor, session: session)
        let engine = editor.engine()
        let store = try SQLiteHistoryStore(path: ":memory:")
        let recorder = DropHistoryRecorder(store: store)
        let take = DropProcessingRetry(rawText: "Сократи", targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
        let result = DropEditRequest.Result(action: .edit, text: "Коротко.", chunk: nil, formatting: .plain)
        editor.onSettle = { editor.focused = false }
        let refused = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(refused)
        XCTAssertEqual(DropEditDiagnostics.Outcome(delivered: refused, mayHavePosted: context.mayHavePosted), .blocked)
        XCTAssertFalse(context.mayHavePosted)
        XCTAssertEqual(editor.pastes, 0)
        _ = session.processingRetry(for: take, recorder: recorder)
        session.pauseForRetry()
        let retry = try XCTUnwrap(context.pending)
        XCTAssertEqual(try store.latestDropEntries(limit: 10).map(\.formattedText), ["Коротко."])
        editor.onSettle = nil
        editor.focused = true
        let delivered = await session.apply(retry, to: context, using: engine) { true }
        XCTAssertTrue(delivered)
        context.recordOnce(take, result: retry, recorder: recorder)
        XCTAssertEqual(try store.latestDropEntries(limit: 10).map(\.formattedText), ["Коротко."])
        XCTAssertTrue(context.mayHavePosted)
        XCTAssertNil(context.pending)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, "Коротко.")
        await engine.waitForPendingRestore()
    }

    func testUnconfirmedWriteCannotBeOfferedForReplay() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let context = try await longDraft(in: editor, session: session)
        let engine = editor.engine()
        let result = DropEditRequest.Result(action: .edit, text: "Updated", chunk: nil, formatting: .plain)
        editor.onCommandDown = { editor.clipboard = "Different" }
        let delivered = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(delivered)
        XCTAssertEqual(DropEditDiagnostics.Outcome(delivered: delivered, mayHavePosted: context.mayHavePosted), .unconfirmed)
        XCTAssertTrue(context.mayHavePosted)
        let replay = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(replay)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testFailedPreflightSavesTheFinalResultOrAbandonedSpeechExactlyOnce() async throws {
        for shouldRetry in [false, true] {
            let session = DropEditSession(enabled: { true })
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let recorder = DropHistoryRecorder(store: store)
            let take = DropProcessingRetry(rawText: "Сократи", targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
            _ = session.processingRetry(for: take, recorder: recorder)
            session.pauseForRetry()
            XCTAssertTrue(try store.latestDropEntries(limit: 10).isEmpty)
            if shouldRetry {
                let result = DropEditRequest.Result(action: .edit, text: "Готово.", chunk: nil, formatting: .plain)
                context.recordOnce(take, result: result, recorder: recorder)
            }
            session.reset()
            session.reset()
            let rows = try store.latestDropEntries(limit: 10)
            XCTAssertEqual(rows.map(\.formattedText), [shouldRetry ? "Готово." : "Сократи"])
            XCTAssertEqual(rows.map(\.rawTranscript), ["Сократи"])
        }
    }

    func testTogglingEditDuringInferenceKeepsTheAnswerForExplicitRetry() async throws {
        var enabled = true
        let session = DropEditSession(enabled: { enabled })
        defer { session.reset() }
        let editor = Editor()
        let context = try await longDraft(in: editor, session: session)
        let engine = editor.engine()
        let answer = DropEditRequest.Result(action: .edit, text: "Готово.", chunk: nil, formatting: .plain)
        enabled = false
        let stopped = await session.apply(answer, to: context, using: engine) { true }
        XCTAssertFalse(stopped)
        XCTAssertFalse(context.mayHavePosted)
        session.pauseForRetry()
        enabled = true
        let retained = try XCTUnwrap(context.pending)
        let completed = await session.apply(retained, to: context, using: engine) { true }
        XCTAssertTrue(completed)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, answer.text)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    private func waitForHint(_ session: DropEditSession, _ expected: Bool,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(2))
        while session.offersEdit != expected, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.offersEdit, expected, file: file, line: line)
    }

    func testDiaHintRequiresTheActualTextAfterAcknowledgedInput() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        let sample = "До встречи в пятницу, макеты уже готовы. 12345"
        let target = try XCTUnwrap(DropEditTarget(recipient: editor.app, field: editor.field, text: sample))
        var reports = [DropEditSession.Verification]()
        func offer() {
            session.offer(target, verification: { reports.append($0) }) { self.repeatRoute }
        }
        // An acknowledged write with no change must not advertise Edit.
        offer()
        session.begin(recipient: editor.app, at: .now)
        let empty = await session.claim()
        XCTAssertNil(empty)
        XCTAssertFalse(session.offersEdit)
        XCTAssertEqual(reports, [.unconfirmed])
        // The editor may publish one update per Unicode chunk.
        offer()
        for chunk in try XCTUnwrap(DropUnicodeInput.chunks(sample)) {
            XCTAssertFalse(session.offersEdit)
            editor.paste(chunk)
            await Task.yield()
        }
        try await waitForHint(session, true)
        XCTAssertEqual(reports, [.unconfirmed, .confirmed])
        XCTAssertEqual(editor.value, sample)
    }

    func testHintFollowsTheVerifiedOfferThroughClaimRearmAndExpiry() async throws {
        let editor = Editor()
        let engine = editor.engine()
        var clock = ContinuousClock.now
        let session = DropEditSession(enabled: { true }, now: { clock })
        defer { session.reset() }
        let first = try editor.drop("One.")
        session.offer(first) { self.repeatRoute }
        XCTAssertFalse(session.offersEdit, "An unverified paste must not advertise Edit")
        try await waitForHint(session, true)
        clock = clock.advanced(by: .seconds(9))
        session.begin(recipient: editor.app, at: clock)
        XCTAssertFalse(session.offersEdit)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        clock = clock.advanced(by: .seconds(20))
        let delivered = await session.apply(.init(action: .append, text: "One. Two.", chunk: "Two.",
                                                  formatting: .plain), to: context, using: engine) { true }
        XCTAssertTrue(delivered)
        try await waitForHint(session, true)
        clock = clock.advanced(by: .milliseconds(10_001))
        try await waitForHint(session, false)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testHintTracksTheCaretAndClearsOnSendFocusLossAndDisable() async throws {
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        var enabled = true
        let session = DropEditSession(enabled: { enabled })
        defer { session.reset() }
        let first = try editor.drop("Draft")
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        let caret = editor.range
        editor.range.location -= 1
        try await waitForHint(session, false)
        editor.range = caret
        try await waitForHint(session, true)
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        try await waitForHint(session, false)
        let second = try editor.drop("Another draft")
        session.offer(second) { self.repeatRoute }
        try await waitForHint(session, true)
        editor.focused = false
        try await waitForHint(session, false)
        editor.focused = true
        session.offer(second) { self.repeatRoute }
        try await waitForHint(session, true)
        enabled = false
        try await waitForHint(session, false)
    }

    func testHintFollowsCurrentDropBindingAndYieldsToToolsRecordingAndRetry() async throws {
        let suite = "DropEditHint-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = HotkeyPreferences(defaults: defaults)
        keys.dropVoiceShortcut = .combo(.optionQ)
        keys.dropVoiceGesture = .tap
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        flow.bindDropEditHint(session: session, hotkeys: keys)
        XCTAssertEqual(flow.wing, .hidden)
        let first = try editor.drop("Draft")
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        XCTAssertEqual(flow.wing, .editHint(.combo(.optionQ), gesture: .tap))
        XCTAssertEqual(flow.wingFaceWidth, DropEditHint(shortcut: .combo(.optionQ), gesture: .tap).width)
        XCTAssertFalse(flow.agentActing)
        XCTAssertFalse(flow.blocksHoverDrawer(dropTargetsDrawer: false))
        flow.setEditHintSuppressed(true)
        XCTAssertEqual(flow.wing, .hidden)
        keys.dropVoiceShortcut = .holdSpace
        flow.setEditHintSuppressed(false)
        XCTAssertEqual(flow.wing, .editHint(.holdSpace, gesture: .hold))
        flow.agentPhaseChanged(.textInputActive)
        XCTAssertEqual(flow.wing, .composing)
        flow.agentPhaseChanged(.idle)
        flow.dropPhaseChanged(.recording)
        XCTAssertEqual(flow.wing, .recording(transcript: ""))
        flow.dropPhaseChanged(.deliveryFailed, failureMessage: "Retry")
        XCTAssertEqual(flow.wing, .deliveryFailed(message: "Retry"))
        session.reset()
        flow.dropPhaseChanged(.idle)
        XCTAssertEqual(flow.wing, .hidden)
    }
}

extension DropEditTests {
    func testOrdinarySmartFailureKeepsRetryWithoutRecordingInEditHistory() throws {
        let session = DropEditSession(enabled: { true })
        let store = try SQLiteHistoryStore(path: ":memory:")
        let take = DropProcessingRetry(rawText: "One", targetApp: "Test", targetPID: 477, mode: .smart)
        let retry = session.processingRetry(for: take, recorder: DropHistoryRecorder(store: store))
        guard case .processing(let pending) = retry else { return XCTFail("Missing Retry") }
        XCTAssertEqual(pending.rawText, take.rawText)
        session.reset()
        XCTAssertTrue(try store.latestDropEntries(limit: 10).isEmpty)
    }

    func testInvalidModelReplyKeepsSpeechUntilDismissalOrSuccessfulRetry() async throws {
        for retry in [false, true] {
            let session = DropEditSession(enabled: { true })
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let recorder = DropHistoryRecorder(store: store)
            let drop = DropTake()
            let take = DropProcessingRetry(rawText: "Сократи", targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
            let request = DropEditRequest(previous: context.target.text, speech: take.rawText, mode: take.mode,
                                          outputLanguage: nil, formatting: .plain)
            do {
                _ = try await request.decode(#"["invalid",[],""]"#, fillerTerms: [])
                XCTFail("An invalid model reply must park this repeat")
            } catch DropEditRequest.Failure.invalid {
                drop.pendingRetry = session.processingRetry(for: take, recorder: recorder)
                session.pauseForRetry()
            }
            guard case .processing(let pending) = drop.pendingRetry else { return XCTFail("Missing Retry") }
            XCTAssertEqual(pending.rawText, take.rawText)
            XCTAssertTrue(try store.latestDropEntries(limit: 10).isEmpty)
            if retry {
                let engine = editor.engine()
                let result = try await request.decode(#"["edit",["rewrite","Коротко."],""]"#, fillerTerms: [])
                let delivered = await session.apply(result, to: context, using: engine) { true }
                XCTAssertTrue(delivered)
                context.recordOnce(pending, result: result, recorder: recorder)
                await engine.waitForPendingRestore()
            }
            drop.invalidate()
            session.reset()
            session.reset()
            let rows = try store.latestDropEntries(limit: 10)
            XCTAssertEqual(rows.map(\.rawTranscript), [take.rawText])
            XCTAssertEqual(rows.map(\.formattedText), [retry ? "Коротко." : take.rawText])
            XCTAssertEqual(editor.pastes, retry ? 1 : 0)
        }
    }
}

extension DropEditTests {
    func testSpokenCorrectionAppliesOnceAndHistoryKeepsTheOriginalTake() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let initial = try editor.drop("Макет принят. Отправь в среду, ой, в четверг")
        session.offer(initial) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let id = UUID()
        let claimed = await session.claim(turnID: id.uuidString)
        let context = try XCTUnwrap(claimed)
        XCTAssertEqual(context.diagnostics.turnID, id)
        let retry = await session.claim()
        XCTAssertEqual(retry?.diagnostics.turnID, id)
        let take = DropProcessingRetry(rawText: "М-м-можешь поправить это сообщение?",
                                       targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
        let request = DropEditRequest(previous: context.target.text, speech: take.rawText, mode: take.mode,
                                      outputLanguage: nil, formatting: .plain)
        XCTAssertEqual(request.speech, "Можешь поправить это сообщение?")
        let reply = #"["edit",[["в среду, ой, в четверг","в четверг"]],""]"#
        let result = try await request.decode(reply, fillerTerms: [])
        let delivered = await session.apply(result, to: context, using: engine) { true }
        XCTAssertTrue(delivered)
        let outcome = DropEditDiagnostics.Outcome(delivered: delivered, mayHavePosted: context.mayHavePosted)
        XCTAssertEqual(outcome, .confirmed)
        context.diagnostics.delivery(outcome, action: result.action, newDraft: context.isNewDraft, cached: false)
        let replayed = await session.apply(result, to: context, using: engine) { true }
        XCTAssertFalse(replayed)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.value, "📌 Макет принят. Отправь в четверг.")
        let store = try SQLiteHistoryStore(path: ":memory:")
        let recorder = DropHistoryRecorder(store: store)
        XCTAssertTrue(context.recordOnce(take, result: result, recorder: recorder))
        let rows = try store.latestDropEntries(limit: 10)
        XCTAssertEqual(rows.map(\.rawTranscript), [take.rawText])
        XCTAssertEqual(rows.map(\.formattedText), [result.text])
        await engine.waitForPendingRestore()
    }
}
