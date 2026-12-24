import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditGeometryTests: XCTestCase {
    // The second row is the widest. Appending to the third does not change
    // either AX frame until the next wrap.
    private let phrase = "Утром пришлю макет и пару вариантов. Пожалуйста, выбери один до вечера."

    @MainActor private final class Editor {
        let continuation = DropEditTarget.Continuation()
        let app = AutoPasteEngine.RememberedTarget(pid: .max, name: "Synthetic")
        var element = AXUIElementCreateApplication(pid_t.max)
        var frame = CGRect(x: 340, y: 293, width: 246, height: 67)
        var paragraph = CGRect(x: 340, y: 290, width: 285, height: 72)
        var value = ""
        var selected = NSRange(location: 0, length: 0)
        var reads: [NSRange] = []
        var ready = true
        var blankAdvance: CGFloat?
        var field: DropEditTarget.Field {
            DropEditTarget.Field(selection: { self.selected }, count: { self.value.utf16.count },
                text: {
                    self.reads.append($0)
                    return (self.value as NSString).substring(with: $0)
                }, select: { self.selected = $0; return true }, bounds: { _ in .zero }, focused: { true },
                nestedBounds: { range, _ in
                    guard self.ready else { return nil }
                    return .init(bounds: { _ in .zero }, block: {
                        .init(rect: self.frame, paragraph: self.paragraph)
                    }, localStart: range.location)
                }, element: element, blankLineAdvance: { self.blankAdvance })
        }

        func paste(_ text: String) {
            value = (value as NSString).replacingCharacters(in: selected, with: text)
            selected = NSRange(location: selected.location + text.utf16.count, length: 0)
        }

        func replace(_ target: DropEditTarget, with value: String, appendOnly: Bool = false) async throws -> DropEditTarget {
            var clipboard = ""
            let engine = AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { self.app },
                activate: { _ in XCTFail(); return false }, isTerminated: { _ in false },
                permissionGranted: { _ in true }, pasteboardWrite: { clipboard = $0; return (0, 1) },
                postEvent: { _, _, _ in XCTFail() }, postEventToPid: { key, down, _, _ in
                    if down && key == 9 { self.paste(clipboard) }
                }, sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
                currentChangeCount: { 1 }, restoreTiming: .init(fallbackMs: 1))
            let replacement = await target.replace(with: value, using: engine, appendOnly: appendOnly)
            await engine.waitForPendingRestore()
            return try XCTUnwrap(replacement)
        }

        func drop(_ text: String) throws -> DropEditTarget {
            reads.removeAll()
            let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: text,
                                                      continuation: continuation))
            paste(text)
            return target
        }
    }

    // Chromium 156, system-ui 16/24, normal AX without character bounds.
    private let continuationText = "Хочу проверить, что вторая длинная фраза целиком подчёркивается цветной линией. Смотрю на результат и вижу, что часть текста остаётся без подсветки."

    func testSecondDropReplacesTheFirstUnderlineEvenWhenItsSeparatorWraps() async throws {
        let editor = Editor()
        editor.paragraph.size.width = 329
        editor.frame.size.width = 313
        let first = try editor.drop("Сначала хочу проверить, что длинная фраза остаётся в черновике. Потом добавлю ещё одно короткое сообщение.")
        first.rememberContinuation()
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(first, finishing: true)
        await glow.waitForLayout()
        let previous = try XCTUnwrap(glow.panel)
        let second = try editor.drop(" " + phrase)
        editor.paragraph.size.height = 120
        editor.frame.size = CGSize(width: 317, height: 115)
        glow.show(second)
        await glow.waitForLayout()
        XCTAssertFalse(previous.isVisible)
        let mask = try XCTUnwrap(glow.panel?.contentView?.layer?.sublayers?.first?.mask)
        let strokes = try XCTUnwrap(mask.sublayers)
        XCTAssertEqual(strokes.count, 2)
        XCTAssertEqual(try XCTUnwrap(strokes.first).bounds.width, 303.83, accuracy: 0.6)
        XCTAssertEqual(try XCTUnwrap(strokes.last).bounds.width, 284.77, accuracy: 0.6)
        let rows = await second.forDisplay().lineRects()
        XCTAssertEqual(rows.map(\.paragraphRow), [3, 4])
        XCTAssertEqual(try XCTUnwrap(rows.last).rect.maxY, 407.5, accuracy: 0.5)
    }

    func testPreWrapKeepsTheFirstWordOfTheSecondDropOnTheSharedRow() async throws {
        for spaceAfterFirst in [false, true] {
            let editor = Editor()
            editor.paragraph.size = CGSize(width: 329, height: 48)
            editor.frame.size = CGSize(width: 309, height: 43)
            let first = try editor.drop(phrase + (spaceAfterFirst ? " " : ""))
            first.rememberContinuation()
            let second = try editor.drop((spaceAfterFirst ? "" : " ") + continuationText)
            editor.paragraph.size.height = 144
            editor.frame.size = CGSize(width: 330, height: 139)
            let rows = await second.forDisplay().lineRects()
            XCTAssertEqual(rows.map(\.paragraphRow), [1, 2, 3, 4, 5])
            let head = try XCTUnwrap(rows.first)
            XCTAssertEqual((second.text as NSString).substring(with: head.local)
                .trimmingCharacters(in: .whitespaces), "Хочу")
            XCTAssertGreaterThan(head.rect.minX, 624)
            XCTAssertEqual(head.rect.minY, 316.5, accuracy: 0.5)
            XCTAssertEqual(try XCTUnwrap(rows.last).rect.maxY, 431.5, accuracy: 0.5)
            for (row, end) in zip(rows, [665.65, 627.61, 662.49, 637.84, 578.16]) {
                XCTAssertEqual(row.rect.maxX, end, accuracy: 0.6)
            }
            XCTAssertEqual(NSMaxRange(try XCTUnwrap(rows.last).local), second.range.length)
            XCTAssertEqual(second.range.location, first.range.length)
            XCTAssertTrue(second.matches())
            XCTAssertEqual(editor.reads, [second.range])
        }
    }

    func testSecondDropRespectsUnreportedLetterSpacingAtSoftBreaks() async throws {
        let editor = Editor()
        editor.paragraph.size = CGSize(width: 308, height: 48)
        editor.frame.size = CGSize(width: 301, height: 43)
        try editor.drop(phrase).rememberContinuation()
        let second = try editor.drop(" " + continuationText)
        editor.paragraph.size.height = 168
        editor.frame.size = CGSize(width: 306, height: 163)
        let rows = await second.forDisplay().lineRects()
        XCTAssertEqual(rows.map(\.paragraphRow), [2, 3, 4, 5, 6])
        for (row, end) in zip(rows, [614.3, 645.78, 622.8, 563.16, 422.37]) {
            XCTAssertEqual(row.rect.maxX, end, accuracy: 0.6)
        }
    }

    func testScrollableDraftAnchorsTheSecondDropToTheUnclippedEdge() async throws {
        let editor = Editor()
        editor.paragraph.size = CGSize(width: 308, height: 48)
        editor.frame.size = CGSize(width: 308, height: 43)
        try editor.drop(phrase).rememberContinuation()
        let second = try editor.drop(" " + continuationText)
        editor.paragraph.size.height = 96
        editor.frame = CGRect(x: 340, y: 293, width: 308, height: 93)
        let atTop = await second.forDisplay().lineRects()
        XCTAssertEqual(atTop.filter { editor.paragraph.contains($0.rect) }.map(\.paragraphRow), [2, 3])
        editor.frame = CGRect(x: 340, y: 290, width: 308, height: 94)
        let atEnd = await second.forDisplay().lineRects()
        let visible = atEnd.filter { editor.paragraph.contains($0.rect) }
        XCTAssertEqual(visible.map(\.paragraphRow), [3, 4, 5, 6])
        for (row, end) in zip(visible, [583.18, 646.28, 612.27, 423.36]) {
            XCTAssertEqual(row.rect.maxX, end, accuracy: 0.6)
        }
        XCTAssertEqual(try XCTUnwrap(visible.last).rect.maxY, 383.5, accuracy: 0.5)
    }

    // DOM Range.getClientRects() reference, Chromium 156, system-ui
    // 14px/20px, letter-spacing: -0.01em, white-space: pre-wrap.
    private func sample(_ length: Int) -> String {
        let phrase = "Проверим, как переносится текст внутри небольшого окна. Если строк много, последнюю сложно оценить на глаз. Прошу вас заранее проверить все цифры в таблице. Возможно, потребуется ещё один день на проверку. "
        return String(String(repeating: phrase, count: 3).prefix(length - 1)) + "."
    }

    func testLastWordDoesNotJumpOntoPreviousLineAtNormalAndEnlargedZoom() async throws {
        for enlarged in [false, true] {
            let editor = Editor()
            editor.blankAdvance = enlarged ? 25 : 20
            editor.paragraph = enlarged ? CGRect(x: 350, y: 300, width: 443, height: 150)
                                        : CGRect(x: 340, y: 290, width: 354, height: 120)
            editor.frame = enlarged ? CGRect(x: 350, y: 302, width: 441, height: 146)
                                    : CGRect(x: 340, y: 292, width: 353, height: 116)
            let first = try editor.drop(sample(234))
            first.rememberContinuation()
            let next = try editor.drop(" " + sample(73))
            editor.paragraph.size.height += enlarged ? 25 : 20
            editor.frame.size.height += enlarged ? 25 : 20
            let rows = await next.forDisplay().lineRects()
            XCTAssertEqual(rows.map(\.paragraphRow), [5, 6])
            let head = try XCTUnwrap(rows.first)
            XCTAssertEqual(head.rect.minX, enlarged ? 505.71 : 464.57, accuracy: 0.6)
            XCTAssertEqual(head.rect.maxX, enlarged ? 744.10 : 655.28, accuracy: 0.6)
            XCTAssertEqual(try XCTUnwrap(rows.last).rect.maxX, enlarged ? 765.55 : 672.45, accuracy: 0.6)
            XCTAssertEqual(next.range, NSRange(location: 234, length: 74))
            XCTAssertTrue(next.matches())
            XCTAssertEqual(editor.reads, [next.range])
        }
    }

    func testLongDropAndItsContinuationKeepVisibleEndsIncludingWhenFirstPasteScrolls() async throws {
        for scrolled in [false, true] {
            let editor = Editor()
            editor.blankAdvance = 20
            editor.paragraph.size = CGSize(width: 515, height: scrolled ? 130 : 160)
            editor.frame = CGRect(x: 340, y: scrolled ? 290 : 292, width: 503, height: scrolled ? 128 : 156)
            let first = try editor.drop(sample(495))
            let initial = await first.forDisplay().lineRects()
            XCTAssertEqual(initial.count, 8)
            let visible = initial.filter { $0.rect.maxY > editor.paragraph.minY }
            XCTAssertEqual(visible.count, scrolled ? 7 : 8)
            let ends = [815.36, 838.45, 837.36, 815.36, 838.45, 837.36, 815.36, 458.01]
            for (row, x) in zip(visible, ends.suffix(visible.count)) {
                XCTAssertEqual(row.rect.maxX, x, accuracy: 0.6)
            }
            first.rememberContinuation()
            let next = try editor.drop(" " + sample(245))
            editor.paragraph.size.height = scrolled ? 130 : 220
            editor.frame.size = CGSize(width: 510, height: scrolled ? 128 : 216)
            let rows = await next.forDisplay().lineRects()
            XCTAssertEqual(rows.map(\.paragraphRow), [7, 8, 9, 10])
            XCTAssertEqual(try XCTUnwrap(rows.first).rect.minX, 458.01, accuracy: 0.6)
            XCTAssertEqual(try XCTUnwrap(rows.last).rect.maxY, editor.paragraph.maxY - 2, accuracy: 0.5)
            for (row, x) in zip(rows, [821.34, 822.49, 845.50, 743.09]) {
                XCTAssertEqual(row.rect.maxX, x, accuracy: 0.6)
            }
            XCTAssertEqual(next.range, NSRange(location: 495, length: 246))
            XCTAssertTrue(next.matches())
            XCTAssertEqual(editor.reads, [next.range])
        }
    }

    func testManualCharactersOnlyAdvanceTheUnderlineOfANewDrop() async throws {
        let editor = Editor()
        editor.blankAdvance = 20
        editor.paragraph.size = CGSize(width: 354, height: 120)
        editor.frame = CGRect(x: 340, y: 292, width: 353, height: 116)
        try editor.drop(sample(234)).rememberContinuation()
        editor.paste(" иа")
        let next = try editor.drop(" " + sample(73))
        editor.paragraph.size.height = 140
        editor.frame.size.height = 136
        let rows = await next.forDisplay().lineRects()
        XCTAssertEqual(rows.map(\.paragraphRow), [5, 6])
        XCTAssertEqual(try XCTUnwrap(rows.first).rect.minX, 483.96, accuracy: 0.6)
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.inkRect.minX, 487.61, accuracy: 0.6)
        XCTAssertEqual(first.inkRect.maxX, 674.68, accuracy: 0.6)
        let strokes = next.silkStrokes(in: rows, changes: [NSRange(location: 0, length: next.range.length)])
        XCTAssertEqual(try XCTUnwrap(strokes.first).rect.minX, first.inkRect.minX, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(rows.last).rect.maxX, 672.45, accuracy: 0.6)
        XCTAssertEqual(next.range, NSRange(location: 237, length: 74))
        next.rememberContinuation()
        XCTAssertEqual(editor.reads, [NSRange(location: 234, length: 3), next.range])

        let third = try editor.drop(" " + sample(43))
        editor.paragraph.size.height = 160
        editor.frame.size.height = 156
        let tail = await third.forDisplay().lineRects()
        XCTAssertEqual(tail.map(\.paragraphRow), [7])
        XCTAssertEqual(try XCTUnwrap(tail.first).rect.maxX, 647.09, accuracy: 0.6)
        XCTAssertEqual(third.range, NSRange(location: 311, length: 44))
        XCTAssertTrue(third.matches())
        XCTAssertEqual(editor.reads, [third.range])
    }

    func testFourDropsUseLastRowThenWrapWithoutReadingTheEarlierText() async throws {
        let editor = Editor()
        let first = try editor.drop(phrase)
        // The hint watcher measures the tail even when Edit was never invoked.
        editor.ready = false
        first.rememberContinuation()
        editor.ready = true
        first.rememberContinuation()
        for (text, x) in [(" Жду.", 462.12), (" И я.", 503.77)] {
            let item = try editor.drop(text)
            let lines = await item.forDisplay().lineRects()
            XCTAssertEqual(lines.count, 1)
            let line = try XCTUnwrap(lines.first)
            XCTAssertEqual(line.rect.minX, x, accuracy: 0.5)
            XCTAssertEqual(line.rect.minY, 340.5, accuracy: 0.5)
            XCTAssertEqual(line.local, NSRange(location: 0, length: text.utf16.count))
            item.rememberContinuation()
            XCTAssertEqual(editor.reads, [item.range])
        }
        let fourth = try editor.drop(" Обязательно.")
        editor.paragraph.size.height += 24
        editor.frame.size.height += 24
        let lines = await fourth.forDisplay().lineRects()
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.rect.minX, 340)
        XCTAssertEqual(line.rect.minY, 364.5, accuracy: 0.5)
        XCTAssertEqual(line.local, NSRange(location: 1, length: 12))
        XCTAssertTrue(fourth.matches())
    }

    func testNextDropUsesTheEditedTailEvenWhenTheUTF16CountDidNotChange() async throws {
        let editor = Editor()
        try editor.drop(phrase).rememberContinuation()
        let second = try editor.drop(" Жду.")
        second.rememberContinuation()
        let replacement = try await editor.replace(second, with: " И я.")
        replacement.rememberContinuation()
        let third = try editor.drop(" Да.")
        let lines = await third.forDisplay().lineRects()
        XCTAssertEqual(try XCTUnwrap(lines.first).rect.minX, 494.84, accuracy: 0.5)
        XCTAssertEqual(editor.value, phrase + " И я. Да.")
    }

    // Independent Range.getClientRects() values from Chromium 159, system-ui,
    // white-space: pre-wrap. AX exposes only the whole paragraph and text frames.
    func testEditAppendGlintFollowsWrappedWordsInTheReboundDraft() async throws {
        let first = "Коллеги, проверим новый макет вместе? Давайте обсудим его до пятницы."
        let full = first + " И пришлите мне два варианта макета до полудня."
        let changes = DropEditSilkDiff(original: first, replacement: full).after
        XCTAssertEqual(changes, [NSRange(location: 70, length: 46)])

        func append(width: CGFloat, oldWidth: CGFloat, newWidth: CGFloat, rows: Int) async throws
            -> [DropEditSilk.Stroke] {
            let editor = Editor()
            editor.blankAdvance = 24
            editor.paragraph = CGRect(x: 0, y: 0, width: width, height: 48)
            editor.frame = CGRect(x: 0, y: 3, width: oldWidth, height: 42)
            let initial = try editor.drop(first)
            initial.rememberContinuation()
            let updated = try await editor.replace(initial, with: full, appendOnly: true)
            editor.paragraph.size.height = CGFloat(rows * 24)
            editor.frame.size = CGSize(width: newWidth, height: editor.paragraph.height - 6)
            XCTAssertTrue(updated.matches())
            XCTAssertEqual(updated.range, NSRange(location: 0, length: 116))
            let display = updated.forDisplay()
            return display.silkStrokes(in: await display.lineRects(), changes: changes)
        }

        // 16px/24px. The 18px ink height also fits a 15px font, but that
        // puts eight extra letters on row one and shifts the suffix left.
        let regular = try await append(width: 440, oldWidth: 386, newWidth: 432, rows: 3)
        XCTAssertEqual(regular.map(\.rect.minY), [27, 51])
        XCTAssertEqual(try XCTUnwrap(regular.first).rect.minX, 195.89, accuracy: 0.6)
        XCTAssertEqual(try XCTUnwrap(regular.first).rect.maxX, 426.92, accuracy: 0.6)
        XCTAssertEqual(try XCTUnwrap(regular.last).rect.maxX, 147.16, accuracy: 0.6)

        // Same font with -0.015em tracking. Only "И" fits on the shared row.
        let tight = try await append(width: 308, oldWidth: 309, newWidth: 309, rows: 4)
        XCTAssertEqual(tight.map(\.rect.minY), [27, 51, 75])
        XCTAssertEqual(try XCTUnwrap(tight.first).rect.minX, 255.55, accuracy: 0.6)
        for (stroke, end) in zip(tight, [267.03, 286.95, 65.02]) {
            XCTAssertEqual(stroke.rect.maxX, end, accuracy: 0.6)
        }
    }

    // Chromium 159, system-ui 14px/20px at 80%, 0.0025em tracking.
    // DOM ranges give the same five breaks at 11px/16px and -0.005em.
    // Edit only receives the union of the rows and the paragraph frame.
    func testFiveWrappedRowsKeepEachWordAndTheShortFinalLine() async throws {
        let expected = [
            "В субботу отправимся в короткий поход. Жду вас у отеля Little Hills. Оттуда пройдём по тропе до",
            "первого моста. Сразу после него выйдем на тропу Hill Trail. Тропа ведёт к горному озеру. Нужно взять",
            "непромокаемую куртку, сухие носки и воду. На всякий случай я сохранил карту из AllTrails. В горах",
            "красивые виды, и я бы хотел успеть к закату. А на берегу нас ждут чай и пирог. К ночи снова придём в",
            "наш общий кемпинг.",
        ]
        let text = expected.joined(separator: " ")
        XCTAssertEqual(text.utf16.count, 414)
        for width in [568, 569, 570] {
            let editor = Editor()
            editor.blankAdvance = 16
            editor.paragraph = CGRect(x: 340, y: 290, width: width, height: 80)
            editor.frame = CGRect(x: 340, y: 291, width: 565, height: 77)
            let draft = try editor.drop(text)
            let lines = await draft.forDisplay().lineRects()
            XCTAssertEqual(lines.map(\.local.location), [0, 96, 197, 295, 396])
            XCTAssertEqual(lines.map { (text as NSString).substring(with: $0.local) }, expected)
            let ends = [531.50, 561.38, 543.42, 561.69, 111.71]
            for (index, line) in lines.prefix(expected.count).enumerated() {
                XCTAssertEqual(line.inkRect.minX, 340, accuracy: 0.5)
                XCTAssertEqual(line.inkRect.maxX, 340 + ends[index], accuracy: 0.5)
                XCTAssertEqual(line.inkRect.minY, 291 + CGFloat(index * 16), accuracy: 0.5)
            }
        }
    }

    func testHangingSpaceKeepsTheLastWordAtTheChromiumRoundingBoundary() {
        let text = "Вечером откроется выставка в центральной библиотеке. Расскажем про программы для чтения. В субботу откроют второй зал."
        // Chromium 159, system-ui 14px/20px. The last visible letter
        // ends at 790 + 1/64 px, the following space hangs over the edge.
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 0, y: 1, width: 794, height: 37),
                                             paragraph: CGRect(x: 0, y: 0, width: 790, height: 40))
        let lines = block.lines(for: text)
        XCTAssertEqual(lines.map(\.local.location), [0, 107])
        XCTAssertEqual(lines.first?.resolvedFont?.pointSize, 14)
    }

    func testUnrelatedEditorOrResizedParagraphCannotUseSavedTail() async throws {
        for otherField in [true, false] {
            let editor = Editor()
            try editor.drop(phrase).rememberContinuation()
            if otherField { editor.element = AXUIElementCreateApplication(pid_t.max - 1) }
            else { editor.paragraph.size.width += 10 }
            let second = try editor.drop(" Жду.")
            let lines = await second.forDisplay().lineRects()
            XCTAssertTrue(lines.isEmpty)
            XCTAssertTrue(second.matches())
        }
    }

    func testTrailingSpaceAdvancesTheNextDropWithoutPaintingThePrefix() async throws {
        let editor = Editor()
        try editor.drop(phrase + " ").rememberContinuation()
        let item = try editor.drop("Жду.")
        let lines = await item.forDisplay().lineRects()
        XCTAssertEqual(try XCTUnwrap(lines.first).rect.minX, 466.31, accuracy: 0.5)
        XCTAssertEqual(item.range.location, phrase.utf16.count + 1)
    }

    func testFallbackUsesTheSameMetricsForLineBreaksAndDrawing() throws {
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 340, y: 293, width: 285, height: 67),
                                             paragraph: CGRect(x: 340, y: 290, width: 287, height: 72))
        let style = NSAttributedString(string: phrase, attributes: [
            NSAttributedString.Key("AXFont"): ["AXFontSize": 16], .kern: -0.1
        ])
        let lines = block.lines(for: phrase, style: style)
        XCTAssertEqual(lines.map(\.local), [NSRange(location: 0, length: 25), NSRange(location: 26, length: 34),
                                            NSRange(location: 61, length: 10)])
        XCTAssertEqual(lines.last?.resolvedFont?.pointSize, 16)
        XCTAssertEqual(lines.last?.kern, -0.1)
    }
}
