import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Sidekey

final class LiveGestureFixture: RightCmdGestureMonitoring {
    var capture: RightCmdGestureMonitor.SnapshotCallback?
    var tap, down, up, cancel: RightCmdGestureMonitor.Callback?

    func start(onSnapshot: @escaping RightCmdGestureMonitor.SnapshotCallback,
               onTap: @escaping RightCmdGestureMonitor.Callback,
               onHoldStart: @escaping RightCmdGestureMonitor.Callback,
               onHoldEnd: @escaping RightCmdGestureMonitor.Callback,
               onCancel: @escaping RightCmdGestureMonitor.Callback) {
        capture = onSnapshot
        tap = onTap
        down = onHoldStart
        up = onHoldEnd
        cancel = onCancel
    }

    func snapshot() {
        capture?(FocusSnapshot(targetPID: 500, bundleID: "test.fixture", appName: "Editor",
                               selectionText: nil, isEditable: false, capturedAt: Date()))
    }

    func stop() {}
}

@MainActor
final class LiveFixtures: LiveMicrophone {
    var output: AsyncThrowingStream<Data, Error>.Continuation?
    var heard: [(String, UUID, String?)] = []
    var cancelled: [UUID] = []
    var turns: [FakeRealtimeVoiceSession] = []
    var sources: [LiveUtterance] = []
    var activity: [Bool] = []
    var permission = true
    var ready = true
    var automatic = false
    var badRoute = false
    var micOpens = 0
    var silence = Duration.seconds(60)
    var patience = Duration.seconds(3)
    var next = "Открой Заметки"

    func start() throws -> AsyncThrowingStream<Data, Error> {
        micOpens += 1
        let (stream, sink) = AsyncThrowingStream<Data, Error>.makeStream()
        output = sink
        return stream
    }
    func stop() { output?.finish(); output = nil }

    func session(screen: LiveScreen? = nil) -> AgentLiveSession {
        AgentLiveSession(ports: .init(
            microphone: { self },
            permission: { self.permission },
            build: {
                guard !self.badRoute else { throw LiveFailure.route }
                self.sources.append($0)
                let take = FakeRealtimeVoiceSession()
                take.resultToReturn = .transcript(self.next)
                self.turns.append(take)
                return take
            },
            ready: { self.ready },
            automaticControl: { self.automatic },
            submit: { self.heard.append(($0, $1, $2)) },
            cancel: { self.cancelled.append($0) },
            activity: { self.activity.append($0) },
            computerSilence: silence, hearOut: patience
        ), screen: screen)
    }
    func begin() { output?.yield(Self.frames(10, amplitude: 4800)) }
    func end() { output?.yield(Self.frames(40)) }
    static func frames(_ n: Int, amplitude: Int16 = 0) -> Data {
        let values = [Int16](repeating: amplitude.littleEndian, count: 320 * n)
        return values.withUnsafeBytes { Data($0) }
    }
}

