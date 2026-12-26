import OSLog
import XCTest
@testable import Sidekey

@MainActor
final class DropEditVerificationTests: XCTestCase {
    private let recipient = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")
    private let route = DropEditRequest.Route(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))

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
