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
                }, element: element)
        }

        func paste(_ text: String) {
            value = (value as NSString).replacingCharacters(in: selected, with: text)
            selected = NSRange(location: selected.location + text.utf16.count, length: 0)
        }

        func drop(_ text: String) throws -> DropEditTarget {
            reads.removeAll()
            let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: text,
                                                      continuation: continuation))
            paste(text)
            return target
        }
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
        var clipboard = ""
        let engine = AutoPasteEngine(flagsState: { [] }, frontmostAppInfo: { editor.app },
            activate: { _ in XCTFail(); return false }, isTerminated: { _ in false },
            permissionGranted: { _ in true }, pasteboardWrite: { clipboard = $0; return (0, 1) },
            postEvent: { _, _, _ in XCTFail() }, postEventToPid: { key, down, _, _ in
                if down && key == 9 { editor.paste(clipboard) }
            }, sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            currentChangeCount: { 1 }, restoreTiming: .init(fallbackMs: 1))
        let replacement = await second.replace(with: " И я.", using: engine)
        await engine.waitForPendingRestore()
        try XCTUnwrap(replacement).rememberContinuation()
        let third = try editor.drop(" Да.")
        let lines = await third.forDisplay().lineRects()
        XCTAssertEqual(try XCTUnwrap(lines.first).rect.minX, 494.84, accuracy: 0.5)
        XCTAssertEqual(editor.value, phrase + " И я. Да.")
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
