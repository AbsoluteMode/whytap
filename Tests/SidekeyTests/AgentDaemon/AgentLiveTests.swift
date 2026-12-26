import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class LiveFixtures: LiveMicrophone {
    var output: AsyncThrowingStream<Data, Error>.Continuation?
    var heard: [(String, UUID, String?)] = []
    var cancelled: [UUID] = []
    var turns: [FakeRealtimeVoiceSession] = []
    var sources: [LiveUtterance] = []
    var activity: [Bool] = []
    var visibility: [Bool] = []
    var permission = true
    var ready = true
    var badRoute = false
    var micOpens = 0
    var next = "Открой Заметки"
    let speaker = Speaker()

    @MainActor
    final class Speaker: LiveSpeechOutput {
        var speaking = false
        var spoken: [String] = []
        func say(_ text: String, language: String?) { spoken.append(text); speaking = true }
        func stop() { speaking = false }
    }

    func start() throws -> AsyncThrowingStream<Data, Error> {
        micOpens += 1
        let (stream, sink) = AsyncThrowingStream<Data, Error>.makeStream()
        output = sink
        return stream
    }
    func stop() { output?.finish(); output = nil }

    func session() -> AgentLiveSession {
        AgentLiveSession(ports: .init(
            microphone: { self }, speaker: { self.speaker },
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
            submit: { self.heard.append(($0, $1, $2)) },
            cancel: { self.cancelled.append($0) },
            visibility: { self.visibility.append($0) },
            activity: { self.activity.append($0) }
        ))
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
        let session = AgentLiveSession(ports: .init(microphone: { mic }, speaker: { mic.speaker },
            permission: { true },
            build: { DirectProviderStreamingSession(audioEngine: $0, adapter: adapter,
                                                     language: "ru", terms: ["Whytap"], resilient: false) },
            ready: { true }, submit: { text, _, _ in response.append(text) },
            visibility: { _ in }, activity: { _ in }))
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

    func testGateIncludesStartAndRequiresEndSilenceWithIrregularChunks() {
        var gate = LiveSpeechGate()
        var bytes = LiveFixtures.frames(80) + LiveFixtures.frames(8, amplitude: 4000) + LiveFixtures.frames(35)
        var events = [LiveSpeechGate.Event]()
        while !bytes.isEmpty {
            let prefix = Data(bytes.prefix(487))
            events += gate.accept(prefix, playing: false)
            bytes.removeFirst(prefix.count)
        }
        XCTAssertEqual(events.first, .began)
        XCTAssertTrue(gate.inSpeech)
        XCTAssertFalse(events.contains(.end))
        let audio = events.reduce(into: Data()) { if case .audio(let value) = $1 { $0.append(value) } }
        XCTAssertEqual(audio, LiveFixtures.frames(11) + LiveFixtures.frames(8, amplitude: 4000) + LiveFixtures.frames(35))
        XCTAssertEqual(gate.accept(LiveFixtures.frames(1), playing: false).last, .end)
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.accept(LiveFixtures.frames(4, amplitude: 4000), playing: true), [])
        XCTAssertEqual(gate.accept(LiveFixtures.frames(1, amplitude: 4000), playing: true).first, .began)
        gate.reset()
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.level, 0)
    }

    func testBargeInRetainsSoftFirstSyllableWithoutExtendingSilenceOrTriggeringOnNoise() {
        var gate = LiveSpeechGate()
        let silence = LiveFixtures.frames(100)
        let weak = LiveFixtures.frames(3, amplitude: 240)
        let consonant = LiveFixtures.frames(2, amplitude: 610)
        let firstWord = weak + consonant + LiveFixtures.frames(8) + weak + LiveFixtures.frames(7)
        let louder = LiveFixtures.frames(5, amplitude: 760)
        XCTAssertTrue(gate.accept(silence + firstWord, playing: true).isEmpty)
        XCTAssertFalse(gate.inSpeech)
        XCTAssertEqual(gate.accept(louder, playing: true), [.began, .audio(LiveFixtures.frames(2) + firstWord + louder)])

        gate.reset()
        XCTAssertTrue(gate.accept(silence, playing: true).isEmpty)
        XCTAssertEqual(gate.accept(louder, playing: true), [.began, .audio(LiveFixtures.frames(9) + louder)])
        gate.reset()
        XCTAssertTrue(gate.accept(weak + silence, playing: true).isEmpty)
        XCTAssertTrue(gate.accept(silence, playing: false).isEmpty)
        XCTAssertEqual(gate.accept(LiveFixtures.frames(3, amplitude: 500), playing: false),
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
        session.complete(id, answer: "На экране открыта первая заметка.", performed: false, failed: false)
        XCTAssertTrue(fixture.speaker.speaking)
        XCTAssertEqual(session.phase, .replying)
        fixture.next = "Теперь вторую"
        fixture.begin()
        await wait("barge in") { session.phase == .hearing }
        XCTAssertFalse(fixture.speaker.speaking)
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
        XCTAssertEqual(fixture.visibility, [true, false])
        XCTAssertEqual(fixture.micOpens, 1)
        XCTAssertNil(fixture.output)
    }

    func testCorrectionWithdrawsApprovalPreviousResultCannotSpeak() async throws {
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
        session.complete(oldID, answer: "Sent", performed: true, failed: false)
        XCTAssertTrue(fixture.speaker.spoken.isEmpty)
        fixture.end()
        await wait("replacement") { fixture.heard.count == 2 }
        XCTAssertEqual(fixture.heard.last?.2, "Отправь Антону")
        XCTAssertEqual(fixture.heard.last?.0, "Нет, Валентине")
        XCTAssertNotEqual(session.job, oldID)
        session.stop()
        XCTAssertEqual(fixture.cancelled, fixture.heard.map { $0.1 })
        session.complete(fixture.heard[1].1, answer: "late", performed: false, failed: false)
        XCTAssertTrue(fixture.speaker.spoken.isEmpty)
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
        XCTAssertEqual(fixture.visibility.last, true)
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
        XCTAssertFalse(fixture.speaker.speaking)
    }

    func testEchoStopAndLongReplies() {
        XCTAssertTrue(AgentLiveSession.isEcho("На экране открыта", of: "Да, на экране открыта Заметка."))
        XCTAssertFalse(AgentLiveSession.isEcho("Да", of: "Да, на экране открыта Заметка."))
        XCTAssertFalse(AgentLiveSession.isStop("Стоп, отправь другому"))
        XCTAssertTrue(AgentLiveSession.isStop("Stop listening."))
        XCTAssertEqual(LiveSystemSpeech.spokenPart("**Готово.** [Письмо](https://example.org/)"), "Готово. Письмо")
        XCTAssertNil(LiveSystemSpeech.spokenPart("https://example.org/"))
        XCTAssertEqual(LiveSystemSpeech.spokenPart("Да. " + String(repeating: "X", count: 500)), "Да.")
    }
}
