import OSLog
import XCTest
@testable import Sidekey

@MainActor
final class DropEditVerificationTests: XCTestCase {
    private let recipient = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")
    private let route = DropEditRequest.Route(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))

    func testBlankMarkerAccountsForOnlyTheInitialPlaceholder() async throws {
        for tail in [1, 15] {
            var length = tail
            var selection = NSRange(location: 0, length: 0)
            let words = "Draft 🎧"
            let span = NSRange(location: 0, length: words.utf16.count)
            var pasted = false
            var proofs = 0
            var focused = true
            var visible = words
            let field = DropEditTarget.Field(
                selection: { selection }, count: { length }, text: { range in
                    if !pasted {
                        XCTAssertEqual(tail, 1, "Never fetch a whole apparent placeholder")
                        return ""
                    }
                    XCTAssertEqual(range, span)
                    return visible
                }, select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { focused },
                blankMarker: { caret, count in
                    XCTAssertFalse(pasted)
                    XCTAssertEqual(caret, 0)
                    XCTAssertEqual(count, tail)
                    proofs += 1
                    return .empty(placeholderLength: tail == 1 ? nil : 15)
                })
            let original = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: words))
            pasted = true
            length = span.length
            selection.location = length
            let probe = DropEditDiagnostics.PasteProbe()
            let confirmed = await original.confirmed(probe: probe)
            let target = try XCTUnwrap(confirmed)
            XCTAssertEqual(target.range, span)
            XCTAssertEqual(target.check(), .ready)
            XCTAssertEqual(probe.attempts, 2)
            XCTAssertEqual(probe.start, 0)
            XCTAssertEqual(probe.tail, tail)
            XCTAssertEqual(probe.placeholder, .marker)
            length += tail
            XCTAssertEqual(target.check(), .length)
            length = span.length
            selection.location -= 1
            XCTAssertEqual(target.check(), .selection)
            selection.location += 1
            visible = "Draft 🎤"
            XCTAssertEqual(target.check(), .content)
            focused = false
            XCTAssertEqual(target.check(), .focus)
            XCTAssertEqual(proofs, 1)
        }
    }

    func testLastBlankGroupCanConsumeOneBreakWithoutBorrowingThePrefix() async throws {
        let offset = 49
        let words = "Meeting 📆"
        var selection = NSRange(location: offset, length: 0)
        var count = offset + 1
        let span = NSRange(location: offset, length: words.utf16.count)
        let field = DropEditTarget.Field(
            selection: { selection }, count: { count }, text: { range in
                if range == NSRange(location: offset - 1, length: 2) { return "a\n" }
                XCTAssertEqual(range, span)
                return words
            }, select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true },
            blankMarker: { caret, size in
                XCTAssertEqual(caret, offset)
                XCTAssertEqual(size, offset + 1)
                return .lastLineBreak
            })
        let original = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: words))
        count = NSMaxRange(span)
        selection.location = count
        let probe = DropEditDiagnostics.PasteProbe()
        let confirmed = await original.confirmed(probe: probe)
        XCTAssertEqual(confirmed?.range, span)
        XCTAssertEqual(confirmed?.previousDictation, words)
        XCTAssertEqual(probe.start, offset)
        XCTAssertEqual(probe.tail, 1)
        XCTAssertEqual(probe.placeholder, .marker)
        selection = span
        XCTAssertEqual(confirmed?.check(selected: true), .ready)
    }

    func testTransientMatchingReadCannotHideAChangedTrailingCharacterOrCaret() async throws {
        let probe = DropEditDiagnostics.PasteProbe()
        let field = DropEditTarget.Field(
            selection: {
                NSRange(location: probe.attempts == 0 ? 0 : probe.attempts == 4 ? 2 : 3, length: 0)
            },
            count: { probe.attempts == 0 ? 1 : probe.attempts == 2 ? 4 : 3 },
            text: { range in
                if probe.attempts == 0 { return "" }
                if range.location == 3 { return "x" }
                return "abc"
            },
            select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true },
            blankMarker: { _, _ in .empty(placeholderLength: 1) })
        let initial = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: "abc"))
        let confirmed = await initial.confirmed(probe: probe)
        XCTAssertTrue(confirmed?.matches() == true)
        XCTAssertEqual(probe.attempts, 6)
    }

    func testLengthDeltaCannotAuthorizeAReplacementOnItsOwn() async throws {
        typealias Marker = DropEditTarget.Field.BlankMarker
        let cases: [(Int, Int, String?, Marker?)] = [
            (0, 1, "x", .empty(placeholderLength: 1)),
            (0, 15, nil, nil), (0, 15, nil, .empty(placeholderLength: 14)),
            (4, 1, "a\n", nil), (4, 1, "ab", .lastLineBreak),
            (4, 15, nil, .empty(placeholderLength: 15))
        ]
        for (start, tail, suffix, marker) in cases {
            var location = start
            var count = start + tail
            let field = DropEditTarget.Field(
                selection: { NSRange(location: location, length: 0) },
                count: { count }, text: { _ in
                    XCTAssertEqual(location, start, "An unexplained length must stop before reading the draft")
                    return suffix
                }, select: { _ in XCTFail(); return false }, bounds: { _ in nil }, focused: { true },
                blankMarker: { _, _ in marker })
            let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: "abc"))
            location += 3
            count = location
            let probe = DropEditDiagnostics.PasteProbe()
            let confirmed = await target.confirmed(probe: probe)
            XCTAssertNil(confirmed)
            XCTAssertEqual(probe.lengthDelta, -tail)
            XCTAssertEqual(probe.caretDelta, 0)
            XCTAssertEqual(probe.placeholder, .none)
        }
    }

    func testUnconfirmedOfferUsesOnlyTheOriginalVerificationReads() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let probe = DropEditDiagnostics.PasteProbe()
        var reads = 0
        var counts = 0
        var selections = 0
        let field = DropEditTarget.Field(
            selection: {
                selections += 1
                return reads <= 1 ? NSRange(location: 0, length: 0) : NSRange(location: 73, length: 2)
            },
            count: { counts += 1; return reads <= 1 ? 0 : 76 },
            text: { _ in XCTFail("Length mismatch needs no field text"); return nil },
            select: { _ in XCTFail("Verification cannot write"); return false },
            bounds: { _ in nil }, focused: { true }, readFocus: { reads += 1; return true })
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field,
                                                  text: String(repeating: "x", count: 75)))
        counts = 0
        selections = 0
        var reports = [DropEditSession.Verification]()
        session.offer(target, probe: probe, verification: { reports.append($0) }) { self.route }
        session.begin(recipient: recipient, at: .now)
        let result = await session.claim()
        XCTAssertNil(result)
        XCTAssertFalse(session.offersEdit)
        XCTAssertEqual(reports, [.unconfirmed])
        XCTAssertEqual(probe.first, .empty)
        XCTAssertEqual(probe.last, .length)
        XCTAssertEqual(probe.attempts, 12)
        XCTAssertEqual(probe.lengthDelta, 1)
        XCTAssertEqual(probe.caretDelta, -2)
        XCTAssertEqual(probe.selectionLength, 2)
        XCTAssertEqual(reads, 12)
        XCTAssertEqual(counts, 12)
        XCTAssertEqual(selections, 12)
        probe.logFailure(turnID: "B39A1684-9201-40D8-B944-30A9AF26CD3A",
                         log: OSLog(subsystem: "com.rootwise.sidekey.tests", category: "paste-verification"))
    }

    func testLostReadDoesNotReuseEarlierSelection() async throws {
        var reads = 0
        let field = DropEditTarget.Field(
            selection: { reads <= 1 ? NSRange(location: 0, length: 0) : nil },
            count: { reads == 0 ? 0 : 2 }, text: { _ in nil }, select: { _ in false },
            bounds: { _ in nil }, focused: { true }, readFocus: { reads += 1; return true })
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: "🎧"))
        let probe = DropEditDiagnostics.PasteProbe()
        let result = await target.confirmed(probe: probe)
        XCTAssertNil(result)
        XCTAssertEqual(probe.first, .selection)
        XCTAssertEqual(probe.last, .unreadable)
        XCTAssertNil(probe.lengthDelta)
        XCTAssertNil(probe.caretDelta)
        XCTAssertNil(probe.selectionLength)
    }

    func testLateTextStillConfirmsAndTheProbeStopsWithTheOffer() async throws {
        var reads = 0
        var length = 2
        let field = DropEditTarget.Field(
            selection: { NSRange(location: reads == 0 ? 0 : 2, length: 0) },
            count: { reads == 0 ? 0 : length }, text: { _ in reads == 1 ? "ab" : "🎧" },
            select: { _ in false }, bounds: { _ in nil }, focused: { true },
            readFocus: { reads += 1; return true })
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: "🎧"))
        let probe = DropEditDiagnostics.PasteProbe()
        let result = await target.confirmed(probe: probe)
        let verified = try XCTUnwrap(result)
        XCTAssertEqual(probe.first, .content)
        XCTAssertEqual(probe.last, .ready)
        XCTAssertEqual(probe.attempts, 2)
        XCTAssertEqual(reads, 2)
        length += 1
        XCTAssertEqual(verified.check(), .length)
        XCTAssertEqual(probe.lengthDelta, 0)
        XCTAssertEqual(probe.attempts, 2)
    }

    func testCancelledOfferAndMissingRouteDoNotReportPasteFailures() async throws {
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let field = DropEditTarget.Field(
            selection: { NSRange(location: 0, length: 0) }, count: { 0 },
            text: { _ in nil }, select: { _ in false }, bounds: { _ in nil }, focused: { true })
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: "abc"))
        let cancelled = DropEditDiagnostics.PasteProbe()
        let missing = DropEditDiagnostics.PasteProbe()
        var reports = [DropEditSession.Verification]()
        session.offer(target, probe: cancelled, verification: { reports.append($0) }) { self.route }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while cancelled.attempts == 0 && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertGreaterThan(cancelled.attempts, 0)
        session.offer(target, probe: missing, verification: { reports.append($0) }) { nil }
        session.begin(recipient: recipient, at: .now)
        let result = await session.claim()
        XCTAssertNil(result)
        XCTAssertEqual(reports, [.noRoute])
        XCTAssertEqual(missing.attempts, 0)
    }
}
