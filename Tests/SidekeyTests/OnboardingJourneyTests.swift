import XCTest
@testable import Sidekey

/// The way through the onboarding as a person meets it: which steps they see
/// for what they already had and what they choose, Back, the progress bar and
/// the automatic move after a success.
@MainActor
final class OnboardingJourneyTests: XCTestCase {
    private func steps(_ start: OnboardingStart = .cleanMac, _ progress: OnboardingProgress = .init()) -> [OnboardingStep] {
        OnboardingJourney.steps(start: start, progress: progress)
    }

    // MARK: - Which steps

    func testCleanMacWaitsForSourceBeforeAskingForAKey() {
        XCTAssertEqual(steps(), [.language, .source, .keyboard, .microphone, .smartEdit, .thanks])
    }

    func testOnThisMacGoesStraightToPermissionsAndBringsTryDrop() {
        let local = steps(.cleanMac, OnboardingProgress(source: .onThisMac, speechExpected: true))
        XCTAssertEqual(local, [.language, .source, .keyboard, .microphone, .tryDrop, .smartEdit, .thanks])
    }

    func testYourKeyAddsOnlyTheSpeechKeyBeforePermissions() {
        let api = steps(.cleanMac, OnboardingProgress(source: .yourKey))
        XCTAssertEqual(api, [.language, .source, .speechKey, .keyboard, .microphone, .smartEdit, .thanks])
    }

    func testWithoutLocalSpeechThereIsNoSourceChoice() {
        var intel = OnboardingStart.cleanMac
        intel.onDeviceSupported = false
        XCTAssertEqual(steps(intel), [.language, .speechKey, .keyboard, .microphone, .smartEdit, .thanks])
    }

    func testLanguageModelKeyOnlyFollowsAnExplicitChoiceWhenUnconfigured() {
        var progress = OnboardingProgress(source: .onThisMac, speechExpected: true)
        let withoutKey = steps(.cleanMac, progress)
        XCTAssertEqual(OnboardingJourney.next(after: .smartEdit, in: withoutKey), .thanks)
        progress.wantsLanguageModel = true
        let withKey = steps(.cleanMac, progress)
        XCTAssertEqual(Array(withKey.suffix(4)), [.tryDrop, .smartEdit, .llmKey, .thanks])
        XCTAssertEqual(OnboardingJourney.previous(before: .llmKey, in: withKey), .smartEdit)
        XCTAssertEqual(OnboardingJourney.previous(before: .thanks, in: withKey), .llmKey)
        var ready = OnboardingStart.cleanMac
        ready.llmReady = true
        XCTAssertEqual(steps(ready, progress), withoutKey)
        progress.wantsLanguageModel = false
        let revised = steps(.cleanMac, progress)
        XCTAssertEqual(OnboardingJourney.next(after: .llmKey, in: revised), .thanks)
        XCTAssertEqual(OnboardingJourney.previous(before: .thanks, in: revised), .smartEdit)
    }

    func testInputMonitoringOnlyWhenTheShortcutAsksForIt() {
        XCTAssertFalse(steps().contains(.inputMonitoring))
        let needed = steps(.cleanMac, OnboardingProgress(needsInputMonitoring: true, speechExpected: true))
        XCTAssertEqual(OnboardingJourney.next(after: .microphone, in: needed), .inputMonitoring)
        XCTAssertEqual(OnboardingJourney.next(after: .inputMonitoring, in: needed), .tryDrop)
    }

    func testEverythingDoneBeforeShowsOnlyTheTour() {
        let done = OnboardingStart(speechReady: true, llmReady: true, languageChosen: true,
                                   keyboardGranted: true, microphoneGranted: true)
        XCTAssertEqual(steps(done), [.tryDrop, .smartEdit, .thanks])
        let recovered = steps(done, OnboardingProgress(permissionsMissing: true))
        XCTAssertEqual(recovered, [.keyboard, .microphone, .tryDrop, .smartEdit, .thanks])
    }

