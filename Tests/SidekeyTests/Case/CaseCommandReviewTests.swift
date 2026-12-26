import AppKit
import WhytapCaseKit
import XCTest
@testable import Sidekey

final class CaseCommandReviewTests: XCTestCase {
    func test_exact_case_sensitive_names_across_unicode_and_line_breaks() {
        let input = "😀 \"$ALPHA\"\r\nALPHA_ID αALPHA | \u{0410}LPHA\nALPHAβ alpha ; $BETA\r${ALPHA}\u{2028}ALPHA_2"
        let document = CaseCommandMentions(command: input, keyNames: ["ALPHA", "BETA", "ALPHA", "ALPHA_2"])
        XCTAssertEqual(document.text, input)
        XCTAssertEqual(document.matches.map(\.name), ["ALPHA", "BETA", "ALPHA", "ALPHA_2"])
        XCTAssertEqual(document.matches.map(\.line), [1, 3, 4, 5])
        for match in document.matches {
            XCTAssertEqual((input as NSString).substring(with: match.range), match.name)
        }
        XCTAssertEqual(document.lineStarts.count, 5)
        let similar = CaseCommandMentions(command: "$KEY $KEY", keyNames: ["KEY"])
        XCTAssertEqual(similar.matches.map(\.range), [NSRange(location: 6, length: 3)])
    }

    func test_no_matching_name_or_external_file_assumption() {
        let input = #"python3 report.py --name "ALPHA_2""#
        XCTAssertTrue(CaseCommandMentions(command: input, keyNames: ["ALPHA"]).matches.isEmpty)
        XCTAssertTrue(CaseCommandMentions(command: input, keyNames: []).matches.isEmpty)
    }

    @MainActor
    func test_literal_source_and_no_links_in_read_only_view() throws {
        _ = NSApplication.shared
        let input = "[ALPHA](https://example.invalid/)\r\n<b>literal</b> 🫧\n\t\"$BETA\" \\$"
        let document = CaseCommandMentions(command: input, keyNames: ["ALPHA", "BETA"])
        let code = CaseCommandTextView(usingTextLayoutManager: false)
        code.configure(document)
        XCTAssertEqual(Array(code.string.utf8), Array(input.utf8))
        XCTAssertFalse(code.isEditable)
        let storage = try XCTUnwrap(code.textStorage)
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { link, _, _ in
            XCTAssertNil(link)
        }
    }

    @MainActor
    func test_bounded_scroll_to_exact_matches_in_large_broker_requests() async throws {
        _ = NSApplication.shared
        let multiline = "👋\n$ALPHA\n" + String(repeating: "  0,\n", count: 4_997)
            + #""BETA""# + "\n" + String(repeating: "  1,\n", count: 4_999) + "$ALPHA"
        let oneLine = "demo " + String(repeating: "w", count: 52_000) + " $BETA"
        for input in [multiline, oneLine] {
            let names = ["ALPHA", "BETA"]
            let message = CaseBrokerRequest.resolveRun(project: "Demo", only: names, command: input, cwd: "/tmp")
            let wire = try CaseBrokerCodec.encodeLine(message)
            XCTAssertLessThanOrEqual(wire.count - 1, 65_536)
            let document = CaseCommandMentions(command: input, keyNames: names)
            XCTAssertEqual(document.matches.map(\.line), input == multiline ? [2, 5_000, 10_000] : [1])
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 220, height: 152))
            let code = CaseCommandTextView(usingTextLayoutManager: false)
            scroll.documentView = code
            code.configure(document)
            let height = code.height(for: scroll.contentSize.width)
            XCTAssertGreaterThan(height, scroll.contentSize.height)
            let layout = try XCTUnwrap(code.layoutManager)
            let container = try XCTUnwrap(code.textContainer)
            for index in input == multiline ? [0, 1, 2, 0, 2] : [0] {
                code.reveal(index)
                try await Task.sleep(for: .milliseconds(10))
                let match = document.matches[index]
                let glyphs = layout.glyphRange(forCharacterRange: match.range, actualCharacterRange: nil)
                let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
                XCTAssertTrue(scroll.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(rect))
                XCTAssertEqual(code.height(for: scroll.contentSize.width), height)
                XCTAssertEqual(code.string, input)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
                let offset = scroll.documentVisibleRect.origin
                code.reveal(index)
                try await Task.sleep(for: .milliseconds(10))
                XCTAssertEqual(scroll.documentVisibleRect.origin, offset, "Updates must respect manual scrolling")
            }
        }
    }
}
