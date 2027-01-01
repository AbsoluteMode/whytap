import XCTest
@testable import Sidekey

/// Drop and a Live task at the same time. The words of a Drop take go into a
/// text field, so they must neither reach the Agent nor stop its work.
// WHY: .project-docs/decisions/2026-12-27-dictate-during-reply.md
@MainActor
final class LiveDictationTests: XCTestCase {
    private var savedPhase = AppPhase.idle
    private var savedAgent = AgentPhase.idle

    override func setUp() async throws {
        savedPhase = AppState.shared.phase
        savedAgent = AppState.shared.agentPhase
        AppState.shared.phase = .idle
        AppState.shared.agentPhase = .idle
    }

    override func tearDown() async throws {
        AppState.shared.phase = savedPhase
        AppState.shared.agentPhase = savedAgent
    }

    private func wait(_ description: String, until ready: () -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<800 {
            if ready() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out waiting for " + description, file: file, line: line)
    }

    private func session(_ mic: LiveFixtures) -> AgentLiveSession {
        let live = mic.session()
        live.observeDictation(AppState.shared.$phase.eraseToAnyPublisher())
        return live
    }

    private func drop(_ phase: AppPhase, _ mic: LiveFixtures) {
        mic.ready = phase != .recording
        AppState.shared.phase = phase
    }

    func testDictatingIntoAFieldKeepsTheRunningAnswerAndNextHoldContinuesIt() async throws {
        let mic = LiveFixtures(), live = session(mic)
        defer { live.stop() }
        live.beginHold()
        await wait("microphone") { mic.output != nil }
        mic.begin()
        live.endHold()
        await wait("job") { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let session = live.session

        for phase in [AppPhase.transcribing, .recording, .transcribing, .verifying, .inserting, .idle] {
            drop(phase, mic)
            XCTAssertTrue(token.current, "\(phase) must not stop the answer")
        }
        XCTAssertTrue(mic.cancelled.isEmpty)
        XCTAssertEqual(live.session, session)
        XCTAssertEqual(mic.micOpens, 1, "Drop's own take must not reopen the Agent's microphone")

        mic.next = "И коротко"
        live.beginHold()
        await wait("second microphone") { mic.output != nil }
        mic.begin()
        live.endHold()
        await wait("follow-up") { token.hasAddition }
        XCTAssertEqual(token.takeAddition(), "И коротко")
        live.complete(token.id)
        XCTAssertFalse(live.active)
        XCTAssertEqual(mic.heard.count, 1)
    }

    func testDropTakesTheMicrophoneAndNeverSendsItsWordsToTheAgent() async throws {
        let mic = LiveFixtures(), live = session(mic)
        defer { live.stop() }
        live.beginHold()
        await wait("microphone") { mic.output != nil }
        mic.begin()
        mic.end()
        await wait("job") { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        // Still holding the Agent key and in the middle of another phrase.
        mic.next = "Недосказанная фраза"
        mic.begin()
        await wait("second phrase") { live.phase == .hearing }

        drop(.recording, mic)
        XCTAssertNil(mic.output, "One microphone owner at a time")
        XCTAssertFalse(live.held)
        XCTAssertFalse(token.speaking)
        XCTAssertTrue(token.current)
        XCTAssertEqual(live.partial, "")
        // The key is still down or pressed again while Drop records.
        live.beginHold()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(mic.micOpens, 1)
        XCTAssertFalse(live.held)

        drop(.idle, mic)
        XCTAssertFalse(token.hasAddition)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertTrue(mic.cancelled.isEmpty)
        live.complete(token.id)
        XCTAssertFalse(live.active)
    }

    func testAFinishedPhraseStillStartsWhenDropBeginsDuringRecognition() async throws {
        let mic = LiveFixtures(), voice = SlowVoice()
        let live = AgentLiveSession(ports: .init(microphone: { mic }, permission: { true }, build: { _ in voice },
            ready: { true }, submit: { mic.heard.append(($0, $1, $2)) }, activity: { _ in }))
        live.observeDictation(AppState.shared.$phase.eraseToAnyPublisher())
        defer { live.stop() }
        live.beginHold()
        await wait("microphone") { mic.output != nil }
        mic.begin()
        live.endHold()
        await wait("recognition") { live.phase == .transcribing && voice.ended }
        drop(.recording, mic)
        XCTAssertTrue(live.active)
        voice.finish("Открой Заметки")
        await wait("command") { mic.heard.count == 1 }
        XCTAssertEqual(mic.heard.first?.0, "Открой Заметки")
        XCTAssertNotNil(live.job)
    }

    func testTimeSpentDictatingDoesNotCountTowardsTheTaskLimit() async throws {
        var paused = true, ended = false
        let limit = Task {
            do { try await NativeAgentProvider.timeLimit(.milliseconds(60), tick: .milliseconds(5)) { paused } }
            catch { ended = error is NativeAgentError }
        }
        defer { limit.cancel() }
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertFalse(ended, "A long dictation must not end the task")
        paused = false
        await wait("limit") { ended }
    }

    func testDropWithNothingToKeepClosesTheConversation() async throws {
        let mic = LiveFixtures(), live = session(mic)
        defer { live.stop() }
        live.beginHold()
        await wait("microphone") { live.phase == .listening }
        drop(.recording, mic)
        XCTAssertFalse(live.active)
        XCTAssertNil(mic.output)
        XCTAssertEqual(mic.activity, [true, false])
    }
}

@MainActor
private final class SlowVoice: AgentRealtimeVoiceSessioning {
    var onTranscriptUpdate: ((String) -> Void)?
    private(set) var ended = false
    private var output: CheckedContinuation<StreamingSessionResult, Never>?
    func run() async -> StreamingSessionResult { await withCheckedContinuation { output = $0 } }
    func stop() async { ended = true }
    func finish(_ text: String) { output?.resume(returning: .transcript(text)); output = nil }
    func cancel() async { output?.resume(returning: .cancelled); output = nil }
}
