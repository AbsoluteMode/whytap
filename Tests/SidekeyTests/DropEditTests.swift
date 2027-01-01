import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class DropEditTests: XCTestCase {
    @MainActor
    private final class Editor {
        let app = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")
        var value = "📌 old."
        var range = NSRange(location: 3, length: 3)
        var focused: Bool? = true
        var readable = true
        var onMissingSelection: (() -> Void)?
        var reportedLength: Int?
        var clipboard = ""
        var richPaste: SmartRichTextPaste?
        var changeCount = 0
        var pastes = 0
        var onSettle: (() -> Void)?
        var onSelect: ((NSRange) -> Bool)?
        var onCommandDown: (() -> Void)?
        var geometry: (NSRange) -> CGRect? = { _ in nil }
        var field: DropEditTarget.Field {
            DropEditTarget.Field(selection: {
                                     if self.readable { return self.range }
                                     self.onMissingSelection?()
                                     return nil
                                 },
                                 count: { self.reportedLength ?? self.value.utf16.count },
                                 text: { (self.value as NSString).substring(with: $0) },
                                 select: { range in
                                     if let onSelect = self.onSelect { return onSelect(range) }
                                     self.range = range
                                     return true
                                 }, bounds: geometry,
                                 focused: { self.focused == true }, readFocus: { self.focused })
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
        func remoteEngine(bundleID: String = "com.openai.codex", afterPost: @escaping () -> Void = {}) -> AutoPasteEngine {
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
                    afterPost()
                    return true
                })
        }
        func engine(flags: CGEventFlags = []) -> AutoPasteEngine {
            AutoPasteEngine(flagsState: { flags }, frontmostAppInfo: { self.app },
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
                    if down && key == 9 { self.pastes += 1; self.paste(self.clipboard) }
                }, sleepUs: { _ in },
                asyncSleepMs: { _ in self.onSettle?(); await Task.yield() },
                nowMs: { 0 }, logEmit: { _, _ in },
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

    func testRemoteGranularEditChangesOneWordInALongDraftAndKeepsTheWholeOffer() async throws {
        let before = String(repeating: "а", count: 8)
        let after = String(repeating: "б", count: 30)
        let text = before + "три" + after
        let replacement = before + "пять" + after
        XCTAssertEqual(text.count, 41)
        XCTAssertEqual(replacement.count, 42)
        let editor = Editor()
        let first = try editor.drop(text)
        var attempts = 0
        let result = await first.replace(with: replacement, using: editor.remoteEngine(),
                                         willPost: { attempts += 1 })
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(editor.value, "📌 " + replacement + ".")
        let updated = try XCTUnwrap(result)
        XCTAssertEqual(updated.text, replacement)
        XCTAssertEqual(updated.range, NSRange(location: 3, length: 42))
        XCTAssertTrue(updated.matches())
        XCTAssertEqual(editor.range, NSRange(location: 45, length: 0))
    }

    func testRemoteCorrectionOnlyRestoresAnUntouchedLandingPosition() async throws {
        enum Change: CaseIterable { case focus, caret, draft, cancellation }
        for change in Change.allCases {
            let editor = Editor()
            let tail = String(repeating: "б", count: 40)
            let first = try editor.drop("один" + tail)
            var current = true
            var selections = 0
            editor.onSelect = { range in
                selections += 1
                editor.range = range
                return true
            }
            let engine = editor.remoteEngine {
                switch change {
                case .focus: editor.focused = false
                case .caret: editor.range.location = 1
                case .draft: editor.value = editor.value.replacingOccurrences(of: "б", with: "в")
                case .cancellation: current = false
                }
            }
            var posts = 0
            let result = await first.replace(with: "два" + tail, using: engine,
                willPost: { posts += 1 }, stillCurrent: { current })
            XCTAssertNil(result)
            XCTAssertEqual(selections, 1, "Do not move a user caret after posting")
            XCTAssertEqual(posts, 1)
            XCTAssertEqual(editor.pastes, 1)
            editor.onSelect = nil
        }
    }

    func testRemoteCorrectionValidatesOriginalTextOutsideTheSelectedWord() async throws {
        let editor = Editor()
        let tail = String(repeating: "б", count: 40)
        let first = try editor.drop("один" + tail)
        editor.onSelect = { range in
            editor.range = range
            editor.value = editor.value.replacingOccurrences(of: "б", with: "в")
            return true
        }
        let result = await first.replace(with: "два" + tail, using: editor.remoteEngine(),
                                         willPost: { XCTFail("Stale draft") })
        XCTAssertNil(result)
        XCTAssertEqual(editor.pastes, 0)
        editor.onSelect = nil
    }

    func testRemoteCorrectionPreservesGraphemesAndRequiresASingleSafeEvent() throws {
        let tail = String(repeating: "а", count: 40)
        for (original, updated) in [
            ("👩🏽‍💻 é" + tail, "👩🏽‍💻 e\u{301}" + tail),
            ("👩🏻‍💻" + tail, "👩🏽‍💻" + tail),
            ("а" + tail, "а\n" + tail),
            ("а!" + tail, "а" + tail),
            (tail, tail + "!"),
            (tail + ".", tail + String(repeating: "😎", count: 16))
        ] {
            let patch = try XCTUnwrap(DropUnicodeInput.correction(from: original, to: updated))
            XCTAssertGreaterThan(patch.range.length, 0)
            XCTAssertEqual(DropUnicodeInput.chunks(patch.text), [patch.text])
            let result = (original as NSString).replacingCharacters(in: patch.range, with: patch.text)
            XCTAssertTrue(result.utf16.elementsEqual(updated.utf16))
        }
        XCTAssertNil(DropUnicodeInput.correction(from: tail, to: String(repeating: "😎", count: 17)))
        XCTAssertNil(DropUnicodeInput.correction(from: tail, to: "\n" + tail))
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

    func testBlankParagraphCanPublishThePasteBeforeRemovingItsPlaceholder() async throws {
        for prefix in ["", "Paragraph 👩‍💻\n\n"] {
            let editor = Editor()
            editor.value = prefix + "\n"
            editor.range = NSRange(location: prefix.utf16.count, length: 0)
            let initial = try editor.drop("Draft")
            // AX has the new words and caret now. The placeholder goes away
            // on the next turn of the editor's run loop.
            let publication = Task { @MainActor in editor.value = prefix + "Draft" }
            let confirmed = await initial.confirmed()
            await publication.value
            let target = try XCTUnwrap(confirmed)
            XCTAssertEqual(target.check(), .ready)
            XCTAssertEqual(target.range, NSRange(location: prefix.utf16.count, length: 5))
            editor.value += "\n"
            XCTAssertEqual(target.check(), .length, "Only the initial confirmation may consume a break")
            XCTAssertEqual(editor.pastes, 0)
        }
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

    func testLiveEditsAdvanceOneRangeAndFinishWithoutAnotherPost() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let first = try editor.drop("Привет 👋🏾")
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        let edit = DropEditRequest.Result(action: .edit, text: "Добрый день", chunk: nil, formatting: .plain)
        let both = DropEditRequest.Result(action: .both, text: "Добрый вечер. До завтра", chunk: "До завтра",
                                          formatting: .plain, revised: "Добрый вечер.")
        for result in [edit, both] {
            let applied = await session.applyLive(result, to: context, using: engine) { true }
            XCTAssertTrue(applied)
            XCTAssertTrue(session.hasRepeat)
            XCTAssertFalse(session.offersEdit)
            XCTAssertFalse(context.mayHavePosted)
            XCTAssertNil(context.pending)
            XCTAssertEqual(editor.value, "📌 " + result.text + ".")
            XCTAssertEqual(context.liveOriginal?.text, first.text)
            XCTAssertEqual(context.target.previousDictation, result.text)
            XCTAssertTrue(context.target.matches())
        }
        XCTAssertTrue(session.finishLive(context))
        XCTAssertFalse(session.hasRepeat)
        XCTAssertFalse(session.finishLive(context))
        XCTAssertEqual(editor.pastes, 2)
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.target.previousDictation, both.text)
        XCTAssertNil(next?.liveOriginal)
        await engine.waitForPendingRestore()
    }

    func testLiveWritesRejectUnrelatedPrefixAndLeaveNewDraftForOrdinaryDelivery() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let context = try await longDraft(in: editor, session: session)
        let append = DropEditRequest.Result(action: .append, text: "Wrong prefix More", chunk: "More", formatting: .plain)
        let skipped = await session.applyLive(append, to: context, using: engine) { true }
        XCTAssertFalse(skipped)
        editor.paste(" — ")
        let check = await session.prepare(context)
        XCTAssertEqual(check, .ready)
        XCTAssertTrue(context.isNewDraft)
        let edit = DropEditRequest.Result(action: .edit, text: "New", chunk: nil, formatting: .plain)
        let applied = await session.applyLive(edit, to: context, using: engine) { true }
        XCTAssertFalse(applied)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertNil(context.liveOriginal)
        XCTAssertNil(context.pending)
    }

    func testLiveCancellationRestoresOriginalOnlyAtLastConfirmedCaret() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let context = try await longDraft(in: editor, session: session)
        editor.paste("\n")
        let original = editor.value
        let check = await session.prepare(context)
        XCTAssertEqual(check, .ready)
        for text in ["Вчера", "Сегодня"] {
            let edit = DropEditRequest.Result(action: .edit, text: text, chunk: nil, formatting: .plain)
            let applied = await session.applyLive(edit, to: context, using: engine) { true }
            XCTAssertTrue(applied)
            XCTAssertEqual(context.target.previousDictation, text)
            XCTAssertEqual(editor.value, text + "\n")
        }
        let last = editor.value, caret = editor.range
        for mismatch in ["focus", "caret", "content", "retired"] {
            editor.focused = mismatch != "focus"
            editor.range = mismatch == "caret" ? NSRange(location: 0, length: 0) : caret
            editor.value = mismatch == "content" ? "сегодня\n" : last
            let restored = await session.rollbackLive(context, using: engine) { mismatch != "retired" }
            XCTAssertFalse(restored)
            XCTAssertEqual(editor.pastes, 2)
        }
        let restored = await session.rollbackLive(context, using: engine) { true }
        XCTAssertTrue(restored)
        XCTAssertEqual(editor.value, original)
        XCTAssertTrue(context.target.matches())
        XCTAssertNil(context.liveOriginal)
        XCTAssertFalse(context.mayHavePosted)
        XCTAssertFalse(session.finishLive(context))
        XCTAssertEqual(editor.pastes, 3)
        await engine.waitForPendingRestore()
    }

    func testLiveSpeechCanRetireBeforePostingButCannotSkipReadBack() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let context = try await longDraft(in: editor, session: session)
        let edit = DropEditRequest.Result(action: .edit, text: "Среда", chunk: nil, formatting: .plain)
        var current = true
        editor.onCommandDown = { current = false }
        let stale = await session.applyLive(edit, to: context, using: engine) { current }
        XCTAssertFalse(stale)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertTrue(context.target.matches())
        XCTAssertNil(context.pending)
        XCTAssertNil(context.liveOriginal)
        editor.onCommandDown = nil
        let written = await session.applyLive(edit, to: context, using: engine) { editor.pastes == 0 }
        XCTAssertTrue(written)
        XCTAssertEqual(context.target.text, edit.text)
        XCTAssertFalse(context.mayHavePosted)
        XCTAssertEqual(editor.pastes, 1)

        editor.onCommandDown = { [weak editor] in editor?.clipboard = "Different" }
        let later = DropEditRequest.Result(action: .edit, text: "Пятница", chunk: nil, formatting: .plain)
        let uncertain = await session.applyLive(later, to: context, using: engine) { true }
        XCTAssertFalse(uncertain)
        XCTAssertTrue(context.mayHavePosted)
        XCTAssertNil(context.pending)
        editor.value = edit.text
        editor.range = NSRange(location: edit.text.utf16.count, length: 0)
        let replay = await session.applyLive(later, to: context, using: engine) { true }
        let rollback = await session.rollbackLive(context, using: engine) { true }
        XCTAssertFalse(replay)
        XCTAssertFalse(rollback)
        XCTAssertFalse(session.finishLive(context))
        XCTAssertEqual(editor.pastes, 2)
        await engine.waitForPendingRestore()
    }

    func testLiveChangeHighlightsOnlyTheInsertedWordsWhileRecording() async throws {
        let editor = Editor()
        editor.geometry = { CGRect(x: 80 + $0.location * 8, y: 170, width: $0.length * 8, height: 19) }
        let updated = try editor.drop("One five three")
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.showLiveChange(updated, replacing: "One two three")
        await glow.waitForLayout()
        glow.endLiveTracking()
        let root = try XCTUnwrap(glow.panel?.contentView?.layer)
        XCTAssertEqual(root.sublayers?.map(\.frame.width), [32])
        XCTAssertNotNil(root.animation(forKey: "finish"))
        glow.show(updated)
        await glow.waitForLayout()
        glow.endLiveTracking()
        XCTAssertNil(glow.panel)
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
    private func longDraft(in editor: Editor, session: DropEditSession) async throws -> DropEditSession.Context {
        editor.value = ""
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

    func testRepeatAppendsOnceWhenAnInlineBreakConsumesItsPlaceholder() async throws {
        for changeBeforePaste in [false, true] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            let first = editor.value
            editor.paste("\n")
            editor.value += "\n" // The editor exposes a final <br> after the caret.
            let ready = await session.prepare(context)
            XCTAssertEqual(ready, .ready)
            XCTAssertEqual(context.target.previousDictation, first)
            let result = DropEditRequest.Result(action: .append, text: first + " Next", chunk: "Next", formatting: .plain)
            let engine = changeBeforePaste ? editor.engine() : editor.remoteEngine { editor.value.removeLast() }
            editor.onCommandDown = { [weak editor] in editor?.value = first + "\nx" }
            let sent = await session.applyLive(result, to: context, using: engine) { true }
            await engine.waitForPendingRestore()
            XCTAssertEqual(sent, !changeBeforePaste)
            XCTAssertEqual(editor.pastes, changeBeforePaste ? 0 : 1)
            XCTAssertEqual(editor.value, first + (changeBeforePaste ? "\nx" : "\nNext"))
            if sent {
                XCTAssertEqual(context.target.previousDictation, "Next")
                XCTAssertTrue(context.target.matches())
            }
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

    func testBlankDraftNeedsStableProofAndNeverCarriesTheSentTextIntoAnotherRequest() async throws {
        for placeholder in ["", "\n"] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let context = try await longDraft(in: editor, session: session)
            editor.value = placeholder
            editor.range = NSRange(location: 0, length: 0)
            let state = await session.prepare(context)
            XCTAssertEqual(state, .ready)
            XCTAssertTrue(context.isNewDraft)
            XCTAssertTrue(context.target.text.isEmpty)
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

    func testVerifiedEditStaysOnTheEdgeThroughDrawerAndRepeatedDrop() async throws {
        let suite = "EdgeEdit-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let keys = HotkeyPreferences(defaults: defaults)
        keys.dropVoiceShortcut = .combo(.optionQ)
        keys.dropVoiceGesture = .tap
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropState: state, dropProviderBrand: { nil })
        flow.bindDropEditHint(session: session, hotkeys: keys)
        let bridge = IslandHoverHitBridge()
        var current: EdgePresentation?
        let view = IslandView(edge: EdgeAnchor(side: .top, fraction: 0.12), onEdgeChange: { current = $0 },
            appState: state, hoverHitBridge: bridge, agentFlow: flow,
            displayPreferences: DisplayPreferences(defaults: defaults), hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(210))
            host.layoutSubtreeIfNeeded()
        }
        state.phase = .inserting
        var first = try editor.drop("Draft")
        first.offerDiagnostics = DropEditDiagnostics()
        session.offer(first) { self.repeatRoute }
        try await waitForHint(session, true)
        try await settle()
        XCTAssertEqual(flow.editHintState, .drop)
        XCTAssertNil(current?.fan?.editHint)
        state.phase = .idle
        try await settle()
        XCTAssertEqual(flow.editHintState, .requested)
        let model = EdgeFanModel()
        model.status = try XCTUnwrap(current?.fan)
        XCTAssertNotNil(model.editLegend)
        XCTAssertEqual(current?.showsIsland, false)
        XCTAssertEqual(current?.fan?.editHint, EdgeEditHint(shortcut: .combo(.optionQ), gesture: .tap))
        XCTAssertEqual(current?.fan?.permitsHover, true)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertEqual(current?.fan?.drawerOpen, true)
        XCTAssertEqual(flow.editHintState, .suppressed)
        XCTAssertNil(current?.fan?.editHint)
        model.status = try XCTUnwrap(current?.fan)
        XCTAssertNil(model.editLegend)
        bridge.dismissals.send(())
        try await settle()
        XCTAssertNotNil(current?.fan?.editHint)
        XCTAssertEqual(flow.editHintState, .requested)
        model.status = try XCTUnwrap(current?.fan)
        XCTAssertNotNil(model.editLegend)
        state.phase = .recording
        try await settle()
        XCTAssertNil(current?.fan?.editHint)
        XCTAssertEqual(current?.fan?.voice, .dropVoice)
        session.reset()
        state.phase = .idle
        try await settle()
        XCTAssertNil(current?.fan?.editHint)
        XCTAssertNil(flow.editHintState)
        XCTAssertEqual(current?.fan?.showsFullRing, false)
        XCTAssertEqual(current?.showsIsland, false)
        XCTAssertFalse(window.isKeyWindow)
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
        XCTAssertEqual(flow.edgeEditHint, EdgeEditHint(shortcut: .combo(.optionQ), gesture: .tap))
        XCTAssertEqual(flow.visibleWing, .hidden)
        XCTAssertEqual(flow.visibleWingWidth, 0)
        XCTAssertFalse(flow.showsAgentSurface)
        XCTAssertEqual(flow.wingFaceWidth, DropEditHint(shortcut: .combo(.optionQ), gesture: .tap).width)
        XCTAssertFalse(flow.blocksHoverDrawer(dropTargetsDrawer: false))
        flow.setEditHintSuppressed(true)
        XCTAssertEqual(flow.wing, .hidden)
        XCTAssertNil(flow.edgeEditHint)
        keys.dropVoiceShortcut = .holdSpace
        flow.setEditHintSuppressed(false)
        XCTAssertEqual(flow.wing, .editHint(.holdSpace, gesture: .hold))
        XCTAssertEqual(flow.edgeEditHint, EdgeEditHint(shortcut: .holdSpace, gesture: .hold))
        flow.agentPhaseChanged(.textInputActive)
        XCTAssertEqual(flow.wing, .composing)
        XCTAssertNil(flow.edgeEditHint)
        XCTAssertTrue(flow.showsAgentSurface)
        flow.agentPhaseChanged(.idle)
        flow.dropPhaseChanged(.recording)
        XCTAssertEqual(flow.wing, .recording(transcript: ""))
        flow.dropPhaseChanged(.inserting)
        XCTAssertEqual(flow.wing, .hidden, "Edit waits for paste to finish")
        flow.dropPhaseChanged(.idle)
        XCTAssertEqual(flow.wing, .editHint(.holdSpace, gesture: .hold))
        flow.dropPhaseChanged(.deliveryFailed, failureMessage: "Retry")
        XCTAssertEqual(flow.wing, .deliveryFailed(message: "Retry"))
        XCTAssertNil(flow.edgeEditHint)
        XCTAssertEqual(flow.visibleWing, .deliveryFailed(message: "Retry"))
        session.reset()
        flow.dropPhaseChanged(.idle)
        XCTAssertEqual(flow.wing, .hidden)
        XCTAssertNil(flow.edgeEditHint)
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
                let reply = retry ? #"["edit",["rewrite","Коротко."]"# : #"["invalid",[],""]"#
                _ = try await request.decode(reply, fillerTerms: [])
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
                let valid = #"["edit",["rewrite","Коротко."],""]"#
                let result = try await request.decode("```json\n\(valid)\n```", fillerTerms: [])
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

extension DropEditTests {
    private func liveTake(_ editor: Editor, _ session: DropEditSession, _ engine: AutoPasteEngine,
                          infer: @escaping (DropEditLive.Input) async throws -> String) throws -> DropEditLive {
        let first = try editor.drop("Встреча в среду в 15:00")
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        return DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                            mode: { .fast }, isCurrent: { true }) { input, _, mode in
            let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                          outputLanguage: nil, formatting: .plain, live: true,
                                          recordingEnded: input.recordingEnded,
                                          precedingCommand: input.precedingCommand, original: input.original)
            return try await request.decode(infer(input), fillerTerms: [])
        }
    }

    func testLiveThreeSpokenChangesUseOnlyNewWordsThenStopWithoutReplay() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var requests = [DropEditLive.Input]()
        let live = try liveTake(editor, session, engine) { input in
            requests.append(input)
            if input.recordingEnded { return #"["none",[],""]"# }
            switch input.speech {
            case "Замени среду на": return #"["wait",[],""]"#
            case "Замени среду на пятницу": return #"["edit",[["среду","пятницу"]],""]"#
            case "Нет, лучше в четверг": return #"["edit",[["пятницу","четверг"]],""]"#
            case "И время на шесть вечера": return #"["edit",[["15:00","18:00"]],""]"#
            default: XCTFail(input.speech); throw DropEditRequest.Failure.invalid(.envelope)
            }
        }
        live.receive("Замени среду на", now: 0)
        XCTAssertNil(live.sample(level: 0.02, now: 0.29))
        XCTAssertNil(live.sample(level: 0.81, now: 0.42))
        XCTAssertNil(live.sample(level: 0.02, now: 0.6))
        await live.sample(level: 0.02, now: 0.82)?.value
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertNil(live.sample(level: 0.02, now: 0.95))

        var transcript = ""
        for (index, step) in [
            ("Замени среду на пятницу", "пятницу в 15:00"),
            ("Нет, лучше в четверг", "четверг в 15:00"),
            ("И время на шесть вечера", "четверг в 18:00")
        ].enumerated() {
            let time = Double(index + 1)
            let previous = transcript
            transcript += (previous.isEmpty ? "" : ". ") + step.0
            live.receive(transcript, now: time)
            await live.sample(level: 0.02, now: time + 0.4)?.value
            XCTAssertEqual(editor.value, "📌 Встреча в " + step.1 + ".")
            XCTAssertEqual(requests.last?.precedingCommand, previous.isEmpty ? nil : previous)
            XCTAssertTrue(session.hasRepeat)
            XCTAssertEqual(editor.pastes, index + 1)
        }
        live.receive(transcript + ".", now: 4)
        await live.sample(level: 0.02, now: 4.4)?.value
        await live.finish(transcript: transcript + ".")
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        XCTAssertEqual(live.appliedSpeech, transcript + ".")
        XCTAssertNil(DropEditLive.input(for: transcript + ".", in: context, mode: .fast))
        let switched = try XCTUnwrap(DropEditLive.input(for: transcript, in: context, mode: .smart))
        XCTAssertEqual(switched.previous, "Встреча в среду в 15:00")
        XCTAssertTrue(switched.rebased)
        XCTAssertEqual(switched.speech, transcript)
        XCTAssertThrowsError(try switched.validated(.init(action: .append, text: transcript, chunk: transcript, formatting: .plain)))
        XCTAssertTrue(session.finishLive(context))
        XCTAssertEqual(requests.count, 5)
        let review = try XCTUnwrap(requests.last)
        XCTAssertTrue(review.recordingEnded)
        XCTAssertEqual(review.original, "Встреча в среду в 15:00")
        XCTAssertEqual(review.previous, "Встреча в четверг в 18:00")
        XCTAssertEqual(review.precedingCommand, transcript)
        XCTAssertEqual(review.speech, transcript + ".")
        XCTAssertEqual(editor.pastes, 3)
        await engine.waitForPendingRestore()
    }

    func testLiveRecognizerCorrectionRecalculatesFromOriginalAndEscapeRestores() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var requests = [DropEditLive.Input]()
        let live = try liveTake(editor, session, engine) { input in
            requests.append(input)
            return input.speech.hasSuffix("пятницу")
                ? #"["edit",[["среду","пятницу"]],""]"#
                : #"["edit",[["среду","субботу"]],""]"#
        }
        let original = editor.value
        live.receive("На пятницу", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        live.receive("На субботу", now: 1)
        await live.sample(level: 0, now: 1.4)?.value
        XCTAssertEqual(requests.map(\.previous), Array(repeating: "Встреча в среду в 15:00", count: 2))
        XCTAssertEqual(editor.value, "📌 Встреча в субботу в 15:00.")
        let restored = await live.cancelAndRestore { true }
        XCTAssertTrue(restored)
        XCTAssertEqual(editor.value, original)
        live.receive("Ещё", now: 2)
        XCTAssertNil(live.sample(level: 0, now: 3))
        await engine.waitForPendingRestore()
    }

    func testLiveNewSpeechSupersedesLateModelAndStopAwaitsMatchingResponseOnce() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var pending: CheckedContinuation<String, Never>?
        var reviews = [DropEditLive.Input]()
        let live = try liveTake(editor, session, editor.engine()) { input in
            if input.recordingEnded {
                reviews.append(input)
                return #"["none",[],""]"#
            }
            return await withCheckedContinuation { pending = $0 }
        }
        live.receive("В пятницу", now: 0)
        let old = live.sample(level: 0, now: 0.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let first = try XCTUnwrap(pending)
        pending = nil
        live.receive("В пятницу, нет в четверг", now: 1)
        first.resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
        await old?.value
        XCTAssertEqual(editor.pastes, 0)
        let newest = live.sample(level: 0, now: 1.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let last = try XCTUnwrap(pending)
        live.stop()
        let final = "В пятницу, нет в четверг."
        let finish = Task { await live.finish(transcript: final) }
        let repeated = Task { await live.finish(transcript: final) }
        await Task.yield()
        XCTAssertEqual(editor.pastes, 0)
        last.resume(returning: #"["edit",[["среду","четверг"]],""]"#)
        await newest?.value
        await finish.value
        await repeated.value
        await live.finish(transcript: final)
        let closed = await session.closeRecording()
        XCTAssertTrue(closed?.closed == true)
        XCTAssertEqual(closed?.lastLiveAction, .edit)
        XCTAssertEqual(editor.value, "📌 Встреча в четверг в 15:00.")
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(reviews.map(\.speech), [final])
        XCTAssertEqual(reviews.first?.previous, "Встреча в четверг в 15:00")
    }

    func testOneRepairForMalformedResponseAndNoRepairForDeliberateWait() async throws {
        for failure in [DropEditRequest.Failure.invalid(.envelope), .waiting] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var calls = [Bool]()
            var repairs = [Bool]()
            let live = try liveTake(editor, session, editor.engine()) { input in
                calls.append(input.recordingEnded)
                repairs.append(DropEditRepair.active)
                throw failure
            }
            live.receive("Замени среду на", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            await live.sample(level: 0, now: 2)?.value
            XCTAssertNil(live.sample(level: 0, now: 3))
            await live.finish(transcript: "Замени среду на")
            let closed = await session.closeRecording()
            XCTAssertTrue(closed?.closed == true)
            XCTAssertNil(closed?.pending)
            if case .waiting = failure {
                XCTAssertEqual(calls, [false, true])
                XCTAssertEqual(repairs, [false, false])
            } else {
                XCTAssertEqual(calls, [false, false, true])
                XCTAssertEqual(repairs, [false, true, false])
            }
            XCTAssertEqual(editor.pastes, 0)
        }
    }

    func testLiveUnconfirmedFirstWriteSurvivesEmptyFinalAndLateRollingPreview() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let live = try liveTake(editor, session, engine) { _ in
            #"["edit",[["среду","четверг"]],""]"#
        }
        editor.onCommandDown = { editor.clipboard = "Different" }
        live.receive("В четверг", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        await live.finish(transcript: "")
        live.receive("поздно", shifted: true, now: 15)
        XCTAssertTrue(live.incompleteWindow)
        XCTAssertEqual(live.appliedSpeech, "В четверг")
        let context = await session.claim()
        XCTAssertNotNil(context?.liveUnconfirmed)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testShotDefersLiveEditThroughPostingAndOnlyResumesTheVerifiedPhrase() async throws {
        for scenario in ["active", "settling", "command down", "changed field", "cancelled"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { AppState.shared.screenshotActive = false; session.reset() }
            var requests = [Bool]()
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input.recordingEnded)
                if input.recordingEnded {
                    XCTAssertEqual(input.previous, "Встреча в четверг в 15:00", scenario)
                    return #"["none",[],""]"#
                }
                return #"["edit",[["среду","четверг"]],""]"#
            }
            switch scenario {
            case "settling": editor.onSettle = { AppState.shared.screenshotActive = true }
            case "command down": editor.onCommandDown = { AppState.shared.screenshotActive = true }
            default: AppState.shared.screenshotActive = true
            }
            live.receive("В четверг", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            XCTAssertEqual(requests, [false], scenario)
            XCTAssertEqual(editor.pastes, 0, scenario)
            XCTAssertNil(live.sample(level: 0, now: 1))
            if scenario == "active" { XCTAssertEqual(editor.changeCount, 0) }
            if scenario == "changed field" { editor.paste(" Manual") }
            if scenario == "cancelled" { live.cancel() }
            editor.onSettle = nil
            editor.onCommandDown = nil
            AppState.shared.screenshotActive = false
            await live.sample(level: 0, now: 2)?.value
            await live.finish(transcript: "В четверг")
            let resumed = scenario != "changed field" && scenario != "cancelled"
            XCTAssertEqual(requests, resumed ? [false, true] : [false], scenario)
            XCTAssertEqual(editor.pastes, resumed ? 1 : 0, scenario)
            XCTAssertEqual(editor.value.contains("четверг"), resumed, scenario)
            await engine.waitForPendingRestore()
        }
    }

    func testStopDuringShotPreservesAnEditAfterAnAcknowledgement() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { AppState.shared.screenshotActive = false; session.reset() }
        let live = try liveTake(editor, session, editor.engine()) { input in
            input.speech == "Хорошо" ? #"["none",[],""]"# : #"["edit",[["среду","четверг"]],""]"#
        }
        live.receive("Хорошо", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        AppState.shared.screenshotActive = true
        let final = "Хорошо. В четверг"
        await live.finish(transcript: final)
        let closed = await session.closeRecording()
        let context = try XCTUnwrap(closed)
        XCTAssertEqual(context.liveSpeech, "Хорошо")
        let take = DropProcessingRetry(rawText: final, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
        let store = try SQLiteHistoryStore(path: ":memory:")
        let notice = try XCTUnwrap(context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store)))
        let rows = try store.latestDropEntries(limit: 2)
        XCTAssertEqual(rows.map(\.rawTranscript), ["В четверг"])
        XCTAssertEqual(rows.map(\.formattedText), ["В четверг"])
        XCTAssertEqual(notice.dropHistoryID, rows.first?.id)
        AppState.shared.screenshotActive = false
        await live.finish(transcript: final)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testLiveShiftedWindowWithoutOverlapAndHeldModifierNeverPost() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var calls = 0
        let live = try liveTake(editor, session, editor.engine(flags: .maskAlternate)) { _ in
            calls += 1
            return #"["edit",[["среду","четверг"]],""]"#
        }
        live.receive("В четверг", now: 0)
        await live.sample(level: 0, now: 0.41)?.value
        XCTAssertEqual(editor.changeCount, 0)
        XCTAssertEqual(editor.pastes, 0)
        live.receive("теперь убери дату", shifted: true, now: 15)
        XCTAssertNil(live.sample(level: 0, now: 15.4))
        XCTAssertEqual(calls, 1)
        let closed = await session.closeRecording()
        XCTAssertTrue(closed?.closed == true)
        XCTAssertNil(closed?.pending)
    }
}

extension DropEditTests {
    func testLiveMonitorBindsCancellationBeforeFirstCommandAndKeepsListening() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var bound = false
        let live = try liveTake(editor, session, engine) { input in
            XCTAssertTrue(bound)
            return input.previous.contains("среду")
                ? #"["edit",[["среду","пятницу"]],""]"#
                : #"["edit",[["пятницу","четверг"]],""]"#
        }
        defer { live.cancel() }
        live.monitorMicrophone(onVerified: { bound = true }, level: { 0.02 })
        for _ in 0..<50 where !bound { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(bound)
        for (index, transcript) in ["На пятницу", "На пятницу. Лучше в четверг"].enumerated() {
            live.receive(transcript, now: ProcessInfo.processInfo.systemUptime)
            for _ in 0..<100 where live.appliedSpeech != transcript {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(editor.pastes, index + 1)
            XCTAssertTrue(session.hasRepeat)
        }
        XCTAssertEqual(editor.value, "📌 Встреча в четверг в 15:00.")
        let restored = await live.cancelAndRestore { true }
        XCTAssertTrue(restored)
        XCTAssertEqual(editor.value, "📌 Встреча в среду в 15:00.")
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testStopAppliesSecondAnswerOnceAndDoesNotReplayOnRetry() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var pending: CheckedContinuation<String, Never>?
        var calls = 0
        let live = try liveTake(editor, session, engine) { input in
            calls += 1
            if input.recordingEnded { return #"["none",[],""]"# }
            if calls == 1 { return #"["edit",[["среду","пятницу"]],""]"# }
            return await withCheckedContinuation { pending = $0 }
        }
        live.receive("В пятницу", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        live.receive("В пятницу. Лучше в четверг", now: 1)
        let late = live.sample(level: 0, now: 1.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let answer = try XCTUnwrap(pending)
        live.stop()
        live.receive("Перенеси встречу на субботу.", now: 2)
        XCTAssertNil(live.sample(level: 0, now: 2.4))
        let finish = Task { await live.finish(transcript: "В пятницу. Лучше в четверг.") }
        await Task.yield()
        XCTAssertEqual(editor.pastes, 1)
        answer.resume(returning: #"["edit",[["пятницу","четверг"]],""]"#)
        await finish.value
        await late?.value
        let claimed = await session.closeRecording()
        let context = try XCTUnwrap(claimed)
        XCTAssertEqual(context.target.previousDictation, "Встреча в четверг в 15:00")
        let retry = DropEditRequest.Result(action: .edit, text: "В субботу", chunk: nil, formatting: .plain)
        let replayed = await session.apply(retry, to: context, using: engine) { true }
        XCTAssertFalse(replayed)
        XCTAssertTrue(session.finishLive(context))
        XCTAssertEqual(editor.value, "📌 Встреча в четверг в 15:00.")
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(calls, 3)
        await engine.waitForPendingRestore()
    }

    func testLiveEditApprovalAndContinuationChooseThreeDifferentActions() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var requests = [DropEditLive.Input]()
        let live = try liveTake(editor, session, engine) { input in
            requests.append(input)
            switch input.speech {
            case "В пятницу": return #"["edit",[["среду","пятницу"]],""]"#
            case "Да, так хорошо": return #"["none",[],""]"#
            case "Принесу макеты": return #"["append",[],""]"#
            default: XCTFail(input.speech); throw DropEditRequest.Failure.invalid(.envelope)
            }
        }
        live.receive("В пятницу", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        let before = editor.value
        let copies = editor.changeCount
        live.receive("В пятницу. Да, так хорошо", now: 1)
        await live.sample(level: 0, now: 1.4)?.value
        XCTAssertEqual(editor.value, before)
        XCTAssertEqual(editor.changeCount, copies)
        XCTAssertEqual(editor.pastes, 1)
        live.receive("В пятницу. Да, так хорошо. Принесу макеты", now: 2)
        await live.sample(level: 0, now: 2.4)?.value
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00 Принесу макеты.")
        XCTAssertEqual(editor.clipboard, " Принесу макеты")
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(requests.last?.previous, "Встреча в пятницу в 15:00")
        live.stop()
        let closed = await session.closeRecording()
        let context = try XCTUnwrap(closed)
        XCTAssertTrue(session.finishLive(context))
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(requests.count, 3)
        await engine.waitForPendingRestore()
    }

    func testLiveTypedLineBreakStaysLocalAndEscapeRestoresWholeDraftAfterAppend() async throws {
        for action in [DropEditRequest.Action.append, .both] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let context = try await longDraft(in: editor, session: session)
            editor.paste("\n")
            let original = editor.value
            let ready = await session.prepare(context)
            XCTAssertEqual(ready, .ready)
            let prefix = action == .append ? context.target.previousDictation : "Новый"
            let result = DropEditRequest.Result(action: action, text: prefix + " Макет", chunk: "Макет",
                                                formatting: .plain, revised: action == .both ? prefix : nil)
            let appended = await session.applyLive(result, to: context, using: engine) { true }
            XCTAssertTrue(appended)
            XCTAssertEqual(editor.value, prefix + "\nМакет")
            XCTAssertEqual(context.target.previousDictation, "Макет")
            let edit = DropEditRequest.Result(action: .edit, text: "Чертёж", chunk: nil, formatting: .plain)
            let edited = await session.applyLive(edit, to: context, using: engine) { true }
            XCTAssertTrue(edited)
            XCTAssertEqual(editor.value, prefix + "\nЧертёж")
            let restored = await session.rollbackLive(context, using: engine) { true }
            XCTAssertTrue(restored)
            XCTAssertEqual(editor.value, original)
            await engine.waitForPendingRestore()
        }
    }

    func testStopDuringSecondPasteSettleFinishesItAndPunctuationAloneDoesNotCancelFirst() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let live = try liveTake(editor, session, engine) { input in
            if input.recordingEnded { return #"["none",[],""]"# }
            return input.previous.contains("среду") ? #"["edit",[["среду","пятницу"]],""]"#
                : #"["edit",[["пятницу","четверг"]],""]"#
        }
        editor.onSettle = { live.receive("В пятницу.", now: 0.5) }
        live.receive("В пятницу", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        editor.onSettle = { live.stop() }
        live.receive("В пятницу. В четверг", now: 1)
        await live.sample(level: 0, now: 1.4)?.value
        editor.onSettle = nil
        await live.finish(transcript: "В пятницу. В четверг")
        let closed = await session.closeRecording()
        XCTAssertTrue(session.finishLive(try XCTUnwrap(closed)))
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(editor.value, "📌 Встреча в четверг в 15:00.")
        await engine.waitForPendingRestore()
    }

    func testLiveWindowCanRecoverOverlapBeforeStop() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let live = try liveTake(editor, session, engine) { input in
            input.speech == "Замени среду на пятницу"
                ? #"["edit",[["среду","пятницу"]],""]"#
                : #"["edit",[["пятницу","субботу"]],""]"#
        }
        live.receive("Замени среду на пятницу", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        live.receive("на пятницу нет", shifted: true, now: 15)
        XCTAssertNil(live.sample(level: 0, now: 15.4))
        live.receive("среду на пятницу нет лучше в субботу", shifted: true, now: 16)
        await live.sample(level: 0, now: 16.4)?.value
        XCTAssertEqual(editor.value, "📌 Встреча в субботу в 15:00.")
        XCTAssertEqual(editor.pastes, 2)
        await engine.waitForPendingRestore()
    }

    func testStopBeforeFirstPreviewDistinguishesSentDraftFromStillActiveEdit() async throws {
        for sent in [true, false] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            if sent {
                editor.value = ""
                editor.range = NSRange(location: 0, length: 0)
            }
            session.markStopped()
            XCTAssertEqual(session.canCancelStoppedEdit, !sent)
            let closed = await session.closeRecording()
            XCTAssertEqual(closed != nil, !sent)
            XCTAssertEqual(context.isNewDraft, sent)
            XCTAssertEqual(context.closed, !sent)
            XCTAssertEqual(editor.pastes, 0)
        }
    }
}

extension DropEditTests {
    func testFreshTypingOrSendAfterStopNeverRebindsTheInstruction() async throws {
        for sent in [true, false] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            session.markStopped()
            if sent {
                editor.value = ""
                editor.range = NSRange(location: 0, length: 0)
            } else {
                editor.paste(" New")
            }
            let closed = await session.closeRecording()
            XCTAssertTrue(closed === context)
            XCTAssertTrue(context.closed)
            XCTAssertFalse(context.isNewDraft)
            let answer = DropEditRequest.Result(action: .append, text: context.target.text + " More",
                                                chunk: "More", formatting: .plain)
            let delivered = await session.apply(answer, to: context, using: editor.engine()) { true }
            XCTAssertFalse(delivered)
            XCTAssertEqual(editor.pastes, 0)
        }
    }

    func testStopDoesNotAdoptASecondFreshInsertionDuringFinalRecognition() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let context = try await longDraft(in: editor, session: session)
        editor.paste(" First")
        session.markStopped()
        editor.paste(" Second")
        let closed = await session.closeRecording()
        XCTAssertTrue(closed === context)
        XCTAssertFalse(context.isNewDraft)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testCorrectedContinuationAppearsOnlyOnceAndOnlyWhileActive() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        let live = try liveTake(editor, session, engine) { _ in #"["append",[],""]"# }
        live.receive("Принесу макет", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        live.receive("Принесу макеты", now: 1)
        await live.sample(level: 0, now: 1.4)?.value
        let accepted = editor.value
        XCTAssertEqual(accepted, "📌 Встреча в среду в 15:00 Принесу макеты.")
        live.stop()
        session.markStopped()
        live.receive("Принесу макеты в пятницу", now: 2)
        XCTAssertNil(live.sample(level: 0, now: 2.4))
        let closed = await session.closeRecording()
        XCTAssertTrue(session.finishLive(try XCTUnwrap(closed)))
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(editor.value, accepted)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testNoiseDefersTheLiveAnswerUntilQuietOrFinalReview() async throws {
        for scenario in ["quiet", "revised", "stopped", "changedField"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            var calls = 0
            var pending: CheckedContinuation<String, Never>?
            let live = try liveTake(editor, session, engine) { input in
                calls += 1
                if input.recordingEnded { return #"["none",[],""]"# }
                if calls > 1 { return #"["edit",[["среду","четверг"]],""]"# }
                return await withCheckedContinuation { pending = $0 }
            }
            live.receive("В пятницу", now: 0)
            let first = live.sample(level: 0.02, now: 0.4)
            for _ in 0..<100 where pending == nil { await Task.yield() }
            XCTAssertNil(live.sample(level: 0.8, now: 0.6))
            try XCTUnwrap(pending).resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
            await first?.value
            XCTAssertEqual(editor.pastes, 0)
            switch scenario {
            case "stopped":
                live.stop()
                await live.finish(transcript: "В пятницу.")
            case "revised": live.receive("В четверг", now: 0.7)
            case "changedField": editor.focused = false
            default: break
            }
            await live.sample(level: 0.02, now: 1.2)?.value
            await live.sample(level: 0.02, now: 1.8)?.value
            XCTAssertEqual(calls, ["revised", "stopped"].contains(scenario) ? 2 : 1, scenario)
            XCTAssertEqual(editor.pastes, ["quiet", "revised", "stopped"].contains(scenario) ? 1 : 0, scenario)
            let day = ["quiet", "stopped"].contains(scenario) ? "пятницу" : scenario == "revised" ? "четверг" : "среду"
            XCTAssertEqual(editor.value, "📌 Встреча в " + day + " в 15:00.", scenario)
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    func testSpeakingTheNextCommandWhileTheFirstModelCallRunsUpdatesTheVerifiedDraftInOrder() async throws {
        for separator in [". ", " "] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var calls = [DropEditLive.Input]()
            var pending: CheckedContinuation<String, Never>?
            let live = try liveTake(editor, session, engine) { input in
                calls.append(input)
                if input.recordingEnded { return #"["none",[],""]"# }
                if calls.count == 1 { return await withCheckedContinuation { pending = $0 } }
                return #"["edit",[["15:00","18:00"]],""]"#
            }
            live.receive("В пятницу", now: 0)
            let first = live.sample(level: 0.02, now: 0.4)
            for _ in 0..<100 where pending == nil { await Task.yield() }
            let answer = try XCTUnwrap(pending)
            let prefix = "В пятницу" + separator
            live.receive(prefix + "И время", now: 0.8)
            XCTAssertNil(live.sample(level: 0.8, now: 0.85))
            live.receive(prefix + "И время на шесть", now: 1.0)
            XCTAssertNil(live.sample(level: 0.8, now: 1.05))
            answer.resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
            await first?.value
            XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
            XCTAssertEqual(calls.count, 1)
            live.receive(prefix + "И время на шесть вечера", now: 1.25)
            await live.sample(level: 0.02, now: 1.7)?.value
            XCTAssertEqual(calls.map(\.speech), ["В пятницу", "И время на шесть вечера"])
            XCTAssertEqual(calls.last?.previous, "Встреча в пятницу в 15:00")
            XCTAssertEqual(calls.last?.precedingCommand, "В пятницу")
            XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 18:00.")
            XCTAssertEqual(editor.pastes, 2)
            await live.finish(transcript: prefix + "И время на шесть вечера")
            XCTAssertEqual(calls.count, 3)
            XCTAssertEqual(calls.last?.speech, prefix + "И время на шесть вечера")
            XCTAssertEqual(editor.pastes, 2)
            await engine.waitForPendingRestore()
        }
    }

    func testWaitingResponseLeavesUnfinishedWordsForTheNextRequest() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var calls = [String]()
        var pending: CheckedContinuation<String, Never>?
        let live = try liveTake(editor, session, engine) { input in
            calls.append(input.speech)
            if calls.count == 1 { return await withCheckedContinuation { pending = $0 } }
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        live.receive("Замени среду на", now: 0)
        let first = live.sample(level: 0.02, now: 0.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        live.receive("Замени среду на пятницу", now: 1)
        XCTAssertNil(live.sample(level: 0.02, now: 1.5))
        try XCTUnwrap(pending).resume(returning: #"["wait",[],""]"#)
        await first?.value
        XCTAssertEqual(editor.pastes, 0)
        await live.sample(level: 0.02, now: 1.6)?.value
        XCTAssertEqual(calls, ["Замени среду на", "Замени среду на пятницу"])
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testVerifiedTailWaitsForTheSameDraftAndPostsOnlyOnce() async throws {
        for stage in ["after answer", "before post", "after stop"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let first = "В пятницу."
            let final = first + " Пришлю макеты"
            var calls = [String]()
            let live = try liveTake(editor, session, engine) { input in
                calls.append(input.speech)
                if input.recordingEnded { return #"["none",[],""]"# }
                if calls.count == 1 { return #"["edit",[["среду","пятницу"]],""]"# }
                if stage == "before post" {
                    editor.onSettle = {
                        editor.onSettle = nil
                        editor.reportedLength = editor.value.utf16.count + 1
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(65))
                            editor.reportedLength = nil
                        }
                    }
                } else {
                    editor.reportedLength = editor.value.utf16.count + 1
                }
                return #"["append",[],""]"#
            }
            live.receive(first, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            await engine.waitForPendingRestore()
            XCTAssertEqual(editor.pastes, 1)
            live.receive(final, now: 1)
            await live.sample(level: 0, now: 1.4)?.value
            if stage != "before post" {
                XCTAssertEqual(editor.pastes, 1)
                XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
            }
            let publication = Task { @MainActor in
                if stage == "after stop" { try await Task.sleep(for: .milliseconds(420)) }
                editor.reportedLength = nil
            }
            if stage != "after stop" { try await publication.value }
            await live.finish(transcript: final)
            await live.finish(transcript: final)
            try await publication.value
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            XCTAssertTrue(session.finishLive(context), stage)
            XCTAssertEqual(calls, ["В пятницу.", "Пришлю макеты", final], stage)
            XCTAssertEqual(editor.pastes, 2, stage)
            XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00 Пришлю макеты.", stage)
            await engine.waitForPendingRestore()
        }
    }

    func testVerifiedTailStopsIfTheDraftChangesDuringThePostingCheck() async throws {
        enum Change: CaseIterable { case focus, caret, typing, cancelled, unchangedLengthError }
        for change in Change.allCases {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let live = try liveTake(editor, session, engine) { input in
                input.precedingCommand == nil ? #"["edit",[["среду","пятницу"]],""]"# : #"["append",[],""]"#
            }
            live.receive("В пятницу.", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            await engine.waitForPendingRestore()
            let original = editor.value
            var changed: Task<Void, Never>?
            editor.onSettle = {
                editor.onSettle = nil
                editor.reportedLength = editor.value.utf16.count + 1
                changed = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(15))
                    guard change != .unchangedLengthError else { return }
                    editor.reportedLength = nil
                    switch change {
                    case .focus: editor.focused = false
                    case .caret: editor.range.location -= 1
                    case .typing: editor.value = original.replacingOccurrences(of: "15:00", with: "16:00")
                    case .cancelled: live.cancel()
                    case .unchangedLengthError: break
                    }
                }
            }
            await live.finish(transcript: "В пятницу. Пришлю макеты")
            await changed?.value
            XCTAssertNotNil(changed)
            XCTAssertEqual(editor.pastes, 1)
            XCTAssertEqual(editor.value, change == .typing ? original.replacingOccurrences(of: "15:00", with: "16:00") : original)
            await engine.waitForPendingRestore()
        }
    }

    func testStopAfterBlockedContinuationPreservesOnlyUndeliveredWordsWithoutReplay() async throws {
        for scenario in ["new typing", "lost focus", "late focus change", "Shot", "saving disabled", "recovered"] {
            let session = DropEditSession(enabled: { true })
            defer { AppState.shared.screenshotActive = false; session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            var requests = 0
            let live = try liveTake(editor, session, engine) { input in
                requests += 1
                if input.recordingEnded { return #"["none",[],""]"# }
                if requests == 2 {
                    if scenario == "new typing" { editor.paste(" Manual") }
                    else if scenario == "late focus change" { editor.onSettle = { editor.focused = false } }
                    else if scenario == "Shot" { AppState.shared.screenshotActive = true }
                    else { editor.focused = false }
                }
                return #"["append",[],""]"#
            }
            let prefix = "First sentence."
            let second = prefix + " Next sentence."
            live.receive(prefix, now: 0)
            await live.sample(level: 0.02, now: 0.4)?.value
            XCTAssertEqual(editor.pastes, 1)
            await engine.waitForPendingRestore()
            live.receive(second, now: 1)
            if scenario == "lost focus" { editor.focused = false }
            await live.sample(level: 0.02, now: 1.5)?.value
            XCTAssertEqual(editor.pastes, 1)
            let beforeStop = editor.value
            let recovered = scenario == "recovered"
            if recovered { editor.focused = true }
            // A cached answer may cover less than the final transcript.
            let final = recovered ? second : second + " Final words."
            await live.finish(transcript: final)
            await live.finish(transcript: final)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            XCTAssertEqual(requests, scenario == "lost focus" ? 1 : recovered ? 3 : 2)
            XCTAssertEqual(editor.pastes, recovered ? 2 : 1)
            XCTAssertFalse(context.mayHavePosted)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let saving = scenario != "saving disabled"
            let recorder = saving ? DropHistoryRecorder(store: store) : nil
            let take = DropProcessingRetry(rawText: final, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
            let notice = context.interruptedNotice(for: take, recorder: recorder)
            await engine.waitForPendingRestore()
            if recovered {
                XCTAssertNil(notice)
                XCTAssertTrue(session.finishLive(context))
                XCTAssertTrue(editor.value.contains(second))
                continue
            }
            XCTAssertEqual(editor.value, beforeStop)
            let interruption = try XCTUnwrap(notice, scenario)
            editor.onSettle = nil
            XCTAssertEqual(interruption.canActivate, saving)
            XCTAssertEqual(interruption.body.contains("History"), saving)
            XCTAssertFalse((interruption.title + interruption.body).contains("Next sentence"))
            XCTAssertEqual(context.interruptedNotice(for: take, recorder: recorder)?.dropHistoryID, interruption.dropHistoryID)
            let rows = try store.latestDropEntries(limit: 3)
            XCTAssertEqual(interruption.dropHistoryID, rows.first?.id)
            XCTAssertEqual(rows.map(\.formattedText), saving ? ["Next sentence. Final words.",
                "Встреча в среду в 15:00 First sentence."] : [])
            XCTAssertEqual(rows.map(\.rawTranscript), saving ? ["Next sentence. Final words.", final] : [])
            XCTAssertEqual(context.historyID, rows.last?.id)
            editor.focused = true
            XCTAssertFalse(session.finishLive(context))
        }
    }

    func testBlockedRevisionRetainsDraftWithoutGuessingAMissingSuffix() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var requests = 0
        let live = try liveTake(editor, session, engine) { _ in
            requests += 1
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        live.receive("В пятницу", now: 0)
        await live.sample(level: 0.02, now: 0.4)?.value
        await engine.waitForPendingRestore()
        let before = editor.value
        editor.focused = false
        let revised = "В четверг и на час раньше"
        live.receive(revised, now: 1)
        await live.finish(transcript: revised)
        let closed = await session.closeRecording()
        let context = try XCTUnwrap(closed)
        let store = try SQLiteHistoryStore(path: ":memory:")
        let take = DropProcessingRetry(rawText: revised, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
        let notice = try XCTUnwrap(context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store)))
        XCTAssertFalse(notice.body.contains("remaining"))
        let rows = try store.latestDropEntries(limit: 3)
        XCTAssertEqual(rows.map(\.formattedText), ["Встреча в пятницу в 15:00"])
        XCTAssertEqual(rows.map(\.rawTranscript), [revised])
        XCTAssertEqual(notice.dropHistoryID, rows.first?.id)
        XCTAssertEqual(editor.value, before)
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(requests, 1)
    }

    func testStopBeforeFirstChangeReportsOnlyActualHistoryRetentionAndNeverPosts() async throws {
        for saving in [false, true] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let context = try await longDraft(in: editor, session: session)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let recorder = saving ? DropHistoryRecorder(store: store) : nil
            let raw = "Исправь дату в приглашении"
            func notice(_ words: String) -> LocalNotificationEvent? {
                let take = DropProcessingRetry(rawText: words, targetApp: "Test", targetPID: editor.app.pid, mode: .smart)
                return context.interruptedNotice(for: take, recorder: recorder)
            }
            _ = await session.closeRecording()
            XCTAssertNil(notice("  "))
            let interruption = try XCTUnwrap(notice(raw))
            XCTAssertEqual(interruption.body.contains("History"), saving)
            XCTAssertEqual(interruption.canActivate, saving)
            XCTAssertEqual(interruption.dropHistoryID, try store.latestDropEntries(limit: 1).first?.id)
            XCTAssertEqual(notice(raw)?.dropHistoryID, interruption.dropHistoryID)
            XCTAssertFalse(interruption.body.contains(raw))
            XCTAssertFalse(interruption.title.contains(raw))
            context.liveSpeech = "Оставь как есть"
            XCTAssertNil(notice(context.liveSpeech))
            XCTAssertEqual(try store.latestDropEntries(limit: 3).map(\.rawTranscript), saving ? [raw] : [])
            XCTAssertEqual(editor.pastes, 0)
        }
    }
}

extension DropEditTests {
    func testStopBeforeFirstRequestUsesFinalWordsOnceEvenWithoutAPreview() async throws {
        for preview in ["", "Замени среду на"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var requests = [DropEditLive.Input]()
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input)
                return #"["edit",[["среду","пятницу"]],""]"#
            }
            if !preview.isEmpty {
                live.receive(preview, now: 0)
                XCTAssertNil(live.sample(level: 0.02, now: 0.1))
            }
            live.stop()
            live.stop()
            XCTAssertTrue(requests.isEmpty)
            let final = "Замени среду на пятницу"
            await live.finish(transcript: final)
            await live.finish(transcript: final)
            XCTAssertEqual(requests.map(\.speech), [final])
            XCTAssertEqual(requests.first?.original, "Встреча в среду в 15:00")
            XCTAssertEqual(requests.first?.original, requests.first?.previous)
            XCTAssertNil(requests.first?.precedingCommand)
            XCTAssertEqual(editor.pastes, 1)
            XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
            let closed = await session.closeRecording()
            XCTAssertTrue(session.finishLive(try XCTUnwrap(closed)))
            await engine.waitForPendingRestore()
        }
    }

    func testFinalSuffixWaitsForVerifiedFirstAnswerAndAppendsOnlyOnce() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var pending: CheckedContinuation<String, Never>?
        var calls = [DropEditLive.Input]()
        let live = try liveTake(editor, session, engine) { input in
            calls.append(input)
            if calls.count == 1 { return await withCheckedContinuation { pending = $0 } }
            XCTAssertEqual(editor.pastes, 1)
            return #"["append",[],""]"#
        }
        live.receive("В пятницу", now: 0)
        let first = live.sample(level: 0, now: 0.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let answer = try XCTUnwrap(pending)
        live.stop()
        let final = "В пятницу. Принесу макеты"
        let finish = Task { await live.finish(transcript: final) }
        await Task.yield()
        XCTAssertEqual(calls.count, 1)
        answer.resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
        await first?.value
        await finish.value
        await live.finish(transcript: final)
        XCTAssertEqual(calls.map(\.speech), ["В пятницу", final])
        XCTAssertEqual(calls.last?.previous, "Встреча в пятницу в 15:00")
        XCTAssertEqual(calls.last?.precedingCommand, "В пятницу")
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00 Принесу макеты.")
        XCTAssertEqual(editor.pastes, 2)
        await engine.waitForPendingRestore()
    }

    func testFinalEditChecksItsFieldAndRouteAfterOpenRouterCatalogBeforeSending() async throws {
        enum Change: CaseIterable { case none, focus, typing, model, provider, escape, smart }
        for change in Change.allCases {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let routing = AIRoutingStore(defaults: defaults)
            let selection = FeatureRoute(account: .openRouter, model: "fixture/edit")
            routing.setRoute(selection, for: .dropEdit)
            let box = InMemoryTokenStore.Box()
            let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
            try keys.save("fixture", account: OpenRouterLLMKeyStore.account)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubURLProtocol.self]
            let http = URLSession(configuration: config)
            defer { http.invalidateAndCancel(); StubURLProtocol.reset() }
            let client = OpenRouterLLMClient(session: http, profile: .smart, usageSink: { _ in }, diagnostics: { _ in })
            let processor = PostProcessor(
                llmRoute: .init(feature: .dropSmartCleanup, routing: routing, keys: keys),
                openRouterClient: DropVocabularyClient(client: client, vocabulary: VocabularyCache(defaults: defaults)),
                checks: ModelCheckStore(defaults: defaults)
            )

            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            session.offer(try editor.drop("Meet at 15:00")) { await processor.repeatRoute() }
            session.begin(recipient: editor.app, at: .now)
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .fast }, isCurrent: { true }) { input, context, mode in
                XCTAssertTrue(input.recordingEnded)
                return try await processor.processRepeat(
                    input.speech, previous: input.previous, mode: mode, fillerTerms: [], expectedRoute: context.route,
                    live: true, recordingEnded: input.recordingEnded, original: input.original, recheckField: {
                        let check = context.target.check()
                        guard check == .ready else { throw DropEditLive.FieldUnavailable(check: check) }
                    }
                )
            }

            let catalog = expectation(description: "Edit awaits the public catalog")
            let release = DispatchSemaphore(value: 0)
            StubURLProtocol.reset()
            StubURLProtocol.handler = { request in
                if request.httpMethod == "GET" {
                    XCTAssertEqual(request.url?.lastPathComponent, "models")
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                    catalog.fulfill()
                    XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
                    return (200, [:], Data(#"{"data":[{"id":"fixture/edit"}]}"#.utf8))
                }
                XCTAssertEqual(request.url?.path, "/api/v1/chat/completions")
                return (200, [:], Data(#"{"choices":[{"message":{"content":"[\"edit\",[[\"15:00\",\"17:00\"]],\"\"]"}}]}"#.utf8))
            }
            let words = "Change the time to five"
            let task = Task { await live.finish(transcript: words) }
            await fulfillment(of: [catalog], timeout: 2)
            switch change {
            case .none: break
            case .focus: editor.focused = false
            case .typing: editor.value = editor.value.replacingOccurrences(of: "15:00", with: "16:00")
            case .model: routing.setRoute(.init(account: .openRouter, model: "other"), for: .dropEdit)
            case .provider: routing.setProvider("other", for: .dropEdit)
            case .escape: live.cancel()
            case .smart: routing.setRoute(.init(account: .openRouter, model: "other"), for: .dropSmartCleanup)
            }
            let kept = editor.value
            release.signal()
            await task.value
            await live.finish(transcript: words)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed, "A claimed Edit must not become ordinary Drop")
            let valid = change == .none || change == .smart
            XCTAssertEqual(StubURLProtocol.capturedRequests.compactMap(\.httpMethod),
                           valid ? ["GET", "POST"] : ["GET"], "\(change)")
            XCTAssertEqual(editor.pastes, valid ? 1 : 0, "\(change)")
            XCTAssertEqual(editor.value, valid ? "📌 Meet at 17:00." : kept, "\(change)")
            if !valid && change != .escape {
                XCTAssertEqual(live.interruptedSpeech, words)
                let store = try SQLiteHistoryStore(path: ":memory:")
                let take = DropProcessingRetry(rawText: words, targetApp: nil, targetPID: editor.app.pid, mode: .fast)
                XCTAssertNotNil(context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store)))
                XCTAssertEqual(try store.latestDropEntries(limit: 2).map(\.rawTranscript), [words])
            }
            await engine.waitForPendingRestore()
        }
    }

    func testDelayedFinalNeverPostsIntoAnotherFieldOrOverTypingOrMovedCaret() async throws {
        for change in ["focus", "manual replacement", "caret", "sent"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var pending: CheckedContinuation<String, Never>?
            var requests = 0
            let live = try liveTake(editor, session, engine) { _ in
                requests += 1
                return await withCheckedContinuation { pending = $0 }
            }
            live.stop()
            let finish = Task { await live.finish(transcript: "В пятницу") }
            for _ in 0..<200 where pending == nil { await Task.yield() }
            let answer = try XCTUnwrap(pending)
            switch change {
            case "focus": editor.focused = false
            case "manual replacement": editor.value = editor.value.replacingOccurrences(of: "15:00", with: "16:00")
            case "caret": editor.range.location -= 1
            default:
                editor.value = ""
                editor.range = NSRange(location: 0, length: 0)
            }
            let kept = editor.value
            answer.resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
            await finish.value
            let context = await session.closeRecording()
            XCTAssertTrue(context?.closed == true, change)
            XCTAssertEqual(editor.pastes, 0, change)
            XCTAssertEqual(editor.value, kept, change)
            XCTAssertEqual(requests, 1, change)
            XCTAssertNil(live.appliedSpeech, change)
        }
    }

    func testEscapeDuringFinalInferenceRestoresOnlyTheVerifiedDraftAndRejectsLateAnswer() async throws {
        for changed in [false, true] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var pending: CheckedContinuation<String, Never>?
            var calls = 0
            let live = try liveTake(editor, session, engine) { _ in
                calls += 1
                if calls == 1 { return #"["edit",[["среду","пятницу"]],""]"# }
                return await withCheckedContinuation { pending = $0 }
            }
            let original = editor.value
            live.receive("В пятницу", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            live.stop()
            let finish = Task { await live.finish(transcript: "В пятницу. Лучше в четверг") }
            for _ in 0..<100 where pending == nil { await Task.yield() }
            let answer = try XCTUnwrap(pending)
            if changed { editor.paste(" New") }
            let expected = changed ? editor.value : original
            let restored = await live.cancelAndRestore { true }
            XCTAssertEqual(restored, !changed)
            answer.resume(returning: #"["edit",[["пятницу","четверг"]],""]"#)
            await finish.value
            XCTAssertEqual(editor.value, expected)
            XCTAssertEqual(editor.pastes, changed ? 1 : 2)
            XCTAssertEqual(calls, 2)
            await engine.waitForPendingRestore()
        }
    }

    func testEmptyFinalCanSettleAnExistingRequestButCannotStartOneFromAPartial() async throws {
        for started in [false, true] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var requests = 0
            var pending: CheckedContinuation<String, Never>?
            let live = try liveTake(editor, session, engine) { _ in
                requests += 1
                return await withCheckedContinuation { pending = $0 }
            }
            live.receive("В пятницу", now: 0)
            if started {
                _ = live.sample(level: 0, now: 0.4)
                for _ in 0..<100 where pending == nil { await Task.yield() }
            }
            live.stop()
            pending?.resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
            await live.finish(transcript: "")
            XCTAssertEqual(requests, started ? 1 : 0)
            XCTAssertEqual(editor.pastes, started ? 1 : 0)
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    func testRevisedFinalReviewsTheConfirmedDraftAndRejectsTheStalePreview() async throws {
        for alreadyApplied in [true, false] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var pending: CheckedContinuation<String, Never>?
            var requests = [String]()
            let friday = #"["edit",[["среду","пятницу"]],""]"#
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input.speech)
                if requests.count == 1 {
                    if alreadyApplied { return friday }
                    return await withCheckedContinuation { pending = $0 }
                }
                XCTAssertTrue(input.recordingEnded)
                XCTAssertEqual(input.original, "Встреча в среду в 15:00")
                let day = alreadyApplied ? "пятницу" : "среду"
                XCTAssertTrue(input.previous.contains(day))
                return #"["edit",[["\#(day)","субботу"]],""]"#
            }
            live.receive("В пятницу", now: 0)
            let first = live.sample(level: 0, now: 0.4)
            if alreadyApplied { await first?.value }
            else { for _ in 0..<100 where pending == nil { await Task.yield() } }
            live.stop()
            await live.finish(transcript: "В субботу")
            pending?.resume(returning: friday)
            await first?.value
            XCTAssertEqual(requests, ["В пятницу", "В субботу"])
            XCTAssertEqual(editor.pastes, alreadyApplied ? 2 : 1)
            XCTAssertEqual(editor.value, "📌 Встреча в субботу в 15:00.")
            await engine.waitForPendingRestore()
        }
    }

    func testStopFreezesTheLocalSeparatorBeforeAskingForTheFirstAnswer() async throws {
        for typedLater in [false, true] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            _ = try await longDraft(in: editor, session: session)
            editor.paste("\n")
            var calls = 0
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .fast }, isCurrent: { true }) { input, _, _ in
                calls += 1
                XCTAssertFalse(input.previous.hasSuffix("\n"))
                return .init(action: .edit, text: "Новый", chunk: nil, formatting: .plain)
            }
            live.stop()
            XCTAssertTrue(session.canCancelStoppedEdit)
            if typedLater { editor.paste("Manual") }
            let kept = editor.value
            await live.finish(transcript: "Замени текст")
            XCTAssertEqual(editor.value, typedLater ? kept : "Новый\n")
            XCTAssertEqual(editor.pastes, typedLater ? 0 : 1)
            XCTAssertEqual(calls, typedLater ? 0 : 1)
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    func testLivePunctuationChangesCannotDelayTheFirstRequestUntilStop() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var calls = 0
        let live = try liveTake(editor, session, engine) { input in
            calls += 1
            if input.recordingEnded { return #"["none",[],""]"# }
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        live.receive("В пятницу", now: 0)
        live.receive("в пятницу.", now: 0.16)
        live.receive("В   пятницу", now: 0.32)
        await live.sample(level: 0.02, now: 0.4)?.value
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
        live.receive("В пятницу!", now: 0.5)
        await live.sample(level: 0.02, now: 0.9)?.value
        await live.finish(transcript: "В пятницу.")
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testLiveRetractedWordsFreezeAReadyAnswerAndRestoreItWithoutAnotherCall() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var pending: CheckedContinuation<String, Never>?
        var calls = 0
        let live = try liveTake(editor, session, engine) { input in
            calls += 1
            if input.recordingEnded { return #"["none",[],""]"# }
            if calls == 1 { return await withCheckedContinuation { pending = $0 } }
            throw DropEditRequest.Failure.invalid(.envelope)
        }
        let words = "Перенеси встречу на пятницу"
        live.receive(words, now: 0)
        let first = live.sample(level: 0.02, now: 0.4)
        for _ in 0..<100 where pending == nil { await Task.yield() }
        live.receive("Перенеси встречу", now: 0.6)
        try XCTUnwrap(pending).resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
        await first?.value
        await live.sample(level: 0.02, now: 1.1)?.value
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(calls, 1)
        live.receive(words, now: 1.2)
        await live.sample(level: 0.02, now: 1.6)?.value
        XCTAssertEqual(editor.pastes, 1)
        await live.finish(transcript: words)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testLiveStableSentencePostsWhileTheNextWordsAndAudioKeepChanging() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var requests = [DropEditLive.Input]()
        let live = try liveTake(editor, session, engine) { input in
            requests.append(input)
            return requests.count == 1 ? #"["edit",[["среду","пятницу"]],""]"#
                : #"["edit",[["15:00","18:00"]],""]"#
        }
        _ = live.sample(level: 0.02, now: 0)
        let prefix = "Перенеси на пятницу."
        for (index, word) in ["И", "И на", "И на ше", "И на шесть"].enumerated() {
            let time = Double(index) * 0.15
            live.receive(prefix + " " + word, now: time)
            await live.sample(level: 0.8, now: time)?.value
        }
        XCTAssertEqual(requests.map(\.speech), [prefix])
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
        live.receive(prefix + " И на шесть вечера", now: 0.6)
        XCTAssertNil(live.sample(level: 0.8, now: 0.7))
        await live.finish(transcript: prefix + " И на шесть вечера")
        XCTAssertEqual(requests.map(\.speech), [prefix, prefix + " И на шесть вечера"])
        XCTAssertEqual(requests.last?.previous, "Встреча в пятницу в 15:00")
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 18:00.")
        await engine.waitForPendingRestore()
    }

    func testLiveStableWordsCanSettleAboveAnEarlierNoiseFloor() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var calls = 0
        let live = try liveTake(editor, session, engine) { input in
            calls += 1
            if input.recordingEnded { return #"["none",[],""]"# }
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        _ = live.sample(level: 0.02, now: 0)
        live.receive("На пятницу", now: 0)
        for tick in 1...16 {
            await live.sample(level: 0.20, now: Double(tick) * 0.05)?.value
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(editor.pastes, 1)
        await live.finish(transcript: "На пятницу.")
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testElevenLabsPartialUpdatesTheEditorBeforeCommitAndStop() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let engine = editor.engine()
        var calls = 0
        let live = try liveTake(editor, session, engine) { input in
            calls += 1
            if input.recordingEnded { return #"["none",[],""]"# }
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        let socket = StubWebSocketTransport()
        let adapter = ElevenLabsBYOKAdapter(model: "scribe_v2_realtime") { _, _ in socket }
        let audio = DirectProviderStreamingSessionTests.FakeAudio()
        let stream = DirectProviderStreamingSession(audioEngine: audio, adapter: adapter, language: nil, terms: [],
                                                    stopWatchdog: .seconds(2), resilient: false)
        stream.onTranscriptUpdate = { text in
            live.receive(text, now: ProcessInfo.processInfo.systemUptime)
        }
        live.monitorMicrophone(onVerified: {}, level: { 0.02 })
        let running = Task { await stream.run() }
        for index in 0..<8 where editor.pastes == 0 {
            let words = index.isMultiple(of: 2) ? "На пятницу" : "На пятницу."
            socket.deliverText(#"{"message_type":"partial_transcript","text":"\#(words)"}"#)
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.")
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertFalse(audio.didFinish)
        XCTAssertTrue(socket.sent.isEmpty)
        live.stop()
        await stream.stop()
        for _ in 0..<100 where socket.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        socket.deliverText(#"{"message_type":"committed_transcript","text":"На пятницу."}"#)
        let result = await running.value
        guard case .transcript(let final) = result else { return XCTFail("Missing final") }
        await live.finish(transcript: final)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testEscapeCancelsStoppedHoldWhileTheVerifiedFieldWithholdsSelection() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        var requests = 0
        let live = try liveTake(editor, session, editor.remoteEngine()) { _ in
            requests += 1
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        let original = editor.value
        XCTAssertEqual(context.target.check(), .ready)
        editor.readable = false
        XCTAssertEqual(context.target.check(), .unreadable)
        XCTAssertFalse(context.target.matches())
        let interactions = AppState()
        let tap = FakeEscapeCloseTap()
        let escape = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { true })
        defer { escape.stopEdit(in: interactions) }
        var cancellations = 0
        for _ in 0..<2 {
            live.stop()
            if session.canCancelStoppedEdit {
                try escape.startEdit(in: interactions) {
                    cancellations += 1
                    escape.stopEdit(in: interactions)
                    live.cancel()
                }
            }
        }
        XCTAssertEqual(tap.installs, 1)
        XCTAssertFalse(interactions.canCloseAnswerWithEscape)
        var checking = false
        editor.onMissingSelection = { checking = true }
        let final = Task { await live.finish(transcript: "В пятницу") }
        await assertEventually("Missing final field check") { checking }
        XCTAssertTrue(tap.send(.keyDown))
        await assertEventually("Edit did not receive Escape") { cancellations == 1 }
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertTrue(tap.send(.keyUp))
        editor.readable = true
        await final.value
        await live.finish(transcript: "В пятницу")
        XCTAssertEqual(cancellations, 1)
        XCTAssertTrue(interactions.canCloseAnswerWithEscape)
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(editor.pastes, 0)
        XCTAssertEqual(editor.value, original)
    }

    func testMissingSelectionCannotGiveEscapeToAnUnverifiedOrChangedDraft() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let first = try editor.drop("One")
        session.markStopped()
        XCTAssertFalse(session.canCancelStoppedEdit)
        session.offer(first) { self.repeatRoute }
        await assertEventually("Missing offer") { session.offersEdit }
        session.begin(recipient: editor.app, at: .now)
        editor.readable = false
        session.markStopped()
        let shortTake = await session.claim()
        XCTAssertNotNil(shortTake)
        XCTAssertFalse(session.canCancelStoppedEdit)

        editor.readable = true
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let verified = await session.claim()
        XCTAssertNotNil(verified)
        editor.readable = false
        session.markStopped()
        XCTAssertTrue(session.canCancelStoppedEdit)
        editor.focused = nil
        XCTAssertFalse(session.canCancelStoppedEdit)
        editor.focused = false
        XCTAssertFalse(session.canCancelStoppedEdit)
        editor.focused = true
        editor.value = "📌 Two."
        XCTAssertFalse(session.canCancelStoppedEdit)
        editor.value = "📌 One."
        editor.readable = true
        editor.range.location -= 1
        XCTAssertFalse(session.canCancelStoppedEdit)
        editor.range.location += 1
        _ = await session.closeRecording()
        XCTAssertFalse(session.canCancelStoppedEdit)
    }

    func testUnsentRepeatSurvivesTemporaryFieldReadFailureUntilRecoveryOrStop() async throws {
        for whileRecording in [true, false] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            let previous = String(repeating: "A", count: 162)
            let words = String(repeating: "B", count: 87)
            let first = try editor.drop(previous)
            session.offer(first) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now.advanced(by: .milliseconds(798)))
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            let engine = editor.engine()
            var requests = [String]()
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .fast }, isCurrent: { true }) { input, _, mode in
                requests.append(input.speech)
                if whileRecording && input.recordingEnded {
                    XCTAssertEqual(input.original, previous)
                    XCTAssertEqual(input.previous, previous + " " + words)
                    return .init(action: .noChange, text: input.previous, chunk: nil, formatting: .plain)
                }
                XCTAssertEqual(input.previous, previous)
                let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                              outputLanguage: nil, formatting: .plain, live: true)
                return try await request.decode(#"["append",[],""]"#, fillerTerms: [])
            }
            live.receive(words, now: 7)
            editor.readable = false
            await live.sample(level: 0, now: 7.5)?.value
            XCTAssertTrue(requests.isEmpty)
            XCTAssertEqual(editor.pastes, 0)
            editor.readable = true
            if whileRecording {
                await live.sample(level: 0, now: 8.5)?.value
                XCTAssertEqual(editor.pastes, 1)
            }
            live.stop()
            await live.finish(transcript: words)
            await live.finish(transcript: words)
            let closed = await session.closeRecording()
            XCTAssertTrue(closed === context)
            XCTAssertEqual(context.lastLiveAction, .append)
            XCTAssertEqual(requests, whileRecording ? [words, words] : [words])
            XCTAssertEqual(editor.pastes, 1)
            XCTAssertEqual(editor.value, previous + " " + words)
            await engine.waitForPendingRestore()
        }
    }

    func testUnsentRepeatCannotFollowAnotherFieldOrTypingAndHonorsCancellation() async throws {
        for change in ["focus", "manual replacement", "caret", "sent", "cancel", "escape", "empty final"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let live = try liveTake(editor, session, editor.engine()) { _ in
                XCTFail("No authorized request for \(change)")
                throw DropEditRequest.Failure.invalid(.envelope)
            }
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            let words = "Перенеси встречу на пятницу"
            live.receive(words, now: 0)
            editor.readable = false
            await live.sample(level: 0, now: 0.4)?.value
            switch change {
            case "focus": editor.focused = false
            case "manual replacement": editor.value = editor.value.replacingOccurrences(of: "15:00", with: "16:00")
            case "caret": editor.range.location -= 1
            case "sent": editor.value = ""; editor.range = NSRange(location: 0, length: 0)
            case "cancel": live.cancel()
            case "escape":
                live.stop()
                let restored = await live.cancelAndRestore { true }
                XCTAssertTrue(restored)
            default: break
            }
            editor.readable = true
            let kept = editor.value
            live.stop()
            await live.finish(transcript: change == "empty final" ? "" : words)
            XCTAssertEqual(editor.value, kept, change)
            XCTAssertFalse(context.isNewDraft, change)
            XCTAssertNil(context.lastLiveAction, change)
            XCTAssertEqual(editor.pastes, 0, change)
        }
    }

    func testRecoveryAtStopDistinguishesUnsentWordsFromAnAlreadyReceivedAnswer() async throws {
        for blockedAt in ["before request", "after response", "cached response"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            var requests = 0
            var firstCheck = true
            var pending: CheckedContinuation<String, Never>?
            let live = try liveTake(editor, session, engine) { input in
                if blockedAt == "before request", firstCheck {
                    firstCheck = false
                    throw DropEditLive.FieldUnavailable(check: .unreadable)
                }
                requests += 1
                if input.recordingEnded, requests > 1 { return #"["none",[],""]"# }
                if requests == 1, blockedAt == "cached response" {
                    return await withCheckedContinuation { pending = $0 }
                }
                if blockedAt == "after response" { editor.readable = false }
                return #"["edit",[["среду","пятницу"]],""]"#
            }
            live.receive("В пятницу", now: 0)
            let first = live.sample(level: 0.02, now: 0.4)
            if blockedAt == "cached response" {
                for _ in 0..<100 where pending == nil { await Task.yield() }
                XCTAssertNil(live.sample(level: 0.8, now: 0.6))
                try XCTUnwrap(pending).resume(returning: #"["edit",[["среду","пятницу"]],""]"#)
            }
            await first?.value
            if blockedAt == "cached response" {
                editor.readable = false
                await live.sample(level: 0.02, now: 1.2)?.value
            }
            XCTAssertEqual(editor.pastes, 0)
            XCTAssertEqual(requests, blockedAt == "before request" ? 0 : 1)
            editor.readable = true
            live.stop()
            await live.finish(transcript: "В пятницу.")
            await live.finish(transcript: "В пятницу.")
            XCTAssertEqual(requests, blockedAt == "before request" ? 1 : 2, blockedAt)
            XCTAssertEqual(editor.pastes, 1, blockedAt)
            XCTAssertEqual(editor.value, "📌 Встреча в пятницу в 15:00.", blockedAt)
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    func testSecondCommandFailureOrWaitSavesOnlyRemainderAfterChangeOrAcknowledgement() async throws {
        for acknowledged in [false, true] {
            for wait in [false, true] {
                for finalOnly in [false, true] {
                    let editor = Editor()
                    let engine = editor.engine()
                    let session = DropEditSession(enabled: { true })
                    defer { session.reset() }
                    var requests = [DropEditLive.Input]()
                    let first = acknowledged ? "Оставь как есть." : "В четверг."
                    let rest = "Нет, в пятницу."
                    let raw = first + " " + rest
                    let live = try liveTake(editor, session, engine) { input in
                        requests.append(input)
                        if requests.count == 1 {
                            return acknowledged ? #"["none",[],""]"# : #"["edit",[["среду","четверг"]],""]"#
                        }
                        if wait { return #"["wait",[],""]"# }
                        throw URLError(.timedOut)
                    }
                    live.receive(first, now: 0)
                    await live.sample(level: 0, now: 0.4)?.value
                    if !finalOnly {
                        live.receive(raw, now: 1)
                        await live.sample(level: 0, now: 1.4)?.value
                    }
                    await live.finish(transcript: raw)
                    await live.finish(transcript: raw)
                    let closed = await session.closeRecording()
                    let context = try XCTUnwrap(closed)
                    let store = try SQLiteHistoryStore(path: ":memory:")
                    let recorder = DropHistoryRecorder(store: store)
                    let take = DropProcessingRetry(rawText: raw, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
                    let unsaved = try XCTUnwrap(context.interruptedNotice(for: take, recorder: nil))
                    XCTAssertNil(unsaved.dropHistoryID)
                    XCTAssertFalse(unsaved.body.contains("History"))
                    let saved = try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder))
                    XCTAssertEqual(context.interruptedNotice(for: take, recorder: recorder)?.dropHistoryID, saved.dropHistoryID)
                    let rows = try store.latestDropEntries(limit: 4)
                    XCTAssertEqual(saved.dropHistoryID, rows.first?.id)
                    let newer = try store.insertDropEntry(createdAt: .now, rawTranscript: "other",
                                                          formattedText: "other", targetApp: nil)
                    let cards = HistoryStripFeed(store: store).dropCards(startingWith: saved.dropHistoryID)
                    guard case .drop(let row) = cards.first else { return XCTFail("Missing History card") }
                    XCTAssertNotEqual(row.id, newer)
                    XCTAssertEqual(row.formattedText, rest)
                    XCTAssertFalse((saved.title + saved.body).contains(rest))
                    XCTAssertEqual(rows.map(\.rawTranscript), acknowledged ? [rest] : [rest, raw])
                    XCTAssertEqual(rows.map(\.formattedText), acknowledged ? [rest] : [rest, "Встреча в четверг в 15:00"])
                    XCTAssertFalse(session.finishLive(context))
                    XCTAssertEqual(session.finishLive(context, savedInterruption: true), wait)
                    if wait {
                        session.begin(recipient: editor.app, at: .now)
                        let next = await session.claim()
                        XCTAssertEqual(next?.priorAttempts, [raw])
                        XCTAssertEqual(next?.liveSpeech, "")
                    }
                    XCTAssertEqual(requests.map(\.speech), finalOnly ? [first, raw] : [first, rest, raw])
                    XCTAssertEqual(requests.map(\.recordingEnded), finalOnly ? [false, true] : [false, false, true])
                    XCTAssertEqual(editor.pastes, acknowledged ? 0 : 1)
                    await engine.waitForPendingRestore()
                }
            }
        }
    }

    func testEditBatchAppliesOnlyNewWordsBeforeClosingAndNeverRebasesOnAmbiguity() async throws {
        let pcm = Data(repeating: 42, count: 32_000)
        for result in [StreamingSessionResult.degraded, .failed(.watchdogTimeout)] {
            XCTAssertTrue(DropEditRecovery.needed(for: result, stopped: true, hasAudio: true, resilient: true))
            for scenario in ["first", "next", "revised", "unchanged", "focus", "failed", "ack"] {
                let editor = Editor()
                let engine = editor.engine()
                let session = DropEditSession(enabled: { true })
                defer { session.reset() }
                let first = "В четверг."
                let rest = "В пятницу."
                let raw = scenario == "first" ? rest : scenario == "revised" ? "На субботу. " + rest
                    : scenario == "unchanged" ? first : first + " " + rest
                var calls = [String]()
                let live = try liveTake(editor, session, engine) { input in
                    calls.append(input.speech)
                    if input.recordingEnded && scenario == "unchanged" { return #"["none",[],""]"# }
                    if input.speech == first {
                        return scenario == "ack" ? #"["none",[],""]"# : #"["edit",[["среду","четверг"]],""]"#
                    }
                    if scenario == "failed" { throw URLError(.timedOut) }
                    let previous = scenario == "first" || scenario == "ack" ? "среду" : "четверг"
                    return #"["edit",[["\#(previous)","пятницу"]],""]"#
                }
                if scenario != "first" {
                    live.receive(first, now: 0)
                    await live.sample(level: 0, now: 0.4)?.value
                    if scenario == "failed" {
                        live.receive(raw, now: 1)
                        await live.sample(level: 0, now: 1.4)?.value
                    }
                }
                live.stop()
                let claimed = await session.claimRecordedEdit()
                let context = try XCTUnwrap(claimed)
                var batches = 0
                let outcome = await DropEditRecovery.resolve(
                    result: result, pcm: pcm, partial: "clipped", session: session, context: context,
                    live: live, account: .soniox, available: true, isCurrent: { true },
                    noteFailure: { _ in XCTFail("Unexpected batch failure") }
                ) { audio in
                    XCTAssertFalse(context.closed)
                    XCTAssertEqual(audio, pcm)
                    batches += 1
                    if scenario == "focus" { editor.focused = false }
                    return raw
                }
                guard case .finished(let full) = outcome else { return XCTFail("Expected full batch") }
                XCTAssertEqual(full, raw)
                XCTAssertTrue(context.closed)
                XCTAssertEqual(batches, 1)
                let missing = ["revised", "focus", "failed"].contains(scenario)
                let noSecond = ["revised", "focus"].contains(scenario)
                let take = DropProcessingRetry(rawText: full, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
                let store = try SQLiteHistoryStore(path: ":memory:")
                let notice = context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store))
                XCTAssertEqual(notice != nil, missing, scenario)
                if missing {
                    let rows = try store.latestDropEntries(limit: 3)
                    XCTAssertEqual(notice?.dropHistoryID, rows.first?.id)
                    XCTAssertEqual(rows.map(\.rawTranscript), scenario == "revised" ? [raw] : [rest, raw])
                }
                let expected = scenario == "first" ? [raw] : noSecond ? [first]
                    : scenario == "failed" ? [first, rest, raw] : [first, raw]
                XCTAssertEqual(calls, expected, scenario)
                XCTAssertEqual(editor.pastes, scenario == "next" ? 2 : 1)
                XCTAssertTrue(editor.value.contains(missing || scenario == "unchanged" ? "четверг" : "пятницу"), scenario)
                await engine.waitForPendingRestore()
            }
        }
    }

    func testEditRetryKeepsExactAudioAndCanOnlySaveRecoveredWordsToHistory() async throws {
        let pcm = Data(repeating: 42, count: 32_000)
        // A successful nonempty batch supersedes the preview. If the provider
        // reports silence after several attempts, keep the original words.
        let scenarios: [(StreamingSessionResult, String?)] = [
            (.failed(.localModelPreparing), nil), (.degraded, nil), (.failed(.watchdogTimeout), nil),
            (.degraded, ""), (.degraded, " \n ")
        ]
        for applied in [false, true] {
            for (result, emptyBatch) in scenarios {
                let editor = Editor()
                let engine = editor.engine()
                let session = DropEditSession(enabled: { true })
                defer { session.reset() }
                var calls = [String]()
                let live = try liveTake(editor, session, engine) { input in
                    calls.append(input.speech)
                    return #"["edit",[["среду","четверг"]],""]"#
                }
                let first = "В четверг."
                let rest = "В пятницу."
                if applied {
                    live.receive(first, now: 0)
                    await live.sample(level: 0, now: 0.4)?.value
                }
                let expected = applied ? first + " " + rest : rest
                let preview = emptyBatch == nil ? "В субботу." : expected
                live.receive(preview, now: 1)
                live.stop()
                let claimed = await session.claimRecordedEdit()
                let context = try XCTUnwrap(claimed)
                var batches = 0
                var failures = 0
                let initial = await DropEditRecovery.resolve(
                    result: result, pcm: pcm, partial: preview, session: session, context: context,
                    live: live, account: .thisMac, available: true, isCurrent: { true },
                    noteFailure: { _ in failures += 1 }
                ) { _ in batches += 1; throw AppDelegate.BatchRecoveryTimeout() }
                guard case .retry(let retained, _) = initial else { return XCTFail("Expected retained PCM") }
                XCTAssertTrue(context.closed)
                XCTAssertEqual(retained, pcm)
                XCTAssertEqual(batches, result == .failed(.localModelPreparing) ? 0 : 1)
                XCTAssertEqual(failures, 1)
                session.reset()
                editor.paste(" Typed")
                let before = editor.value
                let pending = await DropEditRecovery.resolve(
                    result: .degraded, pcm: retained, partial: "", session: session, context: context,
                    live: nil, account: .thisMac, available: false, isCurrent: { true },
                    noteFailure: { _ in failures += 1 }
                ) { _ in XCTFail("Unavailable"); return "" }
                guard case .retry(let retried, _) = pending else { return XCTFail("Lost Retry") }
                let delivered = await DropEditRecovery.resolve(
                    result: .degraded, pcm: retried, partial: "", session: session, context: context,
                    live: nil, account: .thisMac, available: true, isCurrent: { true },
                    noteFailure: { _ in XCTFail("Unexpected batch failure") }
                ) { audio in
                    XCTAssertEqual(audio, pcm)
                    return emptyBatch ?? expected
                }
                guard case .finished(let raw) = delivered else { return XCTFail("Expected recovered text") }
                XCTAssertEqual(raw, expected)
                let store = try SQLiteHistoryStore(path: ":memory:")
                let take = DropProcessingRetry(rawText: raw, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
                XCTAssertNil(context.interruptedNotice(for: take, recorder: nil)?.dropHistoryID)
                let recorder = DropHistoryRecorder(store: store)
                let notice = try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder))
                XCTAssertEqual(context.interruptedNotice(for: take, recorder: recorder)?.dropHistoryID, notice.dropHistoryID)
                let rows = try store.latestDropEntries(limit: 3)
                XCTAssertEqual(rows.map(\.rawTranscript), applied ? [rest, expected] : [rest])
                XCTAssertEqual(rows.first?.formattedText, rest)
                XCTAssertEqual(notice.dropHistoryID, rows.first?.id)
                XCTAssertEqual(rows.count, applied ? 2 : 1)
                XCTAssertEqual(editor.value, before)
                XCTAssertEqual(calls, applied ? [first] : [])
                XCTAssertEqual(editor.pastes, applied ? 1 : 0)
                await engine.waitForPendingRestore()
            }
        }
    }

    func testNewTakeSupersedesEmptyEditAudioRetryWithoutSavingOldPreview() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let live = try liveTake(editor, session, editor.engine()) { _ in XCTFail("Unexpected edit"); return "" }
        let preview = "В пятницу."
        live.receive(preview, now: 0)
        live.stop()
        let claimed = await session.claimRecordedEdit()
        let context = try XCTUnwrap(claimed)
        let initial = await DropEditRecovery.resolve(
            result: .degraded, pcm: Data([1]), partial: preview, session: session, context: context,
            live: live, account: .thisMac, available: true, isCurrent: { true }, noteFailure: { _ in }
        ) { _ in throw AppDelegate.BatchRecoveryTimeout() }
        guard case .retry(let audio, _) = initial else { return XCTFail("Expected audio Retry") }
        session.reset()
        let owner = DropTake()
        owner.pendingRetry = .editAudio(audio, app: "Test", context: context)
        XCTAssertEqual(owner.pauseForSleep(phase: .deliveryFailed), .deliveryFailed)
        guard case .editAudio(let pcm, _, let closed) = owner.pendingRetry else { return XCTFail("Missing Retry") }
        let generation = owner.generation
        let outcome = await DropEditRecovery.resolve(
            result: .degraded, pcm: pcm, partial: "", session: session, context: closed,
            live: nil, account: .thisMac, available: true, isCurrent: { owner.generation == generation },
            noteFailure: { _ in XCTFail("Stale failure") }
        ) { _ in
            owner.begin(mode: .fast, route: nil)
            owner.pendingRetry = .audio(Data([2]), app: "New", pid: 2)
            return ""
        }
        owner.finishRetry(generation: generation, phase: .idle)
        XCTAssertNil(outcome)
        XCTAssertNil(closed.historyID)
        XCTAssertEqual(editor.pastes, 0)
        guard case .audio(let newer, _, _) = owner.pendingRetry else { return XCTFail("Lost new take") }
        XCTAssertEqual(newer, Data([2]))
    }

    func testMissingEditAudioAndUnconfirmedWriteNeverReplayOrReportACompletedEdit() async throws {
        for posted in [false, true] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var calls = 0
            let live = try liveTake(editor, session, engine) { _ in
                calls += 1
                return #"["edit",[["среду","четверг"]],""]"#
            }
            if posted {
                editor.onCommandDown = { editor.clipboard = "Other" }
                live.receive("В четверг.", now: 0)
                await live.sample(level: 0, now: 0.4)?.value
            }
            live.stop()
            let claimed = await session.claimRecordedEdit()
            let context = try XCTUnwrap(claimed)
            let result = await DropEditRecovery.resolve(
                result: .failed(.watchdogTimeout), pcm: posted ? Data([1]) : Data(), partial: "",
                session: session, context: context, live: live, account: .soniox, available: true,
                isCurrent: { true }, noteFailure: { _ in XCTFail("No batch attempt expected") }
            ) { _ in XCTFail("Unexpected transcription"); return "" }
            if posted {
                guard case .finished = result else { return XCTFail("Expected inspection") }
                XCTAssertTrue(context.mayHavePosted)
                XCTAssertNotNil(context.liveUnconfirmed)
            } else {
                guard case .unavailable = result else { return XCTFail("Expected a warning") }
                XCTAssertFalse(DropEditRecovery.unavailableNotice().canActivate)
            }
            XCTAssertTrue(context.closed)
            XCTAssertEqual(calls, posted ? 1 : 0)
            XCTAssertEqual(editor.pastes, posted ? 1 : 0)
            await engine.waitForPendingRestore()
        }
    }

    func testCancelledOrSupersededRecoveryDoesNotStartAnEditOrArmRetry() async throws {
        XCTAssertFalse(DropEditRecovery.needed(for: .cancelled, stopped: true, hasAudio: true, resilient: true))
        XCTAssertFalse(DropEditRecovery.needed(for: .failed(.watchdogTimeout), stopped: true, hasAudio: true, resilient: false))
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let editor = Editor()
        let live = try liveTake(editor, session, editor.engine()) { _ in XCTFail("Stale edit"); return "" }
        live.stop()
        let claimed = await session.claimRecordedEdit()
        let context = try XCTUnwrap(claimed)
        var current = true
        let result = await DropEditRecovery.resolve(
            result: .degraded, pcm: Data([1, 2]), partial: "stale", session: session, context: context,
            live: live, account: .soniox, available: true, isCurrent: { current },
            noteFailure: { _ in XCTFail("Stale failure") }
        ) { _ in
            current = false
            live.cancel()
            session.reset()
            return "В пятницу."
        }
        XCTAssertNil(result)
        XCTAssertEqual(editor.pastes, 0)
    }
}

extension DropEditTests {
    func testEditRecoveryPresentation() async throws {
        let message = DropEditRecovery.historyFailureMessage
        XCTAssertLessThan(IslandDeliveryFailureView.faceWidth(message: message), IslandFrameLayout.agentWingDeliveryFailedWidth)
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var notices = [LocalNotificationEvent]()
        for scenario in ["ack", "applied", "ambiguous"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let live = try liveTake(editor, session, engine) { _ in
                scenario == "ack" ? #"["none",[],""]"# : #"["edit",[["среду","четверг"]],""]"#
            }
            live.receive("В четверг.", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            live.stop()
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            let raw = scenario == "ambiguous" ? "Другой день." : "В четверг. В пятницу."
            context.markInterrupted(raw)
            let take = DropProcessingRetry(rawText: raw, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
            let recorder = DropHistoryRecorder(store: try SQLiteHistoryStore(path: ":memory:"))
            notices.append(try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder)))
            await engine.waitForPendingRestore()
        }
        notices.append(DropEditRecovery.partialNotice(historyID: 1, added: 11, remaining: 13))
        notices.append(DropEditRecovery.unavailableNotice())
        for side in [IslandPosition.right, .left, .top, .bottom] {
            for hovered in [false, true] {
                let preview = VStack(spacing: 20) {
                    ForEach(notices.indices, id: \.self) { i in
                        IslandNotificationPill(event: notices[i], deadline: .now, duration: 8, side: side)
                            .content(progress: 0.7, hovered: hovered)
                    }
                    IslandDeliveryFailureView(message: message, height: 36, onRetry: {}, onDismiss: {})
                        .background { EdgePanelSurface(capsule: true) }
                }
                .environment(\.islandEdgeStyle, true)
                .frame(width: 356, height: 296)
                .background(Color(white: 0.21))
                let name = "edge-\(side.rawValue)" + (hovered ? "-hover" : "")
                try FeaturesFixture.render(preview, size: CGSize(width: 356, height: 296), dark: true,
                                           to: directory.appendingPathComponent(name + ".png"), settle: 0.06)
            }
        }
    }
}

extension DropEditTests {
    func testFinalReviewAfterTwoWaitsUsesTheCompleteCommandExactlyOnce() async throws {
        for late in [true, false] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var requests = [DropEditLive.Input]()
            var waiting: CheckedContinuation<Void, Never>?
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input)
                if input.recordingEnded { return #"["edit",[["среду","пятницу"]],""]"# }
                if late && requests.count == 2 { await withCheckedContinuation { waiting = $0 } }
                return #"["wait",[],""]"#
            }
            live.receive("Перенеси на", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            let final = "Перенеси на пятницу"
            live.receive(final, now: 1)
            let second = live.sample(level: 0, now: 1.4)
            if late {
                for _ in 0..<200 where waiting == nil { await Task.yield() }
                XCTAssertNotNil(waiting)
            } else { await second?.value }
            live.stop()
            let finish = Task { await live.finish(transcript: final) }
            await Task.yield()
            waiting?.resume()
            await finish.value
            await live.finish(transcript: final)
            let closed = await session.closeRecording()
            XCTAssertEqual(requests.map(\.recordingEnded), [false, false, true])
            XCTAssertEqual(requests.last?.speech, final)
            XCTAssertNil(requests.last?.precedingCommand)
            XCTAssertEqual(requests.last?.original, requests.last?.previous)
            XCTAssertEqual(closed?.verifiedResult?.text, "Встреча в пятницу в 15:00")
            XCTAssertEqual(editor.pastes, 1)
            await engine.waitForPendingRestore()
        }
    }

    func testFinalReviewCompletesOnlyTheMissingEditOrHonorsSpokenReversal() async throws {
        for scenario in ["complete", "reverse", "done", "unavailable"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = "На пятницу и на шесть."
            let final = scenario == "reverse" ? first + " Отмени, верни как было." : first
            var requests = [DropEditLive.Input]()
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input)
                if !input.recordingEnded { return #"["edit",[["среду","пятницу"]],""]"# }
                XCTAssertEqual(input.original, "Встреча в среду в 15:00")
                XCTAssertEqual(input.previous, "Встреча в пятницу в 15:00")
                XCTAssertEqual(input.speech, final)
                XCTAssertEqual(input.precedingCommand, first)
                switch scenario {
                case "complete": return #"["edit",[["15:00","18:00"]],""]"#
                case "reverse": return #"["edit",[["пятницу","среду"]],""]"#
                case "unavailable": throw OpenRouterLLMError.notConfigured
                default: return #"["none",[],""]"#
                }
            }
            live.receive(first, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            let before = editor.value
            let beforeCopies = editor.changeCount
            await live.finish(transcript: final)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            await live.finish(transcript: "Ещё раз")
            XCTAssertEqual(requests.map(\.recordingEnded), [false, true])
            let changed = scenario == "complete" || scenario == "reverse"
            XCTAssertEqual(editor.pastes, changed ? 2 : 1)
            XCTAssertEqual(editor.value, scenario == "complete" ? "📌 Встреча в пятницу в 18:00."
                           : scenario == "reverse" ? "📌 Встреча в среду в 15:00." : before)
            if !changed { XCTAssertEqual(editor.changeCount, beforeCopies) }
            let store = try SQLiteHistoryStore(path: ":memory:")
            let take = DropProcessingRetry(rawText: final, targetApp: nil, targetPID: editor.app.pid, mode: .fast)
            let notice = context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store))
            XCTAssertEqual(notice != nil, scenario == "unavailable")
            if scenario == "unavailable" {
                let rows = try store.latestDropEntries(limit: 2)
                XCTAssertEqual(rows.map(\.rawTranscript), [final])
                XCTAssertEqual(rows.map(\.formattedText), ["Встреча в пятницу в 15:00"])
                XCTAssertEqual(rows.first?.id, notice?.dropHistoryID)
            }
            await engine.waitForPendingRestore()
        }
    }

    func testFinalReviewCannotReplayAnAppendAndCanAddOnlyNewWords() async throws {
        for suffix in ["", " Следующая фраза."] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = "Пришлю макет."
            let final = first + suffix
            var requests = [DropEditLive.Input]()
            let live = try liveTake(editor, session, engine) { input in
                requests.append(input)
                return #"["append",[],""]"#
            }
            live.receive(first, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            let before = editor.value
            await live.finish(transcript: final)
            await live.finish(transcript: final)
            XCTAssertEqual(requests.map(\.recordingEnded), [false, true])
            XCTAssertEqual(requests.last?.previous, "Встреча в среду в 15:00 " + first)
            XCTAssertEqual(requests.last?.speech, final)
            XCTAssertEqual(editor.pastes, suffix.isEmpty ? 1 : 2)
            XCTAssertEqual(editor.value, suffix.isEmpty ? before : "📌 Встреча в среду в 15:00 " + final + ".")
            await engine.waitForPendingRestore()
        }
    }

    func testFinalReviewAfterTypedBoundaryIncludesOnlyTheDictatedSuffix() async throws {
        let editor = Editor()
        editor.value = "NEIGHBOUR "
        editor.range = NSRange(location: editor.value.utf16.count, length: 0)
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("EARLIER")
        session.offer(first) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        editor.paste("\n")
        let ready = await session.prepare(context)
        XCTAssertEqual(ready, .ready)
        var reviews = 0
        let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                mode: { .fast }, isCurrent: { true }) { input, _, mode in
            let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                          outputLanguage: nil, formatting: .plain, live: true,
                                          recordingEnded: input.recordingEnded,
                                          precedingCommand: input.precedingCommand, original: input.original)
            if input.recordingEnded {
                reviews += 1
                XCTAssertEqual(input.original, "Макет.")
                XCTAssertEqual(input.previous, "Чертёж.")
                let messages = try request.messages(targetApp: nil, language: nil)
                let data = try XCTUnwrap(messages.last?.content)
                for excluded in ["NEIGHBOUR", "EARLIER", #"\n"#] {
                    XCTAssertFalse(data.contains(excluded))
                }
                return try await request.decode(#"["none",[],""]"#, fillerTerms: [])
            }
            let reply = input.precedingCommand == nil ? #"["append",[],""]"# : #"["edit",[["Макет","Чертёж"]],""]"#
            return try await request.decode(reply, fillerTerms: [])
        }
        live.receive("Макет.", now: 0)
        await live.sample(level: 0, now: 0.4)?.value
        let final = "Макет. Замени макет на чертёж."
        live.receive(final, now: 1)
        await live.sample(level: 0, now: 1.4)?.value
        await live.finish(transcript: final)
        XCTAssertEqual(reviews, 1)
        XCTAssertEqual(editor.pastes, 2)
        XCTAssertEqual(editor.value, "NEIGHBOUR EARLIER\nЧертёж.")
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testFinalSmartAppendAfterCombinedEditPreservesIntentionalRepeatsOrJustTheUncertainRemainder() async throws {
        for scenario in ["replay", "new", "literal", "asked", "one word"] {
            let editor = Editor()
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let draft = try editor.drop("Now Monday.")
            session.offer(draft) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            let first = "Move to Friday and add Then pack."
            let current = "Now Friday. Then pack."
            let rest: String
            let answer: String
            let expected: String
            switch scenario {
            case "replay":
                rest = "Next steps."
                answer = #"["append",[],"Then pack! Next steps."]"#
                expected = current
            case "literal":
                rest = "Then pack. Next steps."
                answer = #"["append",[],"Then pack. Next steps!"]"#
                expected = current + " Then pack. Next steps!"
            case "asked":
                rest = "Repeat the last sentence."
                answer = #"["edit",[["Then pack.","Then pack. Then pack."]],""]"#
                expected = current + " Then pack."
            case "one word":
                rest = "Please pack the bags."
                answer = #"["append",[],"Pack the bags."]"#
                expected = current + " Pack the bags."
            default:
                rest = "Next steps."
                answer = #"["append",[],"Next steps."]"#
                expected = current + " " + rest
            }
            let full = first + " " + rest
            var calls = [Bool]()
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .smart }, isCurrent: { true }) { input, _, mode in
                calls.append(input.recordingEnded)
                let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                              outputLanguage: nil, formatting: .plain, live: true,
                                              recordingEnded: input.recordingEnded,
                                              precedingCommand: input.precedingCommand, original: input.original)
                let reply = input.recordingEnded ? answer : #"["both",[["Monday","Friday"]],"Then pack."]"#
                return try await request.decode(reply, fillerTerms: [])
            }
            live.receive(first, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            XCTAssertEqual(editor.value, current)
            let count = editor.changeCount
            await live.finish(transcript: full)
            await live.finish(transcript: full)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            XCTAssertEqual(calls, [false, true], scenario)
            XCTAssertEqual(editor.value, expected, scenario)
            XCTAssertEqual(editor.pastes, scenario == "replay" ? 1 : 2, scenario)
            let take = DropProcessingRetry(rawText: full, targetApp: nil, targetPID: editor.app.pid, mode: .smart)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let notice = context.interruptedNotice(for: take, recorder: DropHistoryRecorder(store: store))
            if scenario == "replay" {
                XCTAssertEqual(editor.changeCount, count)
                let rows = try store.latestDropEntries(limit: 3)
                XCTAssertEqual(rows.map(\.rawTranscript), [rest, full])
                XCTAssertEqual(rows.map(\.formattedText), [rest, current])
                XCTAssertEqual(notice?.dropHistoryID, rows.first?.id)
            } else {
                XCTAssertNil(notice, scenario)
            }
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    /// Start a separate recording on the last offer. Only the fake provider
    /// knows the answer. The session must supply the earlier speech itself.
    private func recordAttempt(_ words: String, in editor: Editor, session: DropEditSession,
                               engine: AutoPasteEngine, expecting prior: [String],
                               reply: String?, separator: String? = nil) async throws -> DropEditSession.Context {
        session.begin(recipient: editor.app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        if let separator {
            editor.paste(separator)
            let ready = await session.prepare(context)
            XCTAssertEqual(ready, .ready)
        }
        var calls = 0
        let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                mode: { .fast }, isCurrent: { true }) { input, current, mode in
            calls += 1
            XCTAssertTrue(current === context)
            XCTAssertEqual(current.priorAttempts, prior)
            XCTAssertEqual(input.speech, words)
            XCTAssertNil(input.precedingCommand)
            XCTAssertTrue(input.recordingEnded)
            guard let reply else { throw URLError(.timedOut) }
            let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                          outputLanguage: nil, formatting: .plain, live: true,
                                          recordingEnded: true, original: input.original,
                                          priorAttempts: current.priorAttempts)
            return try await request.decode(reply, fillerTerms: [])
        }
        await live.finish(transcript: words)
        await live.finish(transcript: words)
        XCTAssertEqual(calls, 1)
        let closed = await session.closeRecording()
        XCTAssertTrue(closed === context)
        return context
    }

    func testSeparateAttemptsKeepTheSpokenAppendAndCorrectionOnlyOnTheirDraft() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("Install Moon Kit")
        session.offer(first) { self.repeatRoute }
        let appended = try await recordAttempt("Mung kit", in: editor, session: session, engine: engine,
                                               expecting: [], reply: #"["append",[],""]"#)
        XCTAssertTrue(session.finishLive(appended))
        XCTAssertEqual(editor.value, "📌 Install Moon Kit Mung kit.")
        let fixed = try await recordAttempt("Moon as in lunar", in: editor, session: session, engine: engine,
                                            expecting: ["Mung kit"],
                                            reply: #"["edit",[["Moon Kit Mung kit","MoonKit"]],""]"#)
        XCTAssertTrue(session.finishLive(fixed))
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.priorAttempts, ["Mung kit", "Moon as in lunar"])
        XCTAssertEqual(next?.target.previousDictation, "Install MoonKit")
        XCTAssertEqual(editor.pastes, 2)
        let fresh = try editor.drop("Another draft")
        session.offer(fresh) { self.repeatRoute }
        session.begin(recipient: editor.app, at: .now)
        let newDraft = await session.claim()
        XCTAssertEqual(newDraft?.priorAttempts, [])
        await engine.waitForPendingRestore()
    }

    func testUnchangedAttemptsCanBeClarifiedButNeverReplayOrOutliveTheOffer() async throws {
        for reply in [#"["wait",[],""]"#, #"["none",[],""]"#] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop("Open Light House")
            session.offer(first) { self.repeatRoute }
            let unchanged = try await recordAttempt("Light hows", in: editor, session: session, engine: engine,
                                                    expecting: [], reply: reply)
            XCTAssertTrue(session.finishLive(unchanged))
            XCTAssertEqual(editor.pastes, 0)
            let clarified = try await recordAttempt("One word", in: editor, session: session, engine: engine,
                                                    expecting: ["Light hows"],
                                                    reply: #"["edit",[["Light House","Lighthouse"]],""]"#)
            XCTAssertTrue(session.finishLive(clarified))
            XCTAssertEqual(editor.value, "📌 Open Lighthouse.")
            XCTAssertEqual(editor.pastes, 1)
            session.begin(recipient: editor.app, at: ContinuousClock.now.advanced(by: .seconds(11)))
            let expired = await session.claim()
            XCTAssertNil(expired)
            await engine.waitForPendingRestore()
        }
    }

    func testAttemptHistoryKeepsThreeCompleteTakesAndDropsOversizedContext() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("Use a marker")
        session.offer(first) { self.repeatRoute }
        let limit = String(repeating: "🟢", count: 256)
        let words = ["Color", "Column", "Colum", limit]
        for (index, speech) in words.enumerated() {
            let unchanged = try await recordAttempt(speech, in: editor, session: session, engine: engine,
                                                    expecting: Array(words.prefix(index)), reply: #"["none",[],""]"#)
            XCTAssertTrue(session.finishLive(unchanged))
        }
        let fixed = try await recordAttempt(limit + "!", in: editor, session: session, engine: engine,
                                            expecting: ["Column", "Colum", limit],
                                            reply: #"["edit",[["marker","pen"]],""]"#)
        XCTAssertTrue(session.finishLive(fixed))
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.priorAttempts, [])
        XCTAssertEqual(editor.pastes, 1)
        await engine.waitForPendingRestore()
    }

    func testAttemptCannotContinueAfterProviderFailureOrChangedField() async throws {
        for changed in [false, true] {
            let editor = Editor()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let first = try editor.drop("The river")
            session.offer(first) { self.repeatRoute }
            let closed = try await recordAttempt("Riva", in: editor, session: session, engine: editor.engine(),
                                                 expecting: [], reply: changed ? #"["wait",[],""]"# : nil)
            if changed { editor.value = editor.value.replacingOccurrences(of: "river", with: "rider") }
            XCTAssertFalse(session.finishLive(closed))
            session.begin(recipient: editor.app, at: .now)
            let next = await session.claim()
            XCTAssertNil(next)
            XCTAssertEqual(editor.pastes, 0)
        }
    }

    func testTypedSeparatorStartsANewAttemptHistoryWithTheNewRange() async throws {
        let editor = Editor()
        editor.value = ""
        editor.range = NSRange(location: 0, length: 0)
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let first = try editor.drop("Orange")
        session.offer(first) { self.repeatRoute }
        let fixed = try await recordAttempt("Make it blue", in: editor, session: session, engine: engine,
                                            expecting: [], reply: #"["edit",[["Orange","Blue"]],""]"#)
        XCTAssertTrue(session.finishLive(fixed))
        let second = try await recordAttempt("Green", in: editor, session: session, engine: engine,
                                             expecting: ["Make it blue"], reply: #"["append",[],""]"#, separator: "\n")
        XCTAssertTrue(session.finishLive(second))
        session.begin(recipient: editor.app, at: .now)
        let next = await session.claim()
        XCTAssertEqual(next?.target.previousDictation, "Green")
        XCTAssertEqual(next?.priorAttempts, [])
        XCTAssertEqual(editor.value, "Blue\nGreen")
        await engine.waitForPendingRestore()
    }
}

extension DropEditTests {
    func testSpokenTermReviewAfterAcknowledgementChangesOnlyTheLastVerifiedTakeOnce() async throws {
        for mode in [TranscriptionMode.smart, .fast] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let prefix = "📎 banner. "
            let suffix = " banner."
            editor.value = prefix + suffix
            editor.range = NSRange(location: prefix.utf16.count, length: 0)
            let target = try editor.drop("banner здесь, banner там.")
            session.offer(target) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            var phases = [Bool]()
            let partial = "Не банер, а пик"
            let full = "Не бан-нер, а пин."
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { mode }, isCurrent: { true }) { input, _, selected in
                phases.append(input.recordingEnded)
                XCTAssertEqual(input.previous, "banner здесь, banner там.")
                if input.recordingEnded {
                    XCTAssertEqual(input.precedingCommand, partial)
                    XCTAssertEqual(input.speech, full)
                }
                let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: selected,
                                              outputLanguage: nil, formatting: .plain, live: true,
                                              recordingEnded: input.recordingEnded,
                                              precedingCommand: input.precedingCommand, original: input.original)
                let reply = phases.count == 1 ? #"["none",[],""]"# : #"["edit",[["banner","pin"]],""]"#
                return try await request.decode(reply, fillerTerms: [])
            }
            live.receive(partial, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            live.receive(full, now: 0.5)
            await live.sample(level: 0, now: 1.3)?.value
            XCTAssertEqual(editor.pastes, 0)
            await live.finish(transcript: full)
            await live.finish(transcript: full)
            XCTAssertEqual(phases, [false, false, true])
            XCTAssertEqual(editor.pastes, 1)
            XCTAssertEqual(editor.value, prefix + "pin здесь, pin там." + suffix)
            let closed = await session.closeRecording()
            XCTAssertTrue(session.finishLive(try XCTUnwrap(closed)))
            session.begin(recipient: editor.app, at: .now)
            let next = await session.claim()
            XCTAssertEqual(next?.priorAttempts, [full])
            XCTAssertEqual(next?.target.previousDictation, "pin здесь, pin там.")
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    func testTermCorrectionCannotPostAfterCancelFocusLossOrManualChange() async throws {
        for interruption in ["cancel", "focus", "edit"] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let target = try editor.drop("banner. banner")
            session.offer(target) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            var active = true
            var requested = false
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .smart }, isCurrent: { active }) { input, _, mode in
                requested = true
                let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                              outputLanguage: nil, formatting: .plain, live: true, recordingEnded: true)
                let answer = try await request.decode(#"["edit",[["banner","pin"]],""]"#, fillerTerms: [])
                switch interruption {
                case "cancel": active = false
                case "focus": editor.focused = false
                default: editor.value = "📌 banner. banned."
                }
                return answer
            }
            await live.finish(transcript: "Не бан-нер, а пин.")
            XCTAssertTrue(requested)
            XCTAssertEqual(editor.pastes, 0)
            XCTAssertEqual(editor.value, interruption == "edit" ? "📌 banner. banned." : "📌 banner. banner.")
            await engine.waitForPendingRestore()
        }
    }
}

extension DropEditTests {
    private final class FailingEditStore: HistoryStore, @unchecked Sendable {
        let failAt: Int
        var writes = 0
        var saved: [String] = []
        init(failAt: Int) { self.failAt = failAt }
        func insertDropEntry(createdAt: Date, rawTranscript: String, formattedText: String,
                             targetApp: String?) throws -> Int64 {
            writes += 1
            if writes == failAt { throw CocoaError(.fileWriteUnknown) }
            saved.append(formattedText)
            return Int64(saved.count)
        }
        func insertAgentEntry(createdAt: Date, queryText: String, queryMode: HistoryQueryMode,
                              responseMarkdown: String, toolNames: [String]) throws -> Int64 {
            throw CocoaError(.fileWriteUnknown)
        }
        func latestAgentEntries(limit: Int) throws -> [AgentHistoryEntry] { [] }
        func latestDropEntries(limit: Int) throws -> [DropHistoryEntry] { [] }
    }

    func testPartialEditAfterTwoConfirmedAppendsLinksOnlyTheUnappliedSpeech() async throws {
        for change in ["none", "punctuation", "word", "command"] {
            let editor = Editor()
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let engine = editor.engine()
            let draft = try editor.drop("Our trip.")
            session.offer(draft) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            let first = "We left early."
            let second = "After breakfast we walked along the river to the old bridge."
            let tail = change == "command" ? "Remove the first sentence." :
                "The return trip took an hour because we stopped to photograph the birds."
            let preview = first + " " + second
            let revised: String
            switch change {
            case "word": revised = preview.replacingOccurrences(of: "early", with: "late")
            case "none": revised = preview
            default: revised = preview.replacingOccurrences(of: "breakfast", with: "breakfast,")
            }
            let final = revised + " " + tail
            let confirmed = draft.text + " " + preview
            var calls = 0
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .smart }, isCurrent: { true }) { input, _, mode in
                calls += 1
                let request = DropEditRequest(previous: input.previous, speech: input.speech, mode: mode,
                                              outputLanguage: nil, formatting: .plain, live: true,
                                              recordingEnded: input.recordingEnded,
                                              precedingCommand: input.precedingCommand, original: input.original)
                if input.recordingEnded {
                    XCTAssertEqual(input.previous, confirmed)
                    XCTAssertEqual(input.precedingCommand, preview)
                    XCTAssertEqual(input.speech, final)
                    return try await request.decode(#"["unknown",[],"untrusted"]"#, fillerTerms: [])
                }
                return try await request.decode(#"["append",[],"\#(input.speech)"]"#, fillerTerms: [])
            }
            live.receive(first, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            await engine.waitForPendingRestore()
            live.receive(preview, now: 1)
            await live.sample(level: 0, now: 1.4)?.value
            await engine.waitForPendingRestore()
            XCTAssertEqual(editor.value, confirmed)
            await live.finish(transcript: final)
            await live.finish(transcript: final)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            let take = DropProcessingRetry(rawText: final, targetApp: "Test", targetPID: editor.app.pid, mode: .smart)
            let store = try SQLiteHistoryStore(path: ":memory:")
            let recorder = DropHistoryRecorder(store: store)
            let notice = try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder))
            let id = try XCTUnwrap(notice.dropHistoryID)
            XCTAssertEqual(context.interruptedNotice(for: take, recorder: recorder)?.dropHistoryID, id)
            let rows = try store.latestDropEntries(limit: 4)
            XCTAssertEqual(rows.last?.rawTranscript, final)
            XCTAssertEqual(rows.last?.formattedText, confirmed)
            XCTAssertEqual(rows.count, change == "word" ? 1 : 2, change)
            guard case .drop(let card) = HistoryStripFeed(store: store).dropCards(startingWith: id).first
            else { return XCTFail("The recovery link must open a saved Drop") }
            XCTAssertEqual(card.formattedText, change == "word" ? confirmed : tail, change)
            XCTAssertTrue(notice.title.contains("incomplete"))
            XCTAssertTrue(notice.body.contains("11 words"))
            XCTAssertTrue(notice.body.contains("History"))
            if change == "punctuation" {
                XCTAssertTrue(notice.title.contains("13 words left"))
                XCTAssertTrue(notice.body.contains("13 words"))
            }
            let compact = notice.compactBody ?? notice.body
            XCTAssertTrue(compact.contains("11 words"))
            for (copy, size) in [(notice.title, 10.5), (compact, 9.5)] {
                let font = NSFont.systemFont(ofSize: size, weight: .semibold)
                XCTAssertLessThanOrEqual((copy as NSString).size(withAttributes: [.font: font]).width,
                                         IslandNotificationPill.textColumnMaxWidth)
            }
            let metadata = notice.title + notice.body + compact
            XCTAssertFalse(metadata.contains("river"))
            XCTAssertFalse(metadata.contains("birds"))
            XCTAssertFalse(metadata.contains("Remove"))
            XCTAssertFalse(session.finishLive(context, savedInterruption: true))
            // Two live writes, a rejected final and one failed repair.
            XCTAssertEqual(calls, 4)
            XCTAssertEqual(editor.value, confirmed)
            XCTAssertEqual(editor.pastes, 2)
        }
    }

    func testPartialEditHistoryRetrySavesBothRowsExactlyOnce() async throws {
        for failAt in [1, 2] {
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            let editor = Editor()
            let engine = editor.engine()
            let live = try liveTake(editor, session, engine) { input in
                input.recordingEnded ? "invalid" : #"["append",[],""]"#
            }
            live.receive("First.", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            await engine.waitForPendingRestore()
            let final = "First. Last."
            await live.finish(transcript: final)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            let store = FailingEditStore(failAt: failAt)
            let recorder = DropHistoryRecorder(store: store)
            let take = DropProcessingRetry(rawText: final, targetApp: "Test", targetPID: editor.app.pid, mode: .fast)
            let failed = try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder))
            XCTAssertNil(failed.dropHistoryID)
            XCTAssertFalse(failed.canActivate)
            XCTAssertEqual(store.writes, failAt)
            for _ in 0..<2 {
                let saved = try XCTUnwrap(context.interruptedNotice(for: take, recorder: recorder))
                XCTAssertEqual(saved.dropHistoryID, 2)
            }
            XCTAssertEqual(store.saved, [context.target.text, "Last."])
            XCTAssertEqual(store.writes, 3)
            XCTAssertEqual(editor.pastes, 1)
        }
    }
}

extension DropEditTests {
    func testSilentRepeatPreservesSpellingCluesAndOnlyTheOriginalTimeLeft() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let start = ContinuousClock.now
        var clock = start
        let session = DropEditSession(enabled: { true }, now: { clock })
        defer { session.reset() }
        session.offer(try editor.drop("Install Moon Kit")) { self.repeatRoute }
        let first = try await recordAttempt("Moon as in lunar", in: editor, session: session, engine: engine,
                                            expecting: [], reply: #"["none",[],""]"#)
        XCTAssertTrue(session.finishLive(first))
        for elapsed in [5, 9] {
            try await waitForHint(session, true)
            clock = start.advanced(by: .seconds(elapsed))
            session.begin(recipient: editor.app, at: clock)
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .fast }, isCurrent: { true }) { _, _, _ in
                XCTFail("A silent recording must never submit a request")
                throw CancellationError()
            }
            await live.finish(transcript: " \n")
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            XCTAssertTrue(live.didFinishSilently)
            XCTAssertEqual(context.priorAttempts, ["Moon as in lunar"])
            XCTAssertEqual(context.target.previousDictation, "Install Moon Kit")
            XCTAssertEqual(context.route, repeatRoute)
            context.silentRepeat = live.didFinishSilently
            XCTAssertTrue(session.finishLive(context))
            XCTAssertFalse(session.hasRepeat)
        }
        try await waitForHint(session, true)
        clock = start.advanced(by: .milliseconds(10_001))
        session.begin(recipient: editor.app, at: clock)
        XCTAssertFalse(session.hasRepeat)
        XCTAssertFalse(session.offersEdit)
        XCTAssertEqual(editor.pastes, 0)
    }

    func testEmptyFinalDoesNotReviveExpiredChangedInterruptedOrSpokenRepeats() async throws {
        for condition in ["expired", "content", "caret", "focus", "retry", "cancelled", "retracted"] {
            let editor = Editor()
            var clock = ContinuousClock.now
            let session = DropEditSession(enabled: { true }, now: { clock })
            defer { session.reset() }
            let live = try liveTake(editor, session, editor.engine()) { _ in
                XCTFail("No model request expected")
                throw CancellationError()
            }
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            switch condition {
            case "expired": clock = clock.advanced(by: .seconds(11))
            case "content": editor.value = editor.value.replacingOccurrences(of: "15:00", with: "16:00")
            case "caret": editor.range.location -= 1
            case "focus": editor.focused = false
            case "retry": session.pauseForRetry()
            case "cancelled": live.cancel()
            case "retracted":
                live.receive("Remove", now: 0)
                live.receive("", now: 0.1)
            default: XCTFail(condition)
            }
            await live.finish(transcript: "")
            let closed = await session.closeRecording()
            XCTAssertTrue(closed === context, condition)
            if condition == "cancelled" || condition == "retracted" {
                XCTAssertFalse(live.didFinishSilently, condition)
            }
            context.silentRepeat = live.didFinishSilently
            XCTAssertFalse(session.finishLive(context), condition)
            session.begin(recipient: editor.app, at: clock)
            XCTAssertFalse(session.hasRepeat, condition)
            XCTAssertEqual(editor.pastes, 0, condition)
        }
    }
}

extension DropEditTests {
    func testRejectedLiveCorrectionIsRecheckedBeforeStopWithoutDoubleDelivery() async throws {
        for outcome in ["stable", "new speech", "changed field", "escape", "stop"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var calls = [String]()
            let live = try liveTake(editor, session, engine) { input in
                calls.append(input.recordingEnded ? "final" : DropEditRepair.active ? "repair" : "first")
                if calls.count == 1 { return #"["edit",[["среду","пятницу"]],"extra"]"# }
                if input.recordingEnded && input.previous.contains("пятницу") { return #"["none",[],""]"# }
                if input.speech.contains("четверг") { return #"["edit",[["среду","четверг"]],""]"# }
                return #"["edit",[["среду","пятницу"]],""]"#
            }
            var words = "Поменяй день на пятницу"
            live.receive(words, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            XCTAssertEqual(editor.pastes, 0)
            switch outcome {
            case "new speech":
                words = "Поменяй день на четверг"
                live.receive(words, now: 0.9)
            case "changed field": editor.focused = false
            case "escape": live.cancel()
            case "stop": live.stop()
            default: break
            }
            await live.sample(level: 0, now: 1.5)?.value
            await live.sample(level: 0, now: 4.5)?.value
            switch outcome {
            case "stable":
                XCTAssertEqual(calls, ["first", "repair"])
                XCTAssertEqual(editor.pastes, 1)
                XCTAssertTrue(editor.value.contains("пятницу"))
                await live.finish(transcript: words)
                XCTAssertEqual(calls, ["first", "repair", "final"])
                XCTAssertEqual(editor.pastes, 1)
            case "new speech":
                XCTAssertEqual(calls, ["first", "first"])
                XCTAssertTrue(editor.value.contains("четверг"))
                XCTAssertEqual(editor.pastes, 1)
            case "stop":
                await live.finish(transcript: words)
                XCTAssertEqual(calls, ["first", "final"])
                XCTAssertEqual(editor.pastes, 1)
            default:
                XCTAssertEqual(calls, ["first"])
                XCTAssertEqual(editor.pastes, 0)
            }
            await engine.waitForPendingRestore()
        }
    }

    func testFinalRepairRechecksBeforeWritingAndRunsOnce() async throws {
        for outcome in ["valid", "malformed", "moved", "unsafe"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var repairs = [Bool]()
            let live = try liveTake(editor, session, engine) { input in
                repairs.append(DropEditRepair.active)
                XCTAssertTrue(input.recordingEnded)
                if outcome == "unsafe" { return #"["edit",[["bad anchor","пятницу"]],""]"# }
                if repairs.count == 1 || outcome == "malformed" { return "{" }
                if outcome == "moved" { editor.range.location -= 1 }
                return #"["edit",[["среду","пятницу"]],""]"#
            }
            await live.finish(transcript: "В пятницу")
            await live.finish(transcript: "В пятницу")
            XCTAssertEqual(repairs, outcome == "unsafe" ? [false] : [false, true])
            XCTAssertEqual(editor.pastes, outcome == "valid" ? 1 : 0)
            XCTAssertFalse(DropEditRepair.active)
            await engine.waitForPendingRestore()
        }
    }

    func testEmptyComposerAfterConfirmedChangeKeepsOnlyRealRemainingSpeech() async throws {
        for rest in ["", " И на шесть."] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            var calls = 0
            let live = try liveTake(editor, session, engine) { _ in
                calls += 1
                return #"["edit",[["среду","пятницу"]],""]"#
            }
            live.receive("В пятницу", now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            XCTAssertEqual(editor.pastes, 1)
            editor.value = ""
            editor.range = NSRange(location: 0, length: 0)
            await live.finish(transcript: "В пятницу." + rest)
            let closed = await session.closeRecording()
            let context = try XCTUnwrap(closed)
            XCTAssertEqual(context.blockedEdit == nil, rest.isEmpty)
            XCTAssertEqual(context.blockedEdit?.remaining, rest.isEmpty ? nil : "И на шесть.")
            XCTAssertEqual(editor.value, "")
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(editor.pastes, 1)
            await engine.waitForPendingRestore()
        }
    }

    func testVariableVoiceDoesNotCommitAStalledTranscript() async throws {
        let editor = Editor()
        let engine = editor.engine()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        var calls = 0
        let live = try liveTake(editor, session, engine) { _ in
            calls += 1
            return #"["edit",[["среду","пятницу"]],""]"#
        }
        _ = live.sample(level: 0.02, now: 0)
        live.receive("Перенеси на", now: 0)
        for i in 1...35 {
            await live.sample(level: i.isMultiple(of: 3) ? 0.25 : 0.7, now: Double(i) * 0.05)?.value
        }
        XCTAssertEqual(calls, 0)
        live.receive("Перенеси на пятницу", now: 1.8)
        await live.sample(level: 0.02, now: 2.2)?.value
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(calls, 1)
        await engine.waitForPendingRestore()
    }

    func testShortSmartContinuationWaitsForSpeechBeforeInsertingGeneratedQuestion() async throws {
        for outcome in ["continues", "silence", "stop", "speech during selection", "stop during selection"] {
            let editor = Editor()
            let engine = editor.engine()
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            session.offer(try editor.drop("Ставим новую.")) { self.repeatRoute }
            session.begin(recipient: editor.app, at: .now)
            var requests = [String]()
            let fragment = "А для второй группы"
            let full = fragment + " оставляем старую."
            let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                    mode: { .smart }, isCurrent: { true }) { input, _, _ in
                requests.append(input.speech)
                XCTAssertEqual(input.previous, "Ставим новую.")
                let text = input.speech == fragment ? fragment + "?" : input.speech
                return .init(action: .append, text: input.previous + " " + text, chunk: text, formatting: .plain)
            }
            live.receive(fragment, now: 0)
            await live.sample(level: 0, now: 0.4)?.value
            XCTAssertEqual(editor.pastes, 0)
            if outcome == "continues" {
                live.receive(full, now: 0.6)
                await live.sample(level: 0, now: 1.1)?.value
            } else if outcome == "stop" {
                await live.finish(transcript: full)
            } else if outcome.hasSuffix("during selection") {
                editor.onSettle = {
                    editor.onSettle = nil
                    if outcome.hasPrefix("stop") { live.stop() }
                    else { live.receive(full, now: 1.3) }
                }
                await live.sample(level: 0, now: 1.2)?.value
                XCTAssertEqual(editor.pastes, 0, outcome)
                if outcome.hasPrefix("stop") { await live.finish(transcript: full) }
                else { await live.sample(level: 0, now: 1.8)?.value }
            } else {
                await live.sample(level: 0, now: 1.2)?.value
            }
            XCTAssertEqual(requests, outcome == "silence" ? [fragment] : [fragment, full])
            XCTAssertEqual(editor.pastes, 1)
            XCTAssertTrue(editor.value.contains(outcome == "silence" ? fragment + "?" : full))
            await engine.waitForPendingRestore()
        }
    }
}