    func testTryDropNeedsSpeechOnTheWay() {
        XCTAssertFalse(steps(.cleanMac, OnboardingProgress(source: .yourKey)).contains(.tryDrop))
        XCTAssertTrue(steps(.cleanMac, OnboardingProgress(source: .yourKey, speechExpected: true)).contains(.tryDrop))
    }

    // MARK: - Next and Back

    func testNextAndBackWalkTheSameList() {
        var progress = OnboardingProgress(source: .yourKey, needsInputMonitoring: true, speechExpected: true)
        progress.wantsLanguageModel = true
        let way = steps(.cleanMac, progress)
        var forward: [OnboardingStep] = [way[0]]
        while let next = OnboardingJourney.next(after: forward.last!, in: way) { forward.append(next) }
        XCTAssertEqual(forward, way)
        var backward: [OnboardingStep] = [way.last!]
        while let previous = OnboardingJourney.previous(before: backward.last!, in: way) { backward.append(previous) }
        XCTAssertEqual(backward, way.reversed())
        XCTAssertNil(OnboardingJourney.previous(before: way[0], in: way), "the first step has no Back")
    }

    func testAStepAChoiceRemovedContinuesFromItsPlace() {
        // On the speech key step the person goes Back and picks On this Mac:
        // the speech key step leaves the way.
        let local = steps(.cleanMac, OnboardingProgress(source: .onThisMac, speechExpected: true))
        XCTAssertEqual(OnboardingJourney.next(after: .speechKey, in: local), .keyboard)
        XCTAssertEqual(OnboardingJourney.previous(before: .speechKey, in: local), .source)
    }

    // MARK: - Progress bar

    func testTheBarRunsFromEmptyToFull() {
        let way = steps()
        XCTAssertEqual(OnboardingJourney.fraction(at: way.first!, in: way), 0)
        XCTAssertEqual(OnboardingJourney.fraction(at: way.last!, in: way), 1)
        let values = way.map { OnboardingJourney.fraction(at: $0, in: way) }
        XCTAssertEqual(values, values.sorted(), "the bar never goes back while moving forward")
    }

    // MARK: - Segments

    func testSegmentsAreHonestAboutWhatWasDoneSkippedOrUnnecessary() {
        var start = OnboardingStart.cleanMac
        start.keyboardGranted = true
        let progress = OnboardingProgress(source: .onThisMac, speechExpected: true)
        let segments = OnboardingJourney.segments(start: start, progress: progress, current: .microphone,
                                                  done: [.language, .source])
        func state(_ step: OnboardingStep) -> OnboardingSegmentState? { segments.first { $0.step == step }?.state }
        XCTAssertEqual(segments.map(\.step), [.language, .source, .keyboard, .microphone, .tryDrop, .smartEdit, .thanks])
        XCTAssertEqual(state(.source), .completed)
        XCTAssertEqual(state(.language), .completed)
        XCTAssertEqual(state(.keyboard), .completed, "granted before the window opened")
        XCTAssertEqual(state(.microphone), .current)
        XCTAssertEqual(state(.tryDrop), .upcoming)
    }

    func testTryDropIsUpcomingBeforeSourceChoiceAndBypassedWhenSkipped() {
        func tryDropState(_ progress: OnboardingProgress, at current: OnboardingStep) -> OnboardingSegmentState? {
            OnboardingJourney.segments(start: .cleanMac, progress: progress, current: current, done: [])
                .first { $0.step == .tryDrop }?.state
        }
        XCTAssertEqual(tryDropState(.init(), at: .source), .upcoming)
        XCTAssertEqual(tryDropState(.init(source: .yourKey), at: .smartEdit), .bypassed)
        XCTAssertEqual(tryDropState(.init(source: .yourKey, speechExpected: true), at: .smartEdit), .bypassed)
    }

