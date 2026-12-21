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
        func engine() -> AutoPasteEngine {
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
                    if down && key == 9 { self.pastes += 1; self.paste(self.clipboard) }
                }, sleepUs: { _ in },
                asyncSleepMs: { _ in self.onSettle?(); await Task.yield() },
                nowMs: { 0 }, logEmit: { _, _ in },
                currentChangeCount: { self.changeCount }, restoreTiming: .init(fallbackMs: 1))
        }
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
            XCTAssertTrue(session.show(context))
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
        XCTAssertTrue(session.show(context))
        session.pauseForRetry()
        let retry = await session.claim()
        XCTAssertEqual(retry?.target.text, "One")
        XCTAssertTrue(session.show(context))
        editor.value = "📌 Two."
        let delivered = await session.apply(.init(action: .edit, text: "Three", chunk: nil, formatting: .plain),
                                            to: context, using: engine) { true }
        XCTAssertFalse(delivered)
        XCTAssertTrue(session.hasRepeat)
        XCTAssertFalse(session.show(context))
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
