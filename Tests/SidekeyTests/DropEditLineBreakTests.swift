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
            selection: { Field.paragraphCaret(caret, count: value.utf16.count) { inLastParagraph } },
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
