import XCTest
@testable import Sidekey

/// Allow recoverable text in dictation without accepting an unconfirmed
/// prefix of an interrupted speech stream as a Live instruction.
@MainActor
final class AgentLiveDeliveryTests: XCTestCase {
    private func make(_ account: ProviderAccount = .elevenLabs, transport: StubWebSocketTransport) throws -> TranscriptionSessionFactory {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        addTeardownBlock { defaults.removePersistentDomain(forName: id) }
        let routing = AIRoutingStore(defaults: defaults)
        let tokens = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: tokens) })
        let model = account == .deepgram ? "nova-3" : "scribe_v3_live"
        routing.setRoute(FeatureRoute(account: account, model: model), for: .agentVoice)
        try keys.save("fixture", account: XCTUnwrap(account.keychainAccount(in: routing)))
        return TranscriptionSessionFactory(resolver: FeatureRouteResolver(routing: routing, keys: keys),
            vocab: VocabularyCache(defaults: defaults), makeAdapter: { route in
                XCTAssertEqual(route.feature, .agentVoice)
                let adapter: BYOKTranscriptionAdapter
                if account == .deepgram {
                    adapter = DeepgramBYOKAdapter(model: route.model) { _, _ in transport }
                } else {
                    adapter = ElevenLabsBYOKAdapter(model: route.model) { _, _ in transport }
                }
                return AIUsageMeteredAdapter(adapter: adapter, context: AIUsageContext(route), record: { _ in })
            })
    }

    private func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<600 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
        XCTFail("Timed out waiting for the requested state", file: file, line: line)
    }

    private func hasCommit(_ stub: StubWebSocketTransport) -> Bool {
        stub.sent.contains {
            guard case .text(let s) = $0 else { return false }
            return s.contains(#""commit":true"#) || s.contains("CloseStream")
        }
    }

    func testClosedStreamDoesNotRunThePrefixOfACorrectedCommand() async throws {
        let stub = StubWebSocketTransport()
        let factory = try make(transport: stub)
        let mic = LiveFixtures()
        let live = AgentLiveSession(ports: .init(microphone: { mic },
            permission: { true }, build: { try factory.makeLive(audio: $0, language: "ru") },
            ready: { true }, submit: { mic.heard.append(($0, $1, $2)) },
            activity: { _ in }))
        defer { live.stop() }
        live.start()
        await wait { mic.output != nil }
        mic.begin()
        await wait { !stub.sent.isEmpty }
        stub.deliverText(#"{"message_type":"committed_transcript","text":"Отправь письмо"}"#)
        stub.deliverText(#"{"message_type":"partial_transcript","text":"подожди, не отправляй"}"#)
        await wait { live.partial.contains("подожди") }
        mic.end()
        await wait { self.hasCommit(stub) }
        stub.deliver(.failure(StreamingSessionError.transportFailed))
        await wait { !live.active || !mic.heard.isEmpty }
        XCTAssertTrue(mic.heard.isEmpty)
        XCTAssertEqual(live.phase, .problem(LiveFailure.recognition.message))
        XCTAssertNil(mic.output)
    }

    func testHoldSendsEachConfirmedPhraseBeforeReleaseAndClosesTheMicOnce() async throws {
        let mic = LiveFixtures()
        let sockets = [StubWebSocketTransport(), StubWebSocketTransport()]
        let factories = try sockets.map { try make(transport: $0) }
        var index = 0
        let live = AgentLiveSession(ports: .init(microphone: { mic }, permission: { true },
            build: { source in
                guard index < factories.count else { throw LiveFailure.route }
                defer { index += 1 }
                return try factories[index].makeLive(audio: source, language: "ru")
            }, ready: { true }, submit: { mic.heard.append(($0, $1, $2)) }, activity: { _ in }))
        defer { live.stop() }
        live.beginHold()
        await wait { mic.output != nil }
        let commands = ["Открой браузер", "Покажи вкладки"]
        for (i, stub) in sockets.enumerated() {
            mic.begin()
            await wait { !stub.sent.isEmpty }
            stub.deliverText(#"{"message_type":"partial_transcript","text":"Черновик"}"#)
            let prefix = commands.prefix(i).map { $0 + " " }.joined()
            await wait { live.partial == prefix + "Черновик" }
            mic.end()
            await wait { self.hasCommit(stub) }
            XCTAssertEqual(mic.heard.count, i)
            stub.deliverText(#"{"message_type":"committed_transcript","text":"\#(commands[i])"}"#)
            await wait { live.job != nil }
            XCTAssertEqual(live.partial, prefix + commands[i])
            XCTAssertTrue(live.held)
            XCTAssertNotNil(mic.output)
            live.complete(try XCTUnwrap(live.job))
        }
        live.endHold()
        await wait { !live.active }
        XCTAssertEqual(mic.heard.map { $0.0 }, commands)
        XCTAssertTrue(live.partial.isEmpty)
        XCTAssertEqual(mic.micOpens, 1)
        XCTAssertNil(mic.output)
    }

    func testFinalCorrectionGetsThroughTheMeterOnce() async throws {
        let stub = StubWebSocketTransport()
        let audio = LiveUtterance()
        let stream = try make(transport: stub).makeLive(audio: audio, language: "ru")
        let job = Task { await stream.run() }
        audio.push(LiveFixtures.frames(7, amplitude: 5600))
        var partial = ""
        stream.onTranscriptUpdate = { partial = $0 }
        await wait { !stub.sent.isEmpty }
        stub.deliverText(#"{"message_type":"committed_transcript","text":"Отправь письмо."}"#)
        await wait { partial.contains("письмо") }
        audio.push(LiveFixtures.frames(7, amplitude: 3200))
        await stream.stop()
        await wait { self.hasCommit(stub) }
        stub.deliverText(#"{"message_type":"committed_transcript","text":"Подожди, не отправляй."}"#)
        let result = await job.value
        XCTAssertEqual(result, .transcript("Отправь письмо. Подожди, не отправляй."))
    }

    func testDeepgramNeedsFinalMetadataAfterCloseStream() async throws {
        for acknowledged in [false, true] {
            let stub = StubWebSocketTransport()
            let audio = LiveUtterance()
            let stream = try make(.deepgram, transport: stub).makeLive(audio: audio, language: "en")
            let job = Task { await stream.run() }
            audio.push(LiveFixtures.frames(8, amplitude: 2100))
            await wait { !stub.sent.isEmpty }
            stub.deliverText(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Open Notes"}]}}"#)
            if !acknowledged {
                stub.deliverText(#"{"type":"Metadata","request_id":"early"}"#)
                stub.deliverText(#"{"type":"Results","is_final":false,"channel":{"alternatives":[{"transcript":"wait"}]}}"#)
                var heard = ""
                stream.onTranscriptUpdate = { heard = $0 }
                await wait { heard.contains("wait") }
            }
            await stream.stop()
            await wait { self.hasCommit(stub) }
            if acknowledged { stub.deliverText(#"{"type":"Metadata","request_id":"late"}"#) }
            stub.deliver(.failure(StreamingSessionError.transportFailed))
            let result = await job.value
            XCTAssertEqual(result, acknowledged ? .transcript("Open Notes") : .failed(.transportFailed))
        }
    }

    func testLostChunkInvalidatesAnOtherwiseNormalTerminal() async throws {
        for provider in ["scribe", "deepgram", "realtime"] {
            let stub = StubWebSocketTransport()
            let adapter: BYOKTranscriptionAdapter
            switch provider {
            case "scribe": adapter = ElevenLabsBYOKAdapter(model: "scribe_v3_live") { _, _ in stub }
            case "deepgram": adapter = DeepgramBYOKAdapter(model: "nova-3") { _, _ in stub }
            default: adapter = OpenAIRealtimeAdapter(model: "m") { stub }
            }
            let session = try await adapter.open(language: "en", terms: [])
            await session.sendAudio(LiveFixtures.frames(8, amplitude: 5200))
            stub.sendError = StreamingSessionError.transportFailed
            await session.sendAudio(LiveFixtures.frames(8, amplitude: 3200))
            stub.sendError = nil
            await session.endInput()
            switch provider {
            case "scribe":
                stub.deliverText(#"{"message_type":"committed_transcript","text":"Open"}"#)
            case "deepgram":
                stub.deliverText(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Open"}]}}"#)
                stub.deliverText(#"{"type":"Metadata","request_id":"final"}"#)
                stub.deliver(.failure(StreamingSessionError.transportFailed))
            default:
                stub.deliverText(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"Open"}"#)
            }
            var terminal: BYOKStreamEvent?
            for await value in session.events { terminal = value }
            XCTAssertEqual(terminal, .done("Open"), "Speech text recovery for ordinary dictation is unchanged")
            XCTAssertFalse(session.commandInputConfirmed, provider)
            await session.close()
        }
    }

    func testSonioxAndRealtimeConfirmOnlyTheFinalizedUtterance() async throws {
        for soniox in [true, false] {
            for early in [true, false] {
                let stub = StubWebSocketTransport()
                let adapter: BYOKTranscriptionAdapter
                if soniox { adapter = SonioxBYOKAdapter(apiKey: "fixture", model: "stt-rt-v5") { stub } }
                else { adapter = OpenAIRealtimeAdapter(model: "m") { stub } }
                let session = try await adapter.open(language: "en", terms: [])
                await session.sendAudio(LiveFixtures.frames(8, amplitude: 5100))
                if !early { await session.endInput() }
                if soniox {
                    stub.deliverText(#"{"tokens":[{"text":"Open","is_final":true}],"finished":true}"#)
                } else {
                    stub.deliverText(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"Open"}"#)
                }
                var terminal: BYOKStreamEvent?
                for await value in session.events { terminal = value }
                XCTAssertEqual(terminal, .done("Open"))
                if early { await session.endInput() }
                XCTAssertEqual(session.commandInputConfirmed, !early)
                await session.close()
            }
        }
    }
}