@MainActor
final class AgentLiveTests: XCTestCase {
    private func wait(_ description: String, until check: () -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<400 {
            if check() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out waiting for " + description, file: file, line: line)
    }

    func testHeldVoiceKeepsOriginalTranscriptAndCancelWithoutAnotherPanel() async throws {
        let savedPhase = AppState.shared.agentPhase
        let savedDrop = AppState.shared.phase
        AppState.shared.phase = .idle
        AppState.shared.agentPhase = .idle
        defer { AppState.shared.agentPhase = savedPhase; AppState.shared.phase = savedDrop }

        let mic = LiveFixtures()
        let live = mic.session()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, agentProviderBrand: { nil })
        let provider = NativeAgentProvider()
        let controller = AgentController(gestureMonitor: LiveGestureFixture(), snapshotProvider: { nil },
            resolveProvider: { provider }, responseStore: response, agentEnabled: { true }, islandAgentFlow: flow)
        live.install(controller)
        defer { live.stop() }
        live.beginHold()
        await wait("microphone") { live.phase == .listening }
        XCTAssertEqual(AppState.shared.agentPhase, .voiceRecording)
        mic.begin()
        await wait("listening") { live.phase == .hearing && mic.turns.first?.onTranscriptUpdate != nil }
        let orb = VoiceOrbView(mode: .agentVoice, levels: [0.05])
        let drop = VoiceOrbView(mode: .dropVoice, levels: [0.05])
        let loud = try XCTUnwrap(orb.levels(for: live).last)
        XCTAssertGreaterThan(loud, 0.5)
        mic.output?.yield(LiveFixtures.frames(4, amplitude: 500))
        await wait("quieter voice") { (orb.levels(for: live).last ?? 1) < loud }
        XCTAssertGreaterThan(try XCTUnwrap(orb.levels(for: live).last), 0)
        XCTAssertEqual(drop.levels(for: live), [0.05])
        mic.turns.first?.onTranscriptUpdate?("Открой вкладку")
        await wait("Agent transcript") { flow.wing == .recording(transcript: "Открой вкладку") }
        controller.cancelAgentFlowFromIsland()
        XCTAssertEqual(orb.levels(for: live), [0.05])
        XCTAssertNil(mic.output)
        XCTAssertEqual(live.phase, .off)
        XCTAssertEqual(flow.wing, .hidden)
        XCTAssertEqual(AppState.shared.agentPhase, .idle)
        live.beginHold()
        await wait("second microphone") { live.phase == .listening }
        live.endHold()
        await wait("empty hold") { !live.active }
        XCTAssertEqual(flow.wing, .hidden)
        XCTAssertEqual(AppState.shared.agentPhase, .idle)
    }

    func testHeldSpeechStartsOnPauseAndReleaseDoesNotRepeatTheCommand() async throws {
        let mic = LiveFixtures()
        let live = mic.session()
        defer { live.stop() }
        live.beginHold(selection: "Selection")
        await wait("opened") { mic.output != nil }
        mic.begin()
        mic.output?.yield(LiveFixtures.frames(20))
        await wait("brief pause") { live.phase == .hearing && live.level == 0 }
        XCTAssertTrue(mic.heard.isEmpty)
        mic.output?.yield(LiveFixtures.frames(1))
        await wait("first phrase while still holding") { mic.heard.count == 1 }
        XCTAssertTrue(live.held)
        XCTAssertNotNil(mic.output)
        XCTAssertEqual(live.commandSelection, "Selection")
        XCTAssertFalse(live.micPaused)
        mic.end()
        live.endHold()
        XCTAssertNil(mic.output)
        await wait("one command") { mic.heard.count == 1 }
        let job = try XCTUnwrap(live.job)
        let token = try XCTUnwrap(AgentLiveTurn(live, job: job))
        XCTAssertTrue(live.micPaused)
        XCTAssertEqual(live.phase, .working)
        mic.next = "И закрой боковую панель"
        live.beginHold()
        await wait("second hold") { mic.output != nil }
        mic.begin()
        live.endHold()
        await wait("follow-up") { token.hasAddition }
        XCTAssertEqual(token.takeAddition(), mic.next)
        XCTAssertEqual(live.job, job)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertTrue(mic.cancelled.isEmpty)
        live.complete(job)
        XCTAssertNil(mic.output)
        XCTAssertEqual(live.phase, .off)
        XCTAssertEqual(mic.activity, [true, false])
        XCTAssertEqual(mic.micOpens, 2)
    }

    func testThreeRequestsRunUnderOneHoldWithOnlyTheLastTailSealedOnRelease() async throws {
        let mic = LiveFixtures(), live = mic.session()
        defer { live.stop() }
        live.beginHold()
        await wait("listening") { mic.output != nil }
        let session = try XCTUnwrap(live.session)
        let requests = ["Открой Заметки", "Найди список покупок", "И ещё молоко"]
        for (i, phrase) in requests.enumerated() {
            mic.next = phrase
            mic.begin()
            if i == 2 { live.endHold() } else { mic.end() }
            await wait("command \(i)") { mic.heard.count == i + 1 }
            let id = try XCTUnwrap(live.job)
            let token = try XCTUnwrap(AgentLiveTurn(live, job: id))
            XCTAssertFalse(token.speaking, "A held key alone must never defer a click")
            XCTAssertEqual(token.conversation, session)
            XCTAssertEqual(mic.output != nil, i != 2)
            live.complete(id)
            if i < 2 {
                XCTAssertTrue(live.held)
                XCTAssertEqual(live.phase, .listening)
                XCTAssertNotNil(mic.output)
            }
        }
        XCTAssertEqual(live.phase, .off)
        XCTAssertNil(mic.output)
        XCTAssertEqual(mic.heard.map { $0.0 }, requests)
        XCTAssertEqual(Set(mic.heard.map { $0.1 }).count, 3)
        XCTAssertEqual(mic.micOpens, 1)
        XCTAssertEqual(mic.activity, [true, false])
        XCTAssertTrue(mic.cancelled.isEmpty)
    }

