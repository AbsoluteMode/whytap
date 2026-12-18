import XCTest
@testable import Sidekey

/// A Drop take keeps the mode and route it started with, so switching the mode
/// in the island mid-take never moves the take to another provider.
@MainActor
final class DropTakeTests: XCTestCase {
    func test_before_the_first_take_the_mode_is_fast_and_no_route_is_held() {
        let take = DropTake()
        XCTAssertEqual(take.mode, .fast)
        XCTAssertEqual(take.feature, .dropFast)
        XCTAssertNil(take.route)
    }

    func test_begin_latches_mode_and_route() {
        let take = DropTake()
        let fast = FeatureRoute(account: .soniox, model: "stt-rt-v4")
        take.begin(mode: .fast, route: fast)
        XCTAssertEqual(take.mode, .fast)
        XCTAssertEqual(take.feature, .dropFast)
        XCTAssertEqual(take.route, fast)

        let smart = FeatureRoute(account: .deepgram, model: "nova-3")
        take.begin(mode: .smart, route: smart)
        XCTAssertEqual(take.mode, .smart)
        XCTAssertEqual(take.feature, .dropSmart)
        XCTAssertEqual(take.route, smart)
    }

    func test_begin_without_a_route_clears_the_previous_one() {
        let take = DropTake()
        take.begin(mode: .fast, route: FeatureRoute(account: .soniox, model: "stt-rt-v4"))
        take.begin(mode: .smart, route: nil)
        XCTAssertEqual(take.mode, .smart)
        XCTAssertNil(take.route)
    }

    func testSleepPreservesEachParkedRetryUntilCloseOrNewTake() throws {
        let paste = try XCTUnwrap(DropPasteRetry.make(
            from: .init(pasted: false, refusal: .targetNotInFront, target: nil),
            text: "A", rawTranscript: "A", formatting: .plain))
        let pending: [DropTake.Retry] = [
            .audio(Data([1]), app: "First", pid: 1),
            .processing(.init(rawText: "A", targetApp: "First", targetPID: 1, mode: .smart)),
            .paste(paste.retry)
        ]
        for retry in pending {
            let take = DropTake()
            take.begin(mode: .smart, route: FeatureRoute(account: .openAI, model: "gpt-live-transcribe"))
            take.pendingRetry = retry
            XCTAssertEqual(take.pauseForSleep(phase: .deliveryFailed), .deliveryFailed)
            XCTAssertNotNil(take.pendingRetry)
            take.invalidate()
            XCTAssertNil(take.pendingRetry)
            XCTAssertEqual(take.pauseForSleep(phase: .idle), .idle)

            take.pendingRetry = retry
            let generation = take.generation
            take.retryInFlight = true
            XCTAssertEqual(take.pauseForSleep(phase: .finishing), .deliveryFailed)
            XCTAssertFalse(take.retryInFlight)
            take.begin(mode: .fast, route: FeatureRoute(account: .deepgram, model: "nova-3"))
            XCTAssertNil(take.pendingRetry)
            take.pendingRetry = .audio(Data([2]), app: "Second", pid: 2)
            take.retryInFlight = true
            take.finishRetry(generation: generation, phase: .idle)
            XCTAssertTrue(take.retryInFlight)
            guard case .audio(let bytes, let app, let pid) = take.pendingRetry else {
                return XCTFail("Only the second recording can own Retry")
            }
            XCTAssertEqual(bytes, Data([2]))
            XCTAssertEqual(app, "Second")
            XCTAssertEqual(pid, 2)
            take.finishRetry(generation: take.generation, phase: .deliveryFailed)
            XCTAssertFalse(take.retryInFlight)
            XCTAssertNotNil(take.pendingRetry)
            take.finishRetry(generation: take.generation, phase: .idle)
            XCTAssertNil(take.pendingRetry)
        }
    }
}
