import XCTest
@testable import Sidekey

@MainActor
final class GoogleSearchControllerTests: XCTestCase {
    func testSubmitTextOpensGoogleURL() {
        var opened: [URL] = []
        let c = GoogleSearchController(openURL: { opened.append($0) },
                                       voiceSessionFactory: { nil })
        c.submitText("hello world")
        XCTAssertEqual(opened.map(\.absoluteString),
                       ["https://www.google.com/search?q=hello%20world"])
    }

    func testSubmitEmptyTextDoesNotOpen() {
        var opened: [URL] = []
        let c = GoogleSearchController(openURL: { opened.append($0) },
                                       voiceSessionFactory: { nil })
        c.submitText("   ")
        XCTAssertTrue(opened.isEmpty)
    }

    func testTranscriptResultOpensGoogleURL() async {
        var opened: [URL] = []
        let c = GoogleSearchController(openURL: { opened.append($0) },
                                       voiceSessionFactory: { nil })
        await c.handleStreamResultForTesting(.transcript("weather today"))
        XCTAssertEqual(opened.map(\.absoluteString),
                       ["https://www.google.com/search?q=weather%20today"])
    }

    func testCancelledResultDoesNotOpen() async {
        var opened: [URL] = []
        let c = GoogleSearchController(openURL: { opened.append($0) },
                                       voiceSessionFactory: { nil })
        await c.handleStreamResultForTesting(.cancelled)
        XCTAssertTrue(opened.isEmpty)
    }

    func testEndpointDetectedResultOpensGoogleURL() async {
        var opened: [URL] = []
        let c = GoogleSearchController(openURL: { opened.append($0) },
                                       voiceSessionFactory: { nil })
        await c.handleStreamResultForTesting(.endpointDetected("news"))
        XCTAssertEqual(opened.map(\.absoluteString),
                       ["https://www.google.com/search?q=news"])
    }

    func testVoiceToggleStartsThenStopsTheSameSessionAndSubmitsOnce() async throws {
        let voice = WaitingGoogleVoiceSession()
        var states: [Bool] = []
        var opened: [URL] = []
        let controller = GoogleSearchController(openURL: { opened.append($0) }, voiceSessionFactory: { voice },
            onVoiceRecordingChanged: { states.append($0) })
        await controller.handleVoiceTap()
        for _ in 0..<50 where !voice.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(voice.running)
        XCTAssertEqual(states, [true])
        await controller.handleVoiceTap()
        for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(voice.stops, 1)
        XCTAssertEqual(states, [true, false])
        XCTAssertEqual(opened.map(\.absoluteString), ["https://www.google.com/search?q=sample"])
    }

    func testCancelledToggleIgnoresLateResultAndFailedFactoryReturnsToIdle() async throws {
        let voice = WaitingGoogleVoiceSession()
        var states: [Bool] = []
        var ready = true
        let controller = GoogleSearchController(openURL: { _ in XCTFail() }, voiceSessionFactory: { ready ? voice : nil },
            onVoiceRecordingChanged: { states.append($0) })
        await controller.handleVoiceTap()
        for _ in 0..<50 where !voice.running { try await Task.sleep(for: .milliseconds(5)) }
        controller.handleCancel()
        ready = false
        await controller.handleVoiceTap()
        for _ in 0..<50 where states.count < 4 || voice.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(voice.running)
        XCTAssertEqual(states, [true, false, true, false])
    }

    func testVoiceToggleYieldsToReplacementDismissAndDisable() async throws {
        enum Exit: CaseIterable { case text, textThenClose, dismiss, disable }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesCache(defaults: defaults)
        for exit in Exit.allCases {
            preferences.setGoogleEnabled(true)
            let store = AskResponseStore()
            let flow = IslandAgentFlowStore(responseStore: store)
            let agent = AgentController(snapshotProvider: { nil }, responseStore: store, islandAgentFlow: flow)
            let voice = WaitingGoogleVoiceSession()
            var opened: [URL] = []
            var partials: [String] = []
            weak var active: GoogleSearchController?
            let google = GoogleSearchController(
                openURL: { opened.append($0) }, preferences: preferences, voiceSessionFactory: { voice },
                onTranscript: { partials.append($0) },
                onVoiceRecordingChanged: { recording in
                    agent.googleVoiceRecordingChanged(recording) { active?.handleCancel() }
                })
            active = google
            await google.handleVoiceTap()
            for _ in 0..<50 where !voice.running { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(voice.running)
            let queuedPartial = try XCTUnwrap(voice.onTranscriptUpdate)
            switch exit {
            case .text, .textThenClose:
                agent.startGoogleTextInputUI()
                flow.setActiveSourceIsGoogle(true)
                if exit == .textThenClose {
                    flow.setActiveSourceIsGoogle(false)
                    agent.endGoogleUI()
                }
            case .dismiss:
                agent.cancelAgentFlowFromIsland()
            case .disable:
                preferences.setGoogleEnabled(false)
                // A queued gesture must not reopen the mic, and enabling
                // Google again must not let the old final result through.
                await google.handleVoiceTap()
                XCTAssertEqual(agent.state, .idle)
                preferences.setGoogleEnabled(true)
            }
            queuedPartial("stale")
            for _ in 0..<20 where voice.running { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(voice.cancels, 1, "\(exit)")
            if voice.running { await voice.stop() }
            try await Task.sleep(for: .milliseconds(5))
            XCTAssertTrue(opened.isEmpty, "\(exit)")
            XCTAssertTrue(partials.isEmpty, "\(exit)")
            XCTAssertEqual(agent.isTextComposerOpen, exit == .text, "\(exit)")
            XCTAssertEqual(flow.activeSourceIsGoogle, exit == .text, "\(exit)")
            XCTAssertEqual(flow.wing, exit == .text ? .composing : .hidden, "\(exit)")
            agent.endGoogleUI()
        }
    }

    func testHoldStartBridgesLivePartialsToOnTranscript() async throws {
        // Regression: the Google voice session never wired onTranscriptUpdate,
        // so the island wing showed no live words. It must bridge partials the
        // same way the agent path does.
        var transcripts: [String] = []
        let session = FakeGoogleVoiceSession(partials: ["weath", "weather to"])
        let c = GoogleSearchController(
            openURL: { _ in },
            voiceSessionFactory: { session },
            onTranscript: { transcripts.append($0) }
        )
        c.handleHoldStart()
        let deadline = Date().addingTimeInterval(2.0)
        while transcripts.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(transcripts, ["weath", "weather to"],
            "Google voice must bridge live partials into the island wing like the agent path")
    }
}

@MainActor
private final class FakeGoogleVoiceSession: StreamingSessionRunning {
    var onTranscriptUpdate: ((String) -> Void)?
    private let partials: [String]
    init(partials: [String]) { self.partials = partials }
    func run() async -> StreamingSessionResult {
        for p in partials { onTranscriptUpdate?(p) }
        return .cancelled
    }
    func stop() async {}
    func cancel() async {}
}

@MainActor
private final class WaitingGoogleVoiceSession: StreamingSessionRunning {
    var onTranscriptUpdate: ((String) -> Void)?
    private var pending: CheckedContinuation<StreamingSessionResult, Never>?
    var running: Bool { pending != nil }
    var stops = 0
    var cancels = 0

    func run() async -> StreamingSessionResult {
        await withCheckedContinuation { pending = $0 }
    }

    func stop() async {
        stops += 1
        pending?.resume(returning: .transcript("sample"))
        pending = nil
    }

    func cancel() async {
        cancels += 1
        pending?.resume(returning: .transcript("stale"))
        pending = nil
    }
}
