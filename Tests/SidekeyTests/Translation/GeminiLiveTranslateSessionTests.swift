import XCTest
@testable import Sidekey

final class GeminiLiveTranslateSessionTests: XCTestCase {
    // MARK: Helpers

    /// Hands out the queued stubs in order, one per connection.
    private final class StubFactory: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [StubWebSocketTransport]
        private(set) var made: [StubWebSocketTransport] = []

        init(_ stubs: [StubWebSocketTransport]) { queue = stubs }

        func next() -> StreamingTransporting {
            lock.withLock {
                let stub = queue.isEmpty ? StubWebSocketTransport() : queue.removeFirst()
                made.append(stub)
                return stub
            }
        }

        var count: Int { lock.withLock { made.count } }
    }

    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SpeechToSpeechEvent] = []
        func append(_ event: SpeechToSpeechEvent) { lock.withLock { items.append(event) } }
        var all: [SpeechToSpeechEvent] { lock.withLock { items } }
    }

    private static let fast: GeminiLiveTranslateSession.Timing = {
        var timing = GeminiLiveTranslateSession.Timing()
        timing.setupDeadline = .seconds(2)
        timing.drain = .milliseconds(50)
        timing.reconnectBackoff = .milliseconds(10)
        timing.tailIdle = .milliseconds(100)
        timing.tailDeadline = .seconds(2)
        timing.tailPoll = .milliseconds(20)
        return timing
    }()

    private func adapter(_ factory: StubFactory) -> GeminiLiveTranslateAdapter {
        var adapter = GeminiLiveTranslateAdapter(transport: factory.next)
        adapter.timing = Self.fast
        return adapter
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func json(_ sent: StubWebSocketTransport.Sent) -> [String: Any] {
        guard case .text(let text) = sent,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return [:] }
        return object
    }

    private func deliver(_ stub: StubWebSocketTransport, _ object: [String: Any]) {
        // The server sends binary frames.
        let data = try! JSONSerialization.data(withJSONObject: object)
        stub.deliver(.success(.data(data)))
    }

    private func ready(_ stub: StubWebSocketTransport) { deliver(stub, ["setupComplete": [String: Any]()]) }

    private func open(_ factory: StubFactory, target: String = "en",
                      voice: String? = nil) async throws -> SpeechToSpeechSession {
        let adapter = adapter(factory)
        async let session = adapter.open(target: target, voice: voice)
        await waitUntil { factory.count >= 1 && !factory.made[0].sent.isEmpty }
        ready(factory.made[0])
        return try await session
    }

    private func collect(_ session: SpeechToSpeechSession) -> EventLog {
        let log = EventLog()
        Task { for await event in session.events { log.append(event) } }
        return log
    }

    private func speech(_ bytes: Int, amplitude: Int16 = 1_000) -> Data {
        Data((0..<bytes / 2).flatMap { i -> [UInt8] in
            let sample = i % 2 == 0 ? amplitude : -amplitude
            return [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)]
        })
    }

    // MARK: Request and setup

    func testKeyTravelsOnlyInTheHeader() {
        let request = GeminiLiveTranslateAdapter.request(apiKey: "AIza-test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-test-key")
        XCTAssertNil(request.url?.query)
        XCTAssertFalse(request.url!.absoluteString.contains("AIza"))
        XCTAssertEqual(request.url?.host, "generativelanguage.googleapis.com")
    }

    func testSetupAsksForTranslationResumptionAndCompression() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory, target: "en")
        let setup = json(factory.made[0].sent[0])["setup"] as? [String: Any]
        XCTAssertEqual(setup?["model"] as? String, "models/gemini-4-live-translate")
        let generation = setup?["generationConfig"] as? [String: Any]
        XCTAssertEqual(generation?["responseModalities"] as? [String], ["AUDIO"])
        let translation = generation?["translationConfig"] as? [String: Any]
        XCTAssertEqual(translation?["targetLanguageCode"] as? String, "en")
        XCTAssertEqual(translation?["echoTargetLanguage"] as? Bool, false)
        XCTAssertNotNil(setup?["inputAudioTranscription"])
        XCTAssertNotNil(setup?["outputAudioTranscription"])
        XCTAssertEqual((setup?["sessionResumption"] as? [String: Any])?.isEmpty, true)
        XCTAssertNotNil((setup?["contextWindowCompression"] as? [String: Any])?["slidingWindow"])
        XCTAssertEqual(session.inputSampleRate, 16_000)
        // No voice named: the model keeps its replica of the speaker.
        XCTAssertNil(generation?["speechConfig"])
        await session.close()
    }

    func testANamedVoiceGoesInTheSpeechConfig() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory, target: "en", voice: "Charon")
        let setup = json(factory.made[0].sent[0])["setup"] as? [String: Any]
        let generation = setup?["generationConfig"] as? [String: Any]
        let speech = generation?["speechConfig"] as? [String: Any]
        let prebuilt = (speech?["voiceConfig"] as? [String: Any])?["prebuiltVoiceConfig"] as? [String: Any]
        XCTAssertEqual(prebuilt?["voiceName"] as? String, "Charon")
        XCTAssertNotNil(generation?["translationConfig"])
        await session.close()
    }

    func testBadKeyCloseCodeFailsOpenAsRefusedKey() async {
        let stub = StubWebSocketTransport()
        let factory = StubFactory([stub])
        let adapter = adapter(factory)
        async let session = adapter.open(target: "en")
        await waitUntil { !stub.sent.isEmpty }
        stub.closeCode = 1007
        stub.deliver(.failure(StreamingSessionError.transportCancelled))
        do {
            _ = try await session
            XCTFail("open should fail")
        } catch {
            XCTAssertEqual(error as? SpeechTranslationFailure, .refusedKey)
        }
    }

    // MARK: Audio and events

    func testAudioGoesOutIn100msFrames() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory)
        let stub = factory.made[0]
        await session.sendAudio(speech(5_000))
        XCTAssertEqual(stub.sent.count, 2) // setup + one 3,200-byte frame
        let audio = (json(stub.sent[1])["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        XCTAssertEqual(audio?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(Data(base64Encoded: audio?["data"] as? String ?? "")?.count, 3_200)
        await session.endInput()
        let tail = stub.sent.dropFirst(2).map(json)
        XCTAssertEqual(Data(base64Encoded: ((tail.first?["realtimeInput"] as? [String: Any])?["audio"]
                                            as? [String: Any])?["data"] as? String ?? "")?.count, 1_800)
        XCTAssertEqual((tail.last?["realtimeInput"] as? [String: Any])?["audioStreamEnd"] as? Bool, true)
        await session.close()
    }

    func testServerContentBecomesEventsAndSilenceIsDropped() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory)
        let log = collect(session)
        let stub = factory.made[0]
        let voice = speech(480)
        deliver(stub, ["serverContent": ["inputTranscription": ["text": "Привет", "languageCode": "ru"]]])
        deliver(stub, ["serverContent": ["outputTranscription": ["text": "Hi", "languageCode": "en"]]])
        deliver(stub, ["serverContent": ["modelTurn": ["parts": [
            ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": Data(count: 480).base64EncodedString()]],
            ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": voice.base64EncodedString()]],
        ]]]])
        await waitUntil { log.all.count >= 3 }
        XCTAssertEqual(log.all, [.heard("Привет"), .translated("Hi"), .audio(voice, sampleRate: 24_000)])
        await session.close()
    }

    // MARK: Reconnects

    func testGoAwayMovesToANewConnectionWithTheHandleAndDrainsTheOldOne() async throws {
        let first = StubWebSocketTransport()
        let second = StubWebSocketTransport()
        let factory = StubFactory([first, second])
        let session = try await open(factory)
        let log = collect(session)
        deliver(first, ["sessionResumptionUpdate": ["newHandle": "h-1", "resumable": true]])
        deliver(first, ["goAway": ["timeLeft": "50s"]])
        await waitUntil { factory.count == 2 && !second.sent.isEmpty }
        // Audio while the new connection is not ready is held, not lost.
        await session.sendAudio(speech(3_200))
        let setup = json(second.sent[0])["setup"] as? [String: Any]
        XCTAssertEqual((setup?["sessionResumption"] as? [String: Any])?["handle"] as? String, "h-1")
        ready(second)
        await waitUntil { log.all.contains(.reconnected) }
        await waitUntil { second.sent.count >= 2 }
        XCTAssertNotNil((json(second.sent[1])["realtimeInput"] as? [String: Any])?["audio"])
        // The old connection is told to finish, then closed after the drain.
        await waitUntil { first.cancelled }
        XCTAssertTrue(first.sent.map(json).contains {
            ($0["realtimeInput"] as? [String: Any])?["audioStreamEnd"] as? Bool == true
        })
        XCTAssertEqual(Array(log.all.prefix(2)), [.reconnecting, .reconnected])
        XCTAssertFalse(second.cancelled)
        await session.close()
    }

    func testAReplacedConnectionsHandleIsIgnored() async throws {
        let first = StubWebSocketTransport()
        let second = StubWebSocketTransport()
        let third = StubWebSocketTransport()
        let factory = StubFactory([first, second, third])
        let session = try await open(factory)
        deliver(first, ["sessionResumptionUpdate": ["newHandle": "h-1"]])
        deliver(first, ["goAway": ["timeLeft": "50s"]])
        await waitUntil { !second.sent.isEmpty }
        ready(second)
        await waitUntil { second.sent.count >= 1 && !first.sent.isEmpty }
        try? await Task.sleep(for: .milliseconds(20))
        deliver(second, ["sessionResumptionUpdate": ["newHandle": "h-2"]])
        deliver(first, ["sessionResumptionUpdate": ["newHandle": "h-old"]])
        try? await Task.sleep(for: .milliseconds(20))
        deliver(second, ["goAway": ["timeLeft": "50s"]])
        await waitUntil { !third.sent.isEmpty }
        let setup = json(third.sent[0])["setup"] as? [String: Any]
        XCTAssertEqual((setup?["sessionResumption"] as? [String: Any])?["handle"] as? String, "h-2")
        await session.close()
    }

    func testADroppedConnectionIsRetriedThenFails() async throws {
        let first = StubWebSocketTransport()
        let retries = (0..<3).map { _ in StubWebSocketTransport() }
        let factory = StubFactory([first] + retries)
        let session = try await open(factory)
        let log = collect(session)
        first.deliver(.failure(StreamingSessionError.transportCancelled))
        for retry in retries {
            await waitUntil { !retry.sent.isEmpty }
            retry.deliver(.failure(StreamingSessionError.transportCancelled))
        }
        await waitUntil { log.all.last == .failed(.connectionLost) }
        XCTAssertEqual(factory.count, 4)
        XCTAssertEqual(log.all.first, .reconnecting)
    }

    /// Audio held while reconnecting goes out before audio that arrives
    /// once the new connection is ready.
    func testHeldAudioGoesOutBeforeNewerAudioAfterAReconnect() async throws {
        let first = StubWebSocketTransport()
        let second = StubWebSocketTransport()
        let factory = StubFactory([first, second])
        let session = try await open(factory)
        let log = collect(session)
        deliver(first, ["goAway": ["timeLeft": "50s"]])
        await waitUntil { factory.count == 2 && !second.sent.isEmpty }
        let held = speech(3_200 * 3, amplitude: 1_000)
        let newer = speech(3_200, amplitude: 2_000)
        await session.sendAudio(held)
        ready(second)
        await waitUntil { log.all.contains(.reconnected) }
        await session.sendAudio(newer)
        await waitUntil { second.sent.count >= 5 }
        let frames = second.sent.dropFirst().compactMap { sent -> Data? in
            let audio = (json(sent)["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
            return (audio?["data"] as? String).flatMap { Data(base64Encoded: $0) }
        }
        XCTAssertEqual(frames, [speech(3_200), speech(3_200), speech(3_200), newer])
        await session.close()
    }

    /// Stop while a reconnect is connecting: no further connection opens
    /// (each one is billed) and the session ends as closed, not failed.
    func testCloseDuringAReconnectOpensNothingMore() async throws {
        let first = StubWebSocketTransport()
        let retry = StubWebSocketTransport()
        let factory = StubFactory([first, retry])
        let session = try await open(factory)
        let log = collect(session)
        first.deliver(.failure(StreamingSessionError.transportCancelled))
        await waitUntil { !retry.sent.isEmpty }
        await session.close()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(factory.count, 2)
        XCTAssertEqual(log.all.last, .closed)
    }

    /// A connection that closes right after setupComplete, before it took
    /// the input, is replaced instead of being kept as a dead `current`.
    func testAConnectionThatClosesRightAfterSetupIsReplaced() async throws {
        let first = StubWebSocketTransport()
        let second = StubWebSocketTransport()
        let factory = StubFactory([first, second])
        let adapter = adapter(factory)
        async let opened = adapter.open(target: "en")
        await waitUntil { !first.sent.isEmpty }
        ready(first)
        first.deliver(.failure(StreamingSessionError.transportCancelled))
        let session = try await opened
        await waitUntil { factory.count == 2 && !second.sent.isEmpty }
        await session.close()
    }

    func testInvalidArgumentCloseTellsAKeyFromALanguage() {
        XCTAssertEqual(GeminiLiveTranslateSession.invalidArgument(reason: nil), .refusedKey)
        XCTAssertEqual(GeminiLiveTranslateSession.invalidArgument(
            reason: "API key not valid. Please pass a valid API key."), .refusedKey)
        XCTAssertEqual(GeminiLiveTranslateSession.invalidArgument(
            reason: "Unsupported target language code: xx"), .unsupportedLanguage)
        XCTAssertEqual(GeminiLiveTranslateSession.invalidArgument(
            reason: "Request contains an invalid argument."), .provider)
    }

    func testARefusedKeyOnReconnectStopsAtOnce() async throws {
        let first = StubWebSocketTransport()
        let retry = StubWebSocketTransport()
        let factory = StubFactory([first, retry])
        let session = try await open(factory)
        let log = collect(session)
        first.deliver(.failure(StreamingSessionError.transportCancelled))
        await waitUntil { !retry.sent.isEmpty }
        retry.closeCode = 1007
        retry.deliver(.failure(StreamingSessionError.transportCancelled))
        await waitUntil { log.all.last == .failed(.refusedKey) }
        XCTAssertEqual(factory.count, 2)
    }

    // MARK: Ending

    func testEndInputClosesOnceOnlySilenceArrives() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory)
        let log = collect(session)
        let stub = factory.made[0]
        await session.endInput()
        deliver(stub, ["serverContent": ["modelTurn": ["parts": [
            ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": Data(count: 960).base64EncodedString()]],
        ]]]])
        await waitUntil { log.all.last == .closed }
        XCTAssertTrue(stub.cancelled)
    }

    func testCloseEndsTheStreamAndCancels() async throws {
        let factory = StubFactory([StubWebSocketTransport()])
        let session = try await open(factory)
        let log = collect(session)
        await session.close()
        await waitUntil { log.all == [.closed] }
        XCTAssertTrue(factory.made[0].cancelled)
        await session.sendAudio(speech(6_400))
        XCTAssertEqual(factory.made[0].sent.count, 1) // setup only
    }

    // MARK: Pure helpers

    func testDigitalSilenceAndSampleRate() {
        XCTAssertTrue(PCM16.isDigitalSilence(Data(count: 100)))
        XCTAssertTrue(PCM16.isDigitalSilence(Data([3, 0, 0xFD, 0xFF]))) // 3, -3
        XCTAssertFalse(PCM16.isDigitalSilence(Data([0, 0, 100, 0])))
        XCTAssertEqual(GeminiLiveTranslateSession.sampleRate(mimeType: "audio/pcm;rate=24000"), 24_000)
        XCTAssertEqual(GeminiLiveTranslateSession.sampleRate(mimeType: "audio/pcm;rate=16000"), 16_000)
        XCTAssertEqual(GeminiLiveTranslateSession.sampleRate(mimeType: nil), 24_000)
    }
}