    func testASecondInstructionDuringAHeldJobCanStopItBeforeKeyUp() async throws {
        let mic = LiveFixtures(), live = mic.session()
        defer { live.stop() }
        live.beginHold()
        await wait("listening") { mic.output != nil }
        mic.begin()
        mic.end()
        await wait("job while held") { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        mic.next = "Теперь в поле суммы"
        mic.begin()
        await wait("correction in progress") { token.speaking && live.phase == .hearing }
        XCTAssertFalse(token.hasAddition)
        mic.end()
        await wait("correction attached") { token.hasAddition }
        XCTAssertEqual(token.takeAddition(), mic.next)
        XCTAssertNil(token.takeAddition())
        XCTAssertTrue(live.held)
        mic.next = "Не отправляй"
        mic.begin()
        mic.end()
        await wait("brake") { live.job == nil }
        XCTAssertEqual(mic.cancelled, [token.id])
        XCTAssertTrue(live.held)
        XCTAssertNotNil(mic.output)
        mic.next = "Стоп"
        mic.begin()
        mic.end()
        await wait("stopped before key up") { !live.active }
        live.endHold()
        XCTAssertNil(mic.output)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertEqual(mic.micOpens, 1)
    }

    func testLiveSpeechKeepsOnlyConfirmedWordsAndNeverWaitsForReleaseToUseThem() async throws {
        let mic = LiveFixtures(), live = mic.session()
        mic.next = "Я хочу, чтобы ты…"
        live.beginHold()
        defer { live.stop() }
        await wait("listening") { mic.output != nil }
        mic.begin()
        await wait("recognition") { mic.turns[0].runCalled }
        mic.turns[0].emitTranscript("Открой Safari")
        mic.end()
        await wait("unfinished") { mic.turns[0].stopped && live.phase == .listening }
        XCTAssertTrue(mic.heard.isEmpty)
        for sound in ["Э-э…", "Мм.", "…"] {
            let n = mic.turns.count
            mic.next = sound
            mic.begin()
            mic.end()
            await wait("hesitation") { mic.turns.count > n && mic.turns[n].stopped && live.phase == .listening }
        }
        XCTAssertTrue(mic.heard.isEmpty)
        mic.next = "изменил цвет на зелёный"
        mic.begin()
        mic.end()
        await wait("complete thought") { live.job != nil }
        XCTAssertEqual(mic.heard.map(\.0), ["Я хочу, чтобы ты изменил цвет на зелёный"])
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        mic.next = "Um…"
        mic.begin()
        mic.end()
        await wait("filler during work") { mic.turns.count == 6 && mic.turns[5].stopped && !turn.speaking }
        XCTAssertFalse(turn.hasAddition)
        XCTAssertTrue(mic.cancelled.isEmpty)
        XCTAssertTrue(live.held)
        mic.next = "Синий"
        mic.begin()
        mic.end()
        await wait("one-word correction") { turn.hasAddition }
        XCTAssertEqual(turn.takeAddition(), "Синий")
    }

    func testLiveSpeechDecisionsRaceWithContinuationWithoutDroppingOrReplayingIt() async throws {
        for decision in LiveSilence.allCases {
            let mic = LiveFixtures(), live = mic.session()
            mic.next = "Я ещё про второй вариант"
            live.beginHold()
            defer { live.stop() }
            await wait("listening") { mic.output != nil }
            mic.begin()
            mic.end()
            await wait("first segment") { live.job != nil }
            let id = try XCTUnwrap(live.job)
            let token = try XCTUnwrap(AgentLiveTurn(live, job: id))
            mic.next = "почему там так дорого?"
            mic.begin()
            mic.end()
            await wait("queued speech") { token.hasAddition }
            live.complete(id, silence: decision)
            live.complete(id, silence: decision)
            XCTAssertEqual(mic.heard.count, 2)
            XCTAssertEqual(mic.heard.last?.0, decision == .unfinished
                ? "Я ещё про второй вариант почему там так дорого?" : mic.next)
            live.endHold()
            live.complete(try XCTUnwrap(live.job))
            await wait("no repeats") { !live.active }
            XCTAssertEqual(mic.heard.count, 2)
        }
    }

    func testLiveSpeechWaitCannotSurviveCancelOrAnotherHold() async throws {
        for reset in ["cancel", "release", "new hold during inference"] {
            let mic = LiveFixtures(), live = mic.session()
            mic.next = "Перешли документ к"
            live.beginHold()
            defer { live.stop() }
            await wait("opened") { mic.output != nil }
            mic.begin()
            mic.end()
            await wait("question") { live.job != nil }
            let id = try XCTUnwrap(live.job)
            if reset == "cancel" {
                live.complete(id, silence: .unfinished)
                mic.next = "Отмени"
                mic.begin()
                mic.end()
                await wait("withdrawn") { mic.turns.count == 2 && mic.turns[1].stopped && live.phase == .listening }
                mic.next = "Сколько времени?"
            } else {
                if reset == "release" { live.complete(id, silence: .unfinished) }
                live.endHold()
                mic.next = "Сколько времени?"
                live.beginHold()
                await wait("new input") { mic.micOpens == 2 }
                if reset != "release" { live.complete(id, silence: .unfinished) }
                // Key-up finished that request. It goes to the Agent whole,
                // and words from the next hold only follow it.
                XCTAssertEqual(mic.heard.map(\.0), ["Перешли документ к", "Перешли документ к"])
                let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
                XCTAssertNotEqual(turn.id, id)
                XCTAssertTrue(turn.keyReleased)
                mic.begin()
                mic.end()
                await wait("follow-up") { turn.hasAddition }
                XCTAssertEqual(turn.takeAddition(), mic.next)
                XCTAssertTrue(turn.keyHeld)
                continue
            }
            mic.begin()
            mic.end()
            await wait("new question") { mic.heard.count == 2 }
            XCTAssertEqual(mic.heard.last?.0, mic.next)
            XCTAssertNil(mic.heard.last?.2)
        }
    }

    func testLiveSpeechLeavesShortAnswersAndCommandsForTheAgent() {
        var speech = LiveSpeech()
        let context = LiveSpeech.Context(input: UUID(), route: nil, share: nil, app: nil)
        for answer in ["Да", "750", "Копируй", "Хром", "А?", "Спасибо", "Дальше", "Send", "Why?", "OK", "Go", "👍"] {
            XCTAssertFalse(LiveSpeech.isHesitation(answer))
            XCTAssertEqual(speech.request(answer, in: context), answer)
        }
        speech.remember("Сохрани", in: context)
        let other = LiveSpeech.Context(input: context.input, route: .init(.init(model: "another")), share: nil, app: nil)
        XCTAssertEqual(speech.request("Что это?", in: other), "Что это?")
        speech.remember(String(repeating: "не ", count: 10_000), in: context)
        XCTAssertEqual(speech.request("Жди", in: context), "Жди")
    }

    func testReleaseBeforeSetupAndSilenceNeverOpenAnotherMicOrSendACommand() async {
        let mic = LiveFixtures()
        let live = mic.session()
        live.beginHold()
        live.endHold()
        for _ in 0..<6 { await Task.yield() }
        XCTAssertEqual(mic.micOpens, 0)
        XCTAssertEqual(live.phase, .off)
        live.beginHold()
        await wait("microphone") { mic.output != nil }
        mic.end()
        live.endHold()
        await wait("idle") { !live.active }
        XCTAssertNil(live.job)
        XCTAssertNil(mic.output)
        XCTAssertEqual(mic.micOpens, 1)
        XCTAssertTrue(mic.heard.isEmpty)
    }

    func testFailedHoldNeverRetriesAsAnOpenMicrophone() async {
        let mic = LiveFixtures()
        let live = mic.session()
        defer { live.stop() }
        mic.permission = false
        live.beginHold()
        await wait("failed hold") { live.phase == .problem(LiveFailure.microphone.message) }
        XCTAssertTrue(live.retryRequiresHold)
        mic.permission = true
        live.retry()
        for _ in 0..<6 { await Task.yield() }
        XCTAssertNil(mic.output)
        live.beginHold()
        await wait("new hold") { mic.output != nil }
        live.endHold()
        await wait("released") { !live.active }
        XCTAssertEqual(mic.micOpens, 1)
    }

    func testDeviceFramesToMono16KAndNoClippedTailWhenUsingExistingProviderSession() async throws {
        let input = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                 channels: 1, interleaved: true))
        let converter = try XCTUnwrap(AVAudioConverter(from: input, to: target))
        let (stream, sink) = AsyncThrowingStream<Data, Error>.makeStream()
        let bridge = LiveAudioConversion(converter: converter, target: target, sink: sink)
        let block = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 960))
        block.frameLength = 960
        for i in 0..<960 {
            let value = Float(sin(Double(i) * 0.071) * 0.2)
            block.floatChannelData![0][i] = value
            block.floatChannelData![1][i] = value
        }
        for _ in 0..<12 { bridge.receive(block, time: AVAudioTime(sampleTime: 0, atRate: 48_000)) }
        sink.finish()
        var pcm = Data()
        for try await chunk in stream { pcm.append(chunk) }
        XCTAssertEqual(pcm.count, 12 * 320 * 2, accuracy: 160)
        XCTAssertFalse(pcm.allSatisfy { $0 == 0 })

        let mic = LiveFixtures()
        let upstream = DirectProviderStreamingSessionTests.FakeSession()
        let adapter = DirectProviderStreamingSessionTests.FakeAdapter(session: upstream)
        var response = [String]()
        let session = AgentLiveSession(ports: .init(microphone: { mic },
            permission: { true },
            build: { DirectProviderStreamingSession(audioEngine: $0, adapter: adapter,
                                                     language: "ru", terms: ["Whytap"], resilient: false) },
            ready: { true }, submit: { text, _, _ in response.append(text) },
            activity: { _ in }))
        defer { session.stop() }
        session.start()
        await wait("open") { mic.output != nil }
        let end = LiveFixtures.frames(37)
        mic.output?.yield(pcm)
        mic.output?.yield(end)
        await wait("final provider audio") { upstream.ended }
        XCTAssertTrue(response.isEmpty)
        let sent = upstream.sent.reduce(into: Data()) { $0.append($1) }
        // Exactly those voiced samples and 36 silent frames, including the
        // partial (< 100 ms) provider packet left when Live ended the turn.
        XCTAssertEqual(sent.count, ((pcm.count + 639) / 640 + 36) * 640)
        XCTAssertEqual(sent.prefix(pcm.count), pcm)
        upstream.cont.yield(.done("Открой Whytap"))
        await wait("committed request") { !response.isEmpty }
        XCTAssertEqual(response, ["Открой Whytap"])
    }

    func testOrbKeepsVoicePeakFromTheWholePacketWithoutChangingSpeechBoundaries() {
        var gate = LiveSpeechGate()
        let syllable = LiveFixtures.frames(3, amplitude: 2_000) + LiveFixtures.frames(2)
        XCTAssertEqual(gate.accept(syllable).first, .began)
        let peak = gate.level
        XCTAssertGreaterThan(peak, 0.5)
        XCTAssertTrue(gate.inSpeech)
        XCTAssertTrue(gate.accept(Data([0, 0])).isEmpty)
        XCTAssertEqual(gate.level, peak)
        XCTAssertEqual(gate.accept(LiveFixtures.frames(34)).last, .end)
        XCTAssertEqual(gate.level, 0)
    }

    func testGateIncludesStartAndRequiresEndSilenceWithIrregularChunks() {
        var gate = LiveSpeechGate()
        var bytes = LiveFixtures.frames(80) + LiveFixtures.frames(8, amplitude: 4000) + LiveFixtures.frames(35)
        var events = [LiveSpeechGate.Event]()
        while !bytes.isEmpty {
            let prefix = Data(bytes.prefix(487))
            events += gate.accept(prefix)
            bytes.removeFirst(prefix.count)
        }
        XCTAssertEqual(events.first, .began)
        XCTAssertTrue(gate.inSpeech)
        XCTAssertFalse(events.contains(.end))
        let audio = events.reduce(into: Data()) { if case .audio(let value) = $1 { $0.append(value) } }
        XCTAssertEqual(audio, LiveFixtures.frames(11) + LiveFixtures.frames(8, amplitude: 4000) + LiveFixtures.frames(35))
        XCTAssertEqual(gate.accept(LiveFixtures.frames(1)).last, .end)
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.accept(LiveFixtures.frames(2, amplitude: 4000)), [])
        XCTAssertEqual(gate.accept(LiveFixtures.frames(1, amplitude: 4000)).first, .began)
        gate.reset()
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.level, 0)
    }

    func testBargeInRetainsSoftFirstSyllableWithoutExtendingSilenceOrTriggeringOnNoise() {
        var gate = LiveSpeechGate()
        let silence = LiveFixtures.frames(100)
        let weak = LiveFixtures.frames(3, amplitude: 150)
        let consonant = LiveFixtures.frames(2, amplitude: 610)
        let firstWord = weak + consonant + LiveFixtures.frames(8) + weak + LiveFixtures.frames(7)
        let louder = LiveFixtures.frames(3, amplitude: 760)
        XCTAssertTrue(gate.accept(silence + firstWord).isEmpty)
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.accept(louder), [.began, .audio(LiveFixtures.frames(2) + firstWord + louder)])

        gate.reset()
        XCTAssertTrue(gate.accept(silence).isEmpty)
        XCTAssertEqual(gate.accept(louder), [.began, .audio(LiveFixtures.frames(11) + louder)])
        gate.reset()
        XCTAssertTrue(gate.accept(weak + silence).isEmpty)
        XCTAssertTrue(gate.accept(silence).isEmpty)
        XCTAssertEqual(gate.accept(LiveFixtures.frames(3, amplitude: 500)),
                       [.began, .audio(LiveFixtures.frames(11) + LiveFixtures.frames(3, amplitude: 500))])
    }

    func testContinuousConversationBargeInAndStopWithoutNewMic() async throws {
        let fixture = LiveFixtures()
        let session = fixture.session()
        session.start()
        defer { session.stop() }
        await wait("mic") { session.phase == .listening }
        XCTAssertEqual(fixture.turns.count, 1)
        XCTAssertFalse(fixture.turns[0].runCalled)
        session.start()
        fixture.begin()
        await wait("STT started") { fixture.turns.first?.runCalled == true }
        fixture.turns[0].emitTranscript("Стоп")
        XCTAssertEqual(session.partial, "Стоп")
        XCTAssertTrue(fixture.heard.isEmpty)
        fixture.turns[0].emitTranscript("Стоп, другую заметку")
        XCTAssertTrue(session.active)
        fixture.end()
        await wait("first request") { fixture.heard.count == 1 }
        let id = try XCTUnwrap(session.job)
        XCTAssertEqual(session.phase, .working)
        XCTAssertEqual(fixture.heard.first?.0, "Открой Заметки")
        session.complete(id)
        XCTAssertNil(session.job)
        XCTAssertEqual(session.phase, .listening)
        fixture.next = "Теперь вторую"
        fixture.begin()
        await wait("barge in") { session.phase == .hearing }
        XCTAssertTrue(fixture.cancelled.isEmpty)
        fixture.end()
        await wait("second request") { fixture.heard.count == 2 }
        XCTAssertEqual(fixture.heard.last?.0, "Теперь вторую")
        fixture.next = "Стоп!"
        fixture.begin()
        fixture.end()
        await wait("voice Stop") { !session.active }
        XCTAssertEqual(fixture.heard.count, 2)
        XCTAssertEqual(fixture.cancelled, [fixture.heard[1].1])
        XCTAssertEqual(fixture.activity, [true, false])
        XCTAssertEqual(fixture.micOpens, 1)
        XCTAssertNil(fixture.output)
    }

    func testCorrectionWithdrawsApprovalPreviousResultCannotFinishNewTurn() async throws {
        let fixture = LiveFixtures()
        fixture.next = "Отправь Антону"
        let session = fixture.session()
        session.start()
        defer { session.stop() }
        await wait("mic") { session.phase == .listening }
        fixture.begin()
        fixture.end()
        await wait("approval") { session.job != nil }
        let oldID = try XCTUnwrap(session.job)
        session.review(true)
        XCTAssertEqual(session.phase, .review)
        fixture.next = "Нет, Валентине"
        fixture.begin()
        await wait("interruption") { !fixture.cancelled.isEmpty }
        XCTAssertNil(session.job)
        XCTAssertEqual(fixture.cancelled, [oldID])
        session.complete(oldID)
        XCTAssertEqual(session.phase, .hearing)
        fixture.end()
        await wait("replacement") { fixture.heard.count == 2 }
        XCTAssertEqual(fixture.heard.last?.2, "Отправь Антону")
        XCTAssertEqual(fixture.heard.last?.0, "Нет, Валентине")
        XCTAssertNotEqual(session.job, oldID)
        session.stop()
        XCTAssertEqual(fixture.cancelled, fixture.heard.map { $0.1 })
        session.complete(fixture.heard[1].1)
        XCTAssertEqual(session.phase, .off)
    }

    func testMuteDiscardsUnfinishedSpeechAndClosedDeviceCannotProduceNewRequests() async throws {
        let fixture = LiveFixtures()
        let session = fixture.session()
        session.start()
        defer { session.stop() }
        await wait("mic") { session.phase == .listening }
        let old = try XCTUnwrap(fixture.output)
        fixture.begin()
        await wait("started") { fixture.turns.first?.runCalled == true }
        session.toggleMute()
        await wait("cancelled") { fixture.turns.first?.cancelled == true }
        XCTAssertNil(fixture.output)
        XCTAssertEqual(session.phase, .muted)
        XCTAssertTrue(session.active)
        session.toggleMute()
        await wait("new device") { fixture.micOpens == 2 }
        old.yield(LiveFixtures.frames(20, amplitude: 5000))
        XCTAssertTrue(fixture.heard.isEmpty)
        fixture.output?.finish(throwing: LiveFailure.interrupted)
        await wait("device failure") { !session.active }
        XCTAssertEqual(session.phase, .problem(LiveFailure.interrupted.message))
        XCTAssertTrue(fixture.heard.isEmpty)
        XCTAssertNil(fixture.output)
    }

    func testPermissionAndMissingRouteFailBeforeOpeningMicAndAllowRetry() async {
        let fixture = LiveFixtures()
        fixture.permission = false
        let session = fixture.session()
        session.start()
        defer { session.stop() }
        await wait("permission denied") { !session.active }
        XCTAssertEqual(session.phase, .problem(LiveFailure.microphone.message))
        fixture.permission = true
        fixture.badRoute = true
        session.start()
        await wait("route missing") { !session.active }
        XCTAssertEqual(session.phase, .problem(LiveFailure.route.message))
        XCTAssertEqual(fixture.micOpens, 0)
        fixture.badRoute = false
        session.start()
        await wait("retry") { session.phase == .listening }
        XCTAssertEqual(fixture.micOpens, 1)
        XCTAssertNotNil(fixture.output)
    }

    func testLockEndsConversationAndRevokesOpenPrompt() async throws {
        let fixture = LiveFixtures()
        let session = fixture.session()
        let center = NotificationCenter()
        session.observeLock(center)
        session.start()
        defer { session.stop() }
        await wait("mic") { session.phase == .listening }
        fixture.begin()
        fixture.end()
        await wait("job") { session.job != nil }
        session.review(true)
        let id = try XCTUnwrap(session.job)
        center.post(name: .init("com.apple.screenIsLocked"), object: nil)
        await wait("lock") { session.phase == .off }
        XCTAssertEqual(fixture.cancelled, [id])
        XCTAssertNil(fixture.output)
    }

    func testOnlyStandaloneStopEndsConversation() {
        XCTAssertFalse(AgentLiveSession.isStop("Стоп, отправь другому"))
        XCTAssertTrue(AgentLiveSession.isStop("Stop listening."))
    }
}
