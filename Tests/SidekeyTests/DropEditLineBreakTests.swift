import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditLineBreakTests: XCTestCase {
    private typealias Field = DropEditTarget.Field
    private let app = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")

    func testEmptyParagraphAndEndOfPreviousLineShareAnOffset() async throws {
        var value = ""
        var caret = NSRange(location: 0, length: 0)
        var inLastParagraph = false
        let field = Field(
            selection: {
                Field.paragraphCaret(caret, count: value.utf16.count, read: {
                    (value as NSString).substring(with: $0)
                }) { inLastParagraph }
            },
            count: { value.utf16.count }, text: { (value as NSString).substring(with: $0) },
            select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true }
        )
        let original = "First 🌿"
        let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: original))
        value = original
        caret.location = original.utf16.count
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        session.offer(target) { .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test")) }
        session.begin(recipient: app, at: .now)
        let claimed = await session.claim()
        let context = try XCTUnwrap(claimed)
        value += "\n"
        XCTAssertNil(target.afterTyping())
        inLastParagraph = true
        let ready = await session.prepare(context)
        XCTAssertEqual(ready, .ready)
        XCTAssertEqual(context.target.previousDictation, original)
        XCTAssertEqual(context.target.text, original + "\n")
        inLastParagraph = false
        XCTAssertFalse(context.target.matches())
    }

    func testAdjacentBlankLinesKeepTheCaretBeforeTheLastPlaceholder() async throws {
        for prefix in ["\n", "Header 🌱\n", "Header\n\n"] {
            var value = prefix + "\n"
            var caret = NSRange(location: prefix.utf16.count, length: 0)
            let field = Field(selection: {
                Field.paragraphCaret(caret, count: value.utf16.count, read: {
                    (value as NSString).substring(with: $0)
                }) { true }
            }, count: { value.utf16.count }, text: { (value as NSString).substring(with: $0) },
               select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true })
            let words = "New draft 🪴"
            let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: words))
            XCTAssertEqual(target.range, NSRange(location: prefix.utf16.count, length: words.utf16.count))
            value = prefix + words
            caret.location = value.utf16.count

            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            session.offer(target) { .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test")) }
            let until = ContinuousClock.now.advanced(by: .seconds(2))
            while !session.offersEdit, ContinuousClock.now < until {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(session.offersEdit)
            session.begin(recipient: app, at: .now)
            let claimed = await session.claim()
            let context = try XCTUnwrap(claimed)
            XCTAssertEqual(context.target.previousDictation, words)
            XCTAssertEqual(context.target.range, target.range)
            value = prefix + "New draft 🪻"
            XCTAssertEqual(context.target.check(), .content)
            value = prefix + "New draft "
            caret.location = value.utf16.count
            XCTAssertEqual(context.target.check(), .length)
        }
    }

    func testShortPasteNeverBorrowsTheLastCharacterFromThePrefix() async throws {
        var value = "a"
        var caret = NSRange(location: 1, length: 0)
        let field = Field(selection: { caret }, count: { value.utf16.count },
                          text: { (value as NSString).substring(with: $0) },
                          select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true })
        let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: "ab"))
        value += "b"
        caret.location = 2
        let confirmed = await target.confirmed()
        XCTAssertNil(confirmed)
    }

    func testCodeMirrorRequiresBothOffsetsAndTheExactLeafMarkers() {
        for start in [4, 6, 8] {
            let line = Field.CodeMirrorLine(caret: 3, count: start, markers: 4, index: 1, groups: 2)
            let end = NSRange(location: 9, length: 0)
            let selected = NSRange(location: 3, length: 6)
            func check(_ raw: NSRange, markers: Int = 9, leaf: Int = 6, caret: Bool = false,
                       whole: Bool = false) -> NSRange? {
                line.selection(raw, count: start + 6, markers: markers, leaf: leaf,
                               caretAtEnd: caret, wholeLeaf: whole)
            }
            XCTAssertEqual(check(end, caret: true), NSRange(location: start + 6, length: 0))
            XCTAssertNil(check(end))
            XCTAssertNil(check(end, markers: 8, caret: true))
            XCTAssertNil(check(end, leaf: 5, caret: true))
            XCTAssertNil(check(selected))
            XCTAssertNil(check(NSRange(location: 4, length: 5), whole: true))
            XCTAssertEqual(check(selected, whole: true), NSRange(location: start, length: 6))
            XCTAssertEqual(line.native(NSRange(location: start, length: 6)), selected)
            XCTAssertNil(line.native(NSRange(location: start - 1, length: 6)))
        }
    }

    func testOnlyTheVerifiedWholeLineCanBeSelectedOrRestored() {
        // The blank line is followed by another line. The ending marker
        // must stay before that break, including when cancelling a write.
        let line = Field.CodeMirrorLine(caret: 3, count: 5, markers: 5, index: 1, groups: 3)
        let span = NSRange(location: 3, length: 6)
        let end = NSRange(location: 9, length: 0)
        XCTAssertEqual(line.selection(end, count: 11, markers: 10, leaf: 6,
                                      caretAtEnd: true, wholeLeaf: false), end)
        XCTAssertTrue(line.permits(span, from: end))
        XCTAssertTrue(line.permits(end, from: span))
        XCTAssertFalse(line.permits(span, from: span))
        XCTAssertFalse(line.permits(end, from: NSRange(location: 4, length: 5)))
        XCTAssertFalse(line.permits(NSRange(location: 3, length: 5), from: end))
        XCTAssertFalse(line.permits(NSRange(location: 10, length: 0), from: span))
        XCTAssertFalse(line.permits(end, from: Field.CodeMirrorLine.unmapped))
    }

    func testUnmappedSelectionIsNotAMissingAccessibilityResponse() throws {
        var selected = NSRange(location: 0, length: 0)
        var value = ""
        let field = Field(selection: { selected }, count: { value.utf16.count },
                          text: { (value as NSString).substring(with: $0) },
                          select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true })
        let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: "Sample"))
        value = "Sample"
        selected = Field.CodeMirrorLine.unmapped
        XCTAssertEqual(target.check(), .selection)
        XCTAssertNil(target.afterTyping())
        XCTAssertFalse(target.matches(selected: true))
    }

    func testInlineBreakLeavesOnePlaceholderOutsideTheInsertion() async throws {
        var value = ""
        var caret = NSRange(location: 0, length: 0)
        let field = Field(selection: { caret }, count: { value.utf16.count },
                          text: { (value as NSString).substring(with: $0) },
                          select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true })
        let target = try XCTUnwrap(DropEditTarget(recipient: app, field: field, text: "Foo"))
        value = "Foo\n\n"
        caret.location = 4
        let next = try XCTUnwrap(target.withVerifiedSeparator())
        XCTAssertEqual(next.text, "Foo\n")
        XCTAssertEqual(next.previousDictation, "Foo")
        value = "Foo\nx"
        XCTAssertFalse(next.matches())
        XCTAssertNil(target.afterTyping())
        value = "Foo\n\n"
        caret.length = 1
        XCTAssertNil(target.afterTyping())
        caret.length = 0
        value = "Fox\n\n"
        XCTAssertNil(target.afterTyping())
    }

    func testReadBackOfJustTheAppendedParagraphDoesNotEnableAnAmbiguousSelection() throws {
        let mapping = try XCTUnwrap(Field.Paragraphs(lengths: [3, 3], characters: 7, markers: 6))
        let suffix = NSRange(location: 4, length: 3)
        XCTAssertEqual(mapping.string(suffix) { range in
            XCTAssertEqual(range, NSRange(location: 3, length: 3))
            return "Bar"
        }, "Bar")
        XCTAssertNil(mapping.native(suffix))
    }
}
