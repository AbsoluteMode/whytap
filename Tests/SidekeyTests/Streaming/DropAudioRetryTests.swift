import XCTest
@testable import Sidekey

@MainActor
final class DropAudioRetryTests: XCTestCase {
    /// 120 ms of mono PCM16 per frame, with distinct first and last samples.
    /// The stub socket only returns the first word before the connection fails.
    func testOpenAIInterruptionAtFiveAndTenMinutesRetriesTheWholeTakeOnce() async throws {
        for frames in [2_500, 5_000] {
            let buffer = TurnAudioBuffer()
            let middle = Data(repeating: 2, count: 3_840)
            buffer.append(Data(repeating: 1, count: 3_840))
            for _ in 2..<frames { buffer.append(middle) }
            buffer.append(Data(repeating: 3, count: 3_840))
            let pcm = buffer.snapshotPCM16()
            XCTAssertFalse(buffer.didReachCap)
            XCTAssertEqual(pcm.count, frames * 3_840)
            XCTAssertEqual(pcm.first, 1)
            XCTAssertEqual(pcm.last, 3)

            let audio = CapturingStubAudioSource(captured: pcm)
            let socket = StubWebSocketTransport()
            let session = DirectProviderStreamingSession(
                audioEngine: audio,
                adapter: OpenAIRealtimeAdapter(model: "gpt-live-transcribe", dialect: .openAI) { socket },
                language: nil, terms: [], resilient: true)
            var partial = ""
            session.onTranscriptUpdate = { partial = $0 }
            let run = Task { await session.run() }
            await assertEventually("session configured") { !socket.sent.isEmpty }
            audio.emit(pcm.prefix(3_840))
            socket.deliverText(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"i","delta":"START"}"#)
            await assertEventually("first marker") { partial == "START" }
            for _ in 2..<frames { audio.emit(middle) }
            audio.emit(Data(pcm.suffix(3_840)))
            await assertEventually("all frames sent", timeout: .seconds(15)) { socket.sent.count == frames + 1 }
            socket.deliver(.failure(URLError(.networkConnectionLost)))
            await assertEventually("upstream closed") { socket.cancelled }
            await session.stop()
            let result = await run.value
            XCTAssertEqual(result, .degraded)
            XCTAssertEqual(session.capturedAudioPCM16(), pcm)

            for smart in [false, true] {
                for timeout in [false, true] {
                    try await checkRetry(result, pcm: pcm, partial: partial, smart: smart, timeout: timeout)
                }
            }
        }
    }

    private func checkRetry(
        _ result: StreamingSessionResult, pcm: Data, partial: String, smart: Bool, timeout: Bool
    ) async throws {
        var pending: Data?
        var delivered = [String]()
        var phases = [AppPhase]()
        var reasons = [String]()
        var calls = 0
        let sink = AppDelegate.DropBatchRecoverySink(
            setPhase: { phases.append($0) },
            deliver: { delivered.append($0); phases.append(.idle); return true },
            retainForRetry: { pending = $0 },
            clearPendingRetry: { pending = nil },
            failTelemetry: { reasons.append($0) },
            pasteRaw: { _ in XCTFail("Must not paste the live fragment"); return true },
            requiresProcessingForPartial: smart, speechAccount: .openAI)
        let deadline = AppDelegate.BatchRecoveryDeadline(seconds: 30) { _ in
            try await Task.sleep(for: .milliseconds(50))
        }
        let failedTranscription: (Data) async throws -> String = { bytes in
            calls += 1
            XCTAssertEqual(bytes, pcm)
            if timeout { try await Task.sleep(for: .seconds(60)) }
            throw URLError(.notConnectedToInternet)
        }

        await AppDelegate.resolveDelivery(
            result: result, capturedPCM: pcm, lastPartial: partial,
            hasBatchTranscriber: true, deadline: deadline, transcribe: failedTranscription, sink: sink)
        XCTAssertEqual(phases, [.finishing, .deliveryFailed])
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(pending, pcm)
        let retained = try XCTUnwrap(pending)
        await AppDelegate.runBatchRecovery(
            pcm: retained, hasBatchTranscriber: true, deadline: deadline,
            transcribe: failedTranscription, sink: sink)
        XCTAssertEqual(phases.last, .deliveryFailed)
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(pending, pcm)
        let reason = timeout ? "degraded_batch_timeout" : "degraded_batch_failed"
        XCTAssertEqual(reasons, [reason, reason])

        let repeated = try XCTUnwrap(pending)
        await AppDelegate.runBatchRecovery(
            pcm: repeated, hasBatchTranscriber: true, transcribe: { bytes in
                calls += 1
                XCTAssertEqual(bytes, pcm)
                return "START END"
            }, sink: sink)
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(delivered, ["START END"])
        XCTAssertEqual(phases.last, .idle)
        XCTAssertNil(pending)
        XCTAssertFalse(AppDelegate.shouldBeginRetry(inFlight: false, hasPendingAudio: pending != nil))
    }
}
