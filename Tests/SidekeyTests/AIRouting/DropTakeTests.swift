import XCTest
@testable import Sidekey

/// Text processing can change during capture. Audio always stays on the
/// feature and provider that started the recording.
@MainActor
final class DropTakeTests: XCTestCase {
    func test_before_the_first_take_the_mode_is_fast_and_no_route_is_held() {
        let take = DropTake()
        XCTAssertEqual(take.outputMode, .fast)
        XCTAssertEqual(take.feature, .dropFast)
        XCTAssertNil(take.route)
    }

    func test_begin_sets_output_mode_and_latches_speech_feature_and_route() {
        let take = DropTake()
        let fast = FeatureRoute(account: .soniox, model: "stt-rt-v4")
        take.begin(mode: .fast, route: fast)
        XCTAssertEqual(take.outputMode, .fast)
        XCTAssertEqual(take.feature, .dropFast)
        XCTAssertEqual(take.route, fast)

        let smart = FeatureRoute(account: .deepgram, model: "nova-3")
        take.begin(mode: .smart, route: smart)
        XCTAssertEqual(take.outputMode, .smart)
        XCTAssertEqual(take.feature, .dropSmart)
        XCTAssertEqual(take.route, smart)
    }

    func test_begin_without_a_route_clears_the_previous_one() {
        let take = DropTake()
        take.begin(mode: .fast, route: FeatureRoute(account: .soniox, model: "stt-rt-v4"))
        take.begin(mode: .smart, route: nil)
        XCTAssertEqual(take.outputMode, .smart)
        XCTAssertNil(take.route)
    }

    func testFastToSmartHotkeyProcessesEntireTakeWithoutMovingAudio() async throws {
        let suite = "drop.mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesCache(defaults: defaults)
        let take = DropTake()
        let speech = FeatureRoute(account: .soniox, model: "stt-rt-v4")
        take.begin(mode: preferences.currentMode, route: speech)
        let generation = take.generation

        let shown = AppDelegate.toggleDropMode(from: .hotkey, preferences: preferences, recording: take)
        XCTAssertEqual(shown, .smart)
        XCTAssertEqual(preferences.currentMode, shown)
        XCTAssertEqual(take.outputMode, shown)
        XCTAssertEqual(take.feature, .dropFast)
        XCTAssertEqual(take.route, speech)
        XCTAssertEqual(take.generation, generation)

        // Stop has been requested. A switch before the transcript arrives
        // changes the next take, even if audio recovery or Retry is needed.
        take.pendingRetry = .audio(Data([1]), app: "Notes", pid: 1)
        XCTAssertEqual(AppDelegate.toggleDropMode(from: .hotkey, preferences: preferences, recording: nil), .fast)
        XCTAssertEqual(take.outputMode, .smart)
        var calls = 0
        let text = try await DropOutputPolicy(mode: take.outputMode).prepare(
            rawText: "first apples second pears", fillerTerms: []
        ) {
            calls += 1
            return "1. Apples\n2. Pears"
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(text, "1. Apples\n2. Pears")
        take.begin(mode: preferences.currentMode, route: speech)
        XCTAssertEqual(take.outputMode, .fast)
        XCTAssertNil(take.pendingRetry)
    }

    func testLastManualSwitchWinsAndSmartToFastSkipsCleanup() async throws {
        let suite = "drop.mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesCache(defaults: defaults)
        preferences.setMode(.smart)
        let take = DropTake()
        let speech = FeatureRoute(account: .deepgram, model: "nova-3")
        take.begin(mode: preferences.currentMode, route: speech)
        for source in [DropModeSource.island, .settings, .hotkey] {
            let shown = AppDelegate.toggleDropMode(from: source, preferences: preferences, recording: take)
            XCTAssertEqual(take.outputMode, shown)
            XCTAssertEqual(preferences.currentMode, shown)
        }
        XCTAssertEqual(take.feature, .dropSmart)
        XCTAssertEqual(take.route, speech)
        XCTAssertEqual(take.outputMode, .fast)

        // A background preference write is not a request to process this text.
        preferences.setMode(.smart, source: .appControl)
        let text = try await DropOutputPolicy(mode: take.outputMode).prepare(
            rawText: "Already typed", fillerTerms: []
        ) {
            XCTFail("An ordinary Fast take must skip cleanup")
            return "Changed"
        }
        XCTAssertEqual(text, "Already typed")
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
