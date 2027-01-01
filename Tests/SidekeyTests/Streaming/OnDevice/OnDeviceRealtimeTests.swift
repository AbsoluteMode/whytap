import XCTest
@testable import Sidekey

@MainActor
final class OnDeviceRealtimeTests: XCTestCase {
    /// Simulates an in-flight Core ML call which does not return immediately
    /// when cancelled. Tests release it only after observing the drain.
    @MainActor
    private final class GatedDecoder: OnDeviceSpeechDecoding {
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false
        var waiting: Bool { gate != nil }
        private(set) var counts: [Int] = []
        private(set) var lastSamples: [Float] = []
        private(set) var firstWasCancelled = false
        private(set) var overlapped = false

        func decode(samples: [Float], language: String?) async throws -> String {
            if waiting { overlapped = true }
            counts.append(samples.count)
            lastSamples.append(samples.last ?? 0)
            if counts.count == 1, !released {
                await withCheckedContinuation { gate = $0 }
                firstWasCancelled = Task.isCancelled
            }
            return "decoded \(samples.count)"
        }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }
    }

    func test_pcm_conversion_keeps_little_endian_sign_scale_and_odd_slices() {
        let bytes = Data([0, 0, 255, 127, 0, 128, 1, 0, 255, 255, 42])
        let padded = Data([77]) + bytes + bytes
        for input in [bytes, padded.dropFirst().prefix(bytes.count)] {
            let floats = OnDeviceTranscriptionSession.floatSamples(fromPCM16LittleEndian: input)
            let expected: [Int16] = [0, .max, .min, 1, -1]
            XCTAssertEqual(floats.count, expected.count)
            for (value, original) in zip(floats, expected) {
                XCTAssertEqual(value, Float(original) / Float(Int16.max), accuracy: 0.0000002)
            }
        }
    }

    func test_slow_previews_back_off_for_one_stride_and_fast_previews_recover() {
        let stride = OnDeviceTranscriptionSession.previewStride(after:)
        XCTAssertEqual(stride(.milliseconds(400)), 25_600)
        XCTAssertEqual(stride(.milliseconds(401)), 51_200)
        XCTAssertEqual(stride(.milliseconds(50)), 25_600)
    }

    func test_first_preview_starts_after_four_capture_chunks() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        async let result = session.run()
        for _ in 0..<4 { audio.emit(Data(repeating: 1, count: 3840)) }
        await assertEventually("first preview") { decoder.waiting }
        XCTAssertEqual(decoder.counts, [7680])
        decoder.release()
        await session.cancel()
        let outcome = await result
        XCTAssertEqual(outcome, .cancelled)
    }

    private let tick = Data([1, 0]) + Data(count: 25_598)
    private let marker = Data([0xff, 0x7f]) // +1.0 at the very end of a window

    /// Mirrors the engine's append-before-yield contract. finish() leaves
    /// the stream open until the test feeds the final residual and stops it.
    private final class BufferedAudio: StreamingAudioSourcing, @unchecked Sendable {
        private let pair = AsyncStream<Data>.makeStream()
        let buffer: TurnAudioBuffer
        init(limit: Int) { buffer = TurnAudioBuffer(maxBytes: limit) }
        var streamedPrefix: TurnAudioBuffer? { buffer }
        var chunks: AsyncStream<Data> { pair.stream }
        func start() throws {}
        func finish() {}
        func stop() { pair.continuation.finish() }
        func capturedPCM16() -> Data { buffer.snapshotPCM16() }
        func emit(_ data: Data) {
            buffer.append(data)
            pair.continuation.yield(data)
        }
    }

    func testLocalTakeSharesRecoveryStorageAndKeepsReleaseTail() async {
        let audio = BufferedAudio(limit: tick.count + marker.count)
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        async let result = session.run()
        audio.emit(tick)
        await assertEventually("preview started") { decoder.waiting }
        await session.stop()
        audio.emit(marker)
        audio.stop()
        decoder.release()
        let outcome = await result
        XCTAssertEqual(outcome, .transcript("decoded 12801"))
        XCTAssertEqual(decoder.lastSamples.last, 1)
        let recovery = audio.capturedPCM16()
        let retry = session.capturedAudioPCM16()
        XCTAssertEqual(retry, tick + marker)
        recovery.withUnsafeBytes { original in
            retry.withUnsafeBytes { copy in
                XCTAssertEqual(original.baseAddress, copy.baseAddress, "one PCM allocation until the cap")
            }
        }
    }

    func testRejectedPacketAndLaterShortResidualBothReachFinalAndRetryExactlyOnce() async {
        let audio = BufferedAudio(limit: tick.count + marker.count)
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        async let result = session.run()
        audio.emit(tick)
        await assertEventually("preview started") { decoder.waiting }
        await session.stop()
        // Queue both before the consumer resumes. The engine accepted the
        // residual but not the preceding packet. Its snapshot now has a gap.
        let overflow = Data(repeating: 3, count: 3840)
        audio.emit(overflow)
        audio.emit(marker)
        audio.stop()
        decoder.release()
        let outcome = await result
        let expected = tick + overflow + marker
        XCTAssertTrue(audio.buffer.didReachCap)
        XCTAssertEqual(audio.capturedPCM16(), tick + marker)
        XCTAssertEqual(outcome, .transcript("decoded \(expected.count / 2)"))
        XCTAssertEqual(decoder.lastSamples.last, 1)
        XCTAssertEqual(session.capturedAudioPCM16(), expected)
    }

    func test_digital_pause_skips_previews_and_quiet_speech_resumes_without_losing_audio() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        async let result = session.run()
        let pause = Data(count: 2 * tick.count)
        audio.emit(pause)
        await assertEventually("silence is captured") { session.capturedAudioPCM16().count == pause.count }
        audio.emit(tick)
        await assertEventually("quiet speech") { decoder.waiting }
        decoder.release()
        audio.emit(pause)
        let total = 2 * pause.count + tick.count
        await assertEventually("trailing silence is captured") { session.capturedAudioPCM16().count == total }
        audio.emit(Data([1, 0]))
        await assertEventually("preview resumes") { decoder.counts.count >= 2 }
        await session.stop()
        audio.stop()
        _ = await result
        XCTAssertEqual(decoder.counts, [(pause.count + tick.count) / 2, total / 2 + 1, total / 2 + 1])
    }

    func test_slow_preview_keeps_draining_and_coalesces_to_the_newest_bounded_window() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        var windows: [Bool] = []
        session.onTranscriptWindow = { _, shifted in windows.append(shifted) }

        async let result = session.run()
        audio.emit(tick)
        await assertEventually("the first preview is in flight") { decoder.waiting }
        for _ in 0..<20 { audio.emit(tick) }
        audio.emit(marker)
        let total = 21 * tick.count + marker.count
        await assertEventually("the full stream is retained while recognition is blocked") {
            session.capturedAudioPCM16().count == total
        }
        XCTAssertEqual(decoder.counts, [tick.count / 2])

        decoder.release()
        await assertEventually("only the latest preview follows") { windows.count >= 2 }
        await session.stop()
        audio.stop()
        let outcome = await result
        XCTAssertEqual(outcome, .transcript("decoded \(total / 2)"))
        XCTAssertEqual(windows, [false, true])
        XCTAssertEqual(decoder.counts, [tick.count / 2, OnDeviceTranscriptionSession.partialWindowSamples, total / 2])
        XCTAssertEqual(decoder.lastSamples, [0, 1, 1])
        XCTAssertFalse(decoder.overlapped)
    }

    func test_stop_discards_pending_preview_and_drains_release_tail_before_serial_final() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        var updates: [String] = []
        session.onTranscriptUpdate = { updates.append($0) }
        session.onTranscriptWindow = { _, _ in XCTFail("late preview after stop") }

        async let result = session.run()
        audio.emit(tick)
        await assertEventually("preview started") { decoder.waiting }
        audio.emit(tick)
        await assertEventually("second window pending") { session.capturedAudioPCM16().count == 2 * tick.count }
        await session.stop()
        audio.emit(marker)
        audio.stop()
        let total = 2 * tick.count + marker.count
        await assertEventually("tail arrives even while the preview is blocked") {
            session.capturedAudioPCM16().count == total
        }
        decoder.release()
        let outcome = await result

        XCTAssertEqual(outcome, .transcript("decoded \(total / 2)"))
        XCTAssertEqual(updates, ["decoded \(total / 2)"])
        XCTAssertTrue(decoder.firstWasCancelled)
        XCTAssertFalse(decoder.overlapped)
        XCTAssertEqual(decoder.counts, [tick.count / 2, total / 2])
        XCTAssertEqual(decoder.lastSamples, [0, 1])
        XCTAssertEqual(session.capturedAudioPCM16(), tick + tick + marker)
    }

    func test_escape_during_stop_finishes_before_an_uninterruptible_preview_returns() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = GatedDecoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        session.onTranscriptUpdate = { _ in XCTFail("late text after Escape") }
        session.onTranscriptWindow = { _, _ in XCTFail("late window after Escape") }
        var result: StreamingSessionResult?
        let task = Task { result = await session.run() }
        audio.emit(tick)
        await assertEventually("preview started") { decoder.waiting }
        await session.stop()
        await session.cancel()
        await assertEventually("cancel does not wait for inference") { result == .cancelled }
        decoder.release()
        await task.value
        await assertEventually("the late preview was cancelled") { decoder.firstWasCancelled }
        XCTAssertEqual(decoder.counts, [tick.count / 2])
    }
}
