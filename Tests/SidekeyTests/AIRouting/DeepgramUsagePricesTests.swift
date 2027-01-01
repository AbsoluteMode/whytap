import XCTest
@testable import Sidekey

@MainActor
final class DeepgramUsagePricesTests: XCTestCase {
    func testLiveUsesConfirmedAudioAndSentKeytermsOnce() async throws {
        let cases: [(String?, [String], Double)] = [
            ("en", [" ", "\n"], 0.0048),
            (nil, [], 0.0058),
            ("ru", ["Whytap", "API"], 0.0061),
            (nil, ["Whytap"], 0.0071)
        ]
        for (language, terms, rate) in cases {
            let socket = StubWebSocketTransport()
            let adapter = DeepgramBYOKAdapter(model: "nova-3") { _, _ in socket }
            var events: [AIUsageEvent] = []
            let meter = AIUsageMeteredAdapter(adapter: adapter,
                context: .init(feature: .agentVoice, account: .deepgram, model: "nova-3"),
                record: { events.append($0) })
            let session = try await meter.open(language: language, terms: terms)
            await session.sendAudio(Data(count: 32_000))
            await session.endInput()
            socket.deliverText(#"{"type":"Metadata"}"#)
            socket.deliver(.failure(StreamingSessionError.transportCancelled))
            for await _ in session.events {}
            await session.close()
            await session.close()
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(events.first?.basis, .estimated)
            XCTAssertEqual(try XCTUnwrap(events.first?.amount), rate / 60, accuracy: 1e-12)
        }
    }

    func testBrokenStreamHasNoEstimatedCharge() async throws {
        let socket = StubWebSocketTransport()
        let adapter = DeepgramBYOKAdapter(model: "nova-3") { _, _ in socket }
        var events: [AIUsageEvent] = []
        let meter = AIUsageMeteredAdapter(adapter: adapter,
            context: .init(feature: .dropFast, account: .deepgram, model: "nova-3"),
            record: { events.append($0) })
        let session = try await meter.open(language: "en", terms: [])
        await session.sendAudio(Data(count: 32_000))
        socket.deliver(.failure(StreamingSessionError.transportCancelled))
        for await _ in session.events {}
        await session.close()
        XCTAssertEqual(events.first?.basis, .unavailable)
        XCTAssertNil(events.first?.amount)
    }

    func testRecordedAudioIncludesDiarizationAndUsesTheBatchTariff() throws {
        let context = AIUsageContext(feature: .meetings, account: .deepgram, model: "nova-3")
        let cases: [(String?, [String], Double)] = [
            ("en", [], 0.0043),
            (nil, [], 0.0052),
            (nil, ["Whytap", "API"], 0.0065)
        ]
        for (language, terms, rate) in cases {
            let url = try RecordedMeetingTranscriber.deepgramURL(model: context.model, language: language, terms: terms)
            let event = AIUsageEvent.speech(context, seconds: 90, deepgram: DeepgramSpeechRate(url))
            XCTAssertEqual(try XCTUnwrap(event.amount), 1.5 * rate, accuracy: 1e-12)
            XCTAssertEqual(event.basis, .estimated)
        }
    }

    func testNoChargeInferredFromTheModelNameOrAnUnknownDuration() throws {
        let context = AIUsageContext(feature: .dropFast, account: .deepgram, model: "nova-3")
        let rate = try XCTUnwrap(DeepgramSpeechRate(URL(string: "https://api.deepgram.com/v1/listen?model=nova-3&language=en")))
        XCTAssertNil(AIUsageEvent.speech(context, seconds: 60).amount)
        XCTAssertNil(AIUsageEvent.speech(context, seconds: 0, deepgram: rate).amount)
        XCTAssertNil(AIUsageEvent.speech(context.replacingModel("nova-2"), seconds: 60, deepgram: rate).amount)
        let server = AIUsageContext(feature: .dropFast, account: .server(UUID()), model: "nova-3")
        XCTAssertNil(AIUsageEvent.speech(server, seconds: 60, deepgram: rate).amount)
    }
}
