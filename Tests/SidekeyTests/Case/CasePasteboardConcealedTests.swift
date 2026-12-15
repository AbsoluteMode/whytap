import AppKit
import XCTest
@testable import Sidekey

/// A key copied from Case is a secret: it carries the concealed marker, so
/// Whytap's History never records it.
@MainActor
final class CasePasteboardConcealedTests: XCTestCase {
    func testACopiedKeyIsMarkedConcealedAndStillPastes() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        SystemCasePasteboard(pasteboard: board).writeString("value-under-test")
        XCTAssertEqual(board.string(forType: .string), "value-under-test")
        XCTAssertTrue(board.types?.contains(SystemCasePasteboard.concealedMarker) ?? false)
    }

    func testHistoryTreatsACopiedKeyAsExcluded() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        SystemCasePasteboard(pasteboard: board).writeString("value-under-test")
        XCTAssertTrue(ClipboardWatcher.exclusionMarkers(in: board).contains(.concealed))
    }

    func testANewCopyReplacesThePreviousOne() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = SystemCasePasteboard(pasteboard: board)
        writer.writeString("first")
        writer.writeString("second")
        XCTAssertEqual(board.pasteboardItems?.count, 1)
        XCTAssertEqual(board.string(forType: .string), "second")
    }
}
