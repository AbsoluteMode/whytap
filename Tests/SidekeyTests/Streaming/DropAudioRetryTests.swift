import XCTest
@testable import Sidekey

@MainActor
final class DropAudioRetryTests: XCTestCase {
    private struct FailingAdapter: BYOKTranscriptionAdapter {
        let gate = AsyncStream<Void>.makeStream()

        func open(language: String?, terms: [String]) async throws -> BYOKUpstreamSession {
            for await _ in gate.stream { break }
            throw URLError(.cannotConnectToHost)
        }

        func failOpen() { gate.continuation.finish() }
    }

    /// The engine keeps bytes when it produces them, including the final
    /// residual after release. A stopped engine cannot add any more bytes.
    @MainActor
    private final class Capture: @preconcurrency StreamingAudioSourcing {
        private let pipe = AsyncStream<Data>.makeStream()
        private let pcm = TurnAudioBuffer()
        private(set) var started = false
        private(set) var draining = false
        private(set) var stopped = false
        private(set) var finishing = false
        var chunks: AsyncStream<Data> {
            draining = true
            return pipe.stream
        }

        func start() { started = true }
        func finish() { finishing = true }
        func stop() {
            stopped = true
            pipe.continuation.finish()
        }

        func record(_ bytes: Data) {
            guard started, !stopped else { return }
            pcm.append(bytes)
            pipe.continuation.yield(bytes)
        }

        func capturedPCM16() -> Data { pcm.snapshotPCM16() }
    }

    func testFailedOpenKeepsBeginningContinuationAndReleaseTailForBatchAndRetry() async throws {
        for stopFirst in [false, true] {
            let audio = Capture()
            let adapter = FailingAdapter()
            let session = DirectProviderStreamingSession(
                audioEngine: audio, adapter: adapter, language: nil, terms: [], resilient: true)
            let run = Task { await session.run() }
            await assertEventually("microphone started before open") { audio.started }
            audio.record(Data([1, 0]))
            if stopFirst { await session.stop() }
            adapter.failOpen()
            await assertEventually("open completed") { audio.draining || audio.stopped }
            XCTAssertFalse(audio.stopped)
            if !stopFirst {
                audio.record(Data([2, 0]))
                await session.stop()
            }
            XCTAssertTrue(audio.finishing)
            audio.record(Data([3, 0]))
            audio.stop()
            let result = await run.value
            XCTAssertEqual(result, .degraded)
            let pcm = session.capturedAudioPCM16()
            XCTAssertEqual(pcm, stopFirst ? Data([1, 0, 3, 0]) : Data([1, 0, 2, 0, 3, 0]))
            try await checkRetry(result, pcm: pcm, partial: "", smart: stopFirst, timeout: false)
        }
    }

    func testCancelWinsOverFailedOpenBeforeAndAfterTheFailure() async {
        for cancelFirst in [false, true] {
            let audio = Capture()
            let adapter = FailingAdapter()
            let session = DirectProviderStreamingSession(
                audioEngine: audio, adapter: adapter, language: nil, terms: [], resilient: true)
            let run = Task { await session.run() }
            await assertEventually("microphone started") { audio.started }
            audio.record(Data([1, 0]))
            if cancelFirst { await session.cancel() }
            adapter.failOpen()
            if !cancelFirst {
                await assertEventually("open completed") { audio.draining || audio.stopped }
                await session.cancel()
            }
            let result = await run.value
            XCTAssertEqual(result, .cancelled)
            XCTAssertTrue(audio.stopped)
        }
    }

    func testFailedOpenStillEndsOnMicrophoneFailure() async {
        let audio = CapturingStubAudioSource(captured: Data([1, 0]))
        let adapter = FailingAdapter()
        let session = DirectProviderStreamingSession(
            audioEngine: audio, adapter: adapter, language: nil, terms: [], resilient: true)
        let run = Task { await session.run() }
        await assertEventually("microphone started") { audio.didStart }
        adapter.failOpen()
        audio.emitFailure(.restartFailed)
        await assertEventually("dead mic stopped") { audio.didStop }
        if !audio.didStop { await session.cancel() }
        let result = await run.value
        XCTAssertEqual(result, .failed(.audioEngineFailed))
    }

    func testFailedOpenBoundsAnUnfinishedTail() async {
        let audio = Capture()
        let adapter = FailingAdapter()
        let session = DirectProviderStreamingSession(
            audioEngine: audio, adapter: adapter, language: nil, terms: [],
            stopWatchdog: .milliseconds(50), resilient: true)
        let run = Task { await session.run() }
        await assertEventually("microphone started") { audio.started }
        audio.record(Data([1, 0]))
        adapter.failOpen()
        await assertEventually("open completed") { audio.draining || audio.stopped }
        await session.stop()
        await assertEventually("watchdog stopped the microphone") { audio.stopped }
        if !audio.stopped { await session.cancel() }
        let result = await run.value
        XCTAssertEqual(result, .degraded)
        XCTAssertEqual(session.capturedAudioPCM16(), Data([1, 0]))
    }