    func testSegmentsAddOnlyTheConditionalStepsThatAreOnTheWay() {
        var progress = OnboardingProgress()
        func segmentSteps() -> [OnboardingStep] {
            OnboardingJourney.segments(start: .cleanMac, progress: progress, current: .language, done: []).map(\.step)
        }
        XCTAssertEqual(segmentSteps(), [.language, .source, .keyboard, .microphone, .tryDrop, .smartEdit, .thanks])
        progress.source = .yourKey
        progress.needsInputMonitoring = true
        progress.speechExpected = true
        progress.wantsLanguageModel = true
        XCTAssertEqual(segmentSteps(), [.language, .source, .speechKey, .keyboard, .microphone, .inputMonitoring,
                                        .tryDrop, .smartEdit, .llmKey, .thanks])
    }

    func testSmartEditAndFinishWaitForTheUser() {
        XCTAssertEqual(OnboardingStep.source.dwell, 0.62)
        XCTAssertEqual(OnboardingStep.speechKey.dwell, 1.15, "the padlock opens and settles before the move")
        XCTAssertEqual(OnboardingStep.llmKey.dwell, 1.15, "the language model key has the same padlock")
        XCTAssertNil(OnboardingStep.tryDrop.dwell, "Keep the take visible until Continue or Try again")
        for step in [OnboardingStep.smartEdit, .thanks] {
            XCTAssertNil(step.dwell, "\(step) waits for Continue: no timer")
        }
    }

    // MARK: - Dwell latch

    func testTheDwellMovesOnOnceUnlessHeld() async throws {
        let gate = Gate()
        let dwell = OnboardingDwellController(wait: { _ in await gate.wait() }, reduceMotion: { false })
        var moves = 0
        dwell.schedule(0.78, next: "Language") { moves += 1 }
        XCTAssertEqual(dwell.state, .counting(next: "Language", progress: 0))
        try await waitUntil { gate.count > 0 }
        gate.open()
        try await waitUntil { moves == 1 }
        XCTAssertEqual(dwell.state, .idle)
    }

    func testHoldingStopsTheMoveUntilThePointerLeaves() async throws {
        let gate = Gate()
        let dwell = OnboardingDwellController(wait: { _ in await gate.wait() }, reduceMotion: { false })
        var moves = 0
        dwell.schedule(0.78, next: "Language") { moves += 1 }
        try await waitUntil { gate.count > 0 }
        dwell.latch()
        XCTAssertTrue(dwell.isLatched)
        gate.open()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(moves, 0, "held: no move however long")
        dwell.resume()
        try await waitUntil { gate.count > 0 }
        gate.open()
        try await waitUntil { moves == 1 }
    }

    func testReturnGoesOnAtOnceAndReviewNeverMovesByItself() async throws {
        let dwell = OnboardingDwellController(wait: { _ in }, reduceMotion: { false })
        var moves = 0
        dwell.review(next: "Language") { moves += 1 }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(moves, 0)
        XCTAssertEqual(dwell.state, .reviewing(next: "Language"))
        dwell.commitNow()
        XCTAssertEqual(moves, 1)
        dwell.commitNow()
        XCTAssertEqual(moves, 1, "nothing pending after the move")
    }

    func testCancelledDwellNeverMoves() async throws {
        let gate = Gate()
        let dwell = OnboardingDwellController(wait: { _ in await gate.wait() }, reduceMotion: { false })
        var moves = 0
        dwell.schedule(0.78, next: "Language") { moves += 1 }
        try await waitUntil { gate.count > 0 }
        dwell.cancel() // Back
        gate.open()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(moves, 0)
    }

    func testOptionalAndInformationalSteps() {
        var progress = OnboardingProgress(source: .yourKey, needsInputMonitoring: true, speechExpected: true)
        progress.wantsLanguageModel = true
        let way = steps(.cleanMac, progress)
        XCTAssertEqual(way.filter(\.isOptional), [.tryDrop, .llmKey])
        XCTAssertEqual(way.filter(\.isInformational), [.smartEdit, .thanks])
    }

    // MARK: - Helpers

    @MainActor
    private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var count: Int { waiting.count }
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func open() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "Condition never became true", file: file, line: line)
    }
}