    func testNonResilientFailedOpenStillFailsImmediately() async {
        let audio = Capture()
        let adapter = FailingAdapter()
        let session = DirectProviderStreamingSession(
            audioEngine: audio, adapter: adapter, language: nil, terms: [], resilient: false)
        adapter.failOpen()
        let run = Task { await session.run() }
        await assertEventually("non-resilient capture stopped") { audio.stopped }
        if !audio.stopped { await session.cancel() }
        let result = await run.value
        XCTAssertEqual(result, .failed(.transportFailed))
        XCTAssertTrue(audio.stopped)
    }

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
        XCTAssertFalse(AppDelegate.shouldBeginRetry(inFlight: false, hasPendingRetry: pending != nil))
    }

    func testSmartFailureBeforeSleepCannotReplaceFastAudioRetry() async throws {
        let take = DropTake()
        take.begin(mode: .smart, route: FeatureRoute(account: .openAI, model: "gpt-live-transcribe"))
        take.pendingRetry = .processing(.init(rawText: "old", targetApp: "A", targetPID: 1, mode: .smart))
        XCTAssertEqual(take.pauseForSleep(phase: .deliveryFailed), .deliveryFailed)
        take.begin(mode: .fast, route: FeatureRoute(account: .deepgram, model: "nova-3"))
        XCTAssertNil(take.pendingRetry)
        let second = Data([2, 0])
        var delivered = [String]()
        let sink = AppDelegate.DropBatchRecoverySink(
            setPhase: { _ in }, deliver: { delivered.append($0); return true },
            retainForRetry: { take.pendingRetry = .audio($0, app: "B", pid: 2) },
            clearPendingRetry: { take.pendingRetry = nil }, failTelemetry: { _ in },
            speechAccount: take.route?.account)
        await AppDelegate.resolveDelivery(
            result: .degraded, capturedPCM: second, lastPartial: "new", hasBatchTranscriber: true,
            transcribe: { _ in throw URLError(.timedOut) }, sink: sink)
        guard case .audio(let bytes, let app, let pid) = take.pendingRetry else {
            return XCTFail("Retry must own B's audio")
        }
        XCTAssertEqual(app, "B")
        XCTAssertEqual(pid, 2)
        await AppDelegate.runBatchRecovery(
            pcm: bytes, hasBatchTranscriber: true, transcribe: {
                XCTAssertEqual($0, second)
                return "new words"
            }, sink: sink)
        XCTAssertEqual(delivered, ["new words"])
        XCTAssertNil(take.pendingRetry)
    }

    func testDelayedResponseCannotOverwriteTheNextTake() async {
        for manual in [false, true] {
            await checkDelayedResponse(manual: manual, success: false)
            await checkDelayedResponse(manual: manual, success: true)
        }
    }

    private func checkDelayedResponse(manual: Bool, success: Bool) async {
        let take = DropTake()
        take.begin(mode: .smart, route: FeatureRoute(account: .openAI, model: "gpt-live-transcribe"))
        let generation = take.generation
        let first = Data([1])
        let second = Data([2])
        var pending: Data? = first
        var phase = AppPhase.finishing
        var failures = [String]()
        let sink = AppDelegate.DropBatchRecoverySink(
            setPhase: { phase = $0 }, deliver: { _ in XCTFail(); return true },
            retainForRetry: { pending = $0 }, clearPendingRetry: { pending = nil },
            failTelemetry: { failures.append($0) },
            noteBatchFailure: { _ in failures.append("refusal") },
            requiresProcessingForPartial: true, speechAccount: .openAI,
            isCurrent: { take.generation == generation })
        let delayed: (Data) async throws -> String = { _ in
            _ = take.pauseForSleep(phase: phase)
            take.begin(mode: .fast, route: FeatureRoute(account: .deepgram, model: "nova-3"))
            pending = second
            phase = .recording
            if success { return "old words" }
            throw URLError(.networkConnectionLost)
        }
        if manual {
            await AppDelegate.runBatchRecovery(
                pcm: first, hasBatchTranscriber: true, transcribe: delayed, sink: sink)
        } else {
            await AppDelegate.resolveDelivery(
                result: .degraded, capturedPCM: first, lastPartial: "A", hasBatchTranscriber: true,
                transcribe: delayed, sink: sink)
        }
        XCTAssertEqual(phase, .recording)
        XCTAssertEqual(pending, second)
        XCTAssertTrue(failures.isEmpty)
    }
}
