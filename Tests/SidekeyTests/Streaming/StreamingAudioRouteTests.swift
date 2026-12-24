import AVFoundation
import SidekeyTestBootstrap
import XCTest
@testable import Sidekey

@MainActor
final class StreamingAudioRouteTests: XCTestCase {
    private final class Device: NSObject, StreamingCaptureEngine {
        let node = WhytapTestAudioNode()
        var captureInput: AVAudioNode { node }
        var isRunning = false
        var onStart: (() -> Void)?

        override init() {
            super.init()
            node.hardware = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            node.output = node.hardware
        }

        func start() throws {
            isRunning = true
            onStart?()
        }

        func stop() { isRunning = false }
        func reset() {}

        func changeRoute() {
            node.hardware = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: self)
        }
    }

    /// One packet smaller than the 120 ms chunk size. It can reach the
    /// transcript only as part of the final drain.
    private func shortPacket(_ device: Device) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: device.node.hardware, frameCapacity: 640))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0.25, count: Int(buffer.frameLength))
        return buffer
    }

    func testRepeatedStopCannotCloseChunksAheadOfTheResidual() async throws {
        let device = Device()
        device.node.hardware = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let queue = DispatchQueue(label: "test.streaming-tail")
        let capture = StreamingAudioEngine(engine: device, chunkerQueue: queue)
        defer { capture.stop() }
        try capture.start()
        let tap = try XCTUnwrap(device.node.tap)
        let packet = try shortPacket(device)
        // Force both stop calls to run before the queue can flush the packet.
        queue.suspend()
        tap(packet, AVAudioTime(sampleTime: 0, atRate: 16_000))
        capture.stop()
        capture.stop()
        queue.resume()

        var chunks: [Data] = []
        for await chunk in capture.chunks { chunks.append(chunk) }
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks.first?.count, 1_280)
        XCTAssertEqual(chunks.first, capture.capturedPCM16())
    }

    func testDegradedReleaseKeepsPostReleaseAudioForRecovery() async throws {
        let device = Device()
        device.node.hardware = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        let upstream = DirectProviderStreamingSessionDegradedTests.DrivableUpstream()
        let session = DirectProviderStreamingSession(
            audioEngine: capture,
            adapter: DirectProviderStreamingSessionDegradedTests.DrivableAdapter(session: upstream),
            language: nil, terms: [], resilient: true
        )
        let run = Task { await session.run() }
        defer { run.cancel() }
        try await waitUntil { device.isRunning }
        let packet = try shortPacket(device)
        upstream.emit(.error("transport"))
        try await waitUntil { upstream.closed }
        await session.stop()
        XCTAssertTrue(device.isRunning, "the release tail is still being recorded")
        let tap = try XCTUnwrap(device.node.tap)
        tap(packet, AVAudioTime(sampleTime: 0, atRate: 16_000))
        capture.stop()
        let result = await run.value
        XCTAssertEqual(result, .degraded)
        XCTAssertEqual(session.capturedAudioPCM16().count, 1_280)
        XCTAssertFalse(upstream.ended, "no commit on a closed socket")
    }

    func testRestartFollowsHardwareWhileOutputStillReportsPreviousRate() async throws {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        try capture.start()
        XCTAssertEqual(device.node.installedFormat?.sampleRate, 48_000)

        device.changeRoute()
        try await waitUntil { device.node.attempts == 2 }
        XCTAssertTrue(device.isRunning)
        XCTAssertEqual(device.node.output.sampleRate, 48_000)
        XCTAssertEqual(device.node.installedFormat?.sampleRate, 44_100)

        // A real converter must accept the new rate and produce PCM for Drop.
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: device.node.hardware, frameCapacity: 8_192))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(buffer.format.channelCount) {
            buffer.floatChannelData![channel].update(repeating: 0.25, count: Int(buffer.frameLength))
        }
        let tap = try XCTUnwrap(device.node.tap)
        tap(buffer, AVAudioTime(sampleTime: 0, atRate: buffer.format.sampleRate))
        try await waitUntil { !capture.capturedPCM16().isEmpty }
        XCTAssertGreaterThan(capture.latestLevel, 0)
    }

    func testMissingInputCannotFallBackToPositiveOutput() {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        device.node.hardware = AVAudioFormat()
        XCTAssertThrowsError(try capture.start()) { error in
            XCTAssertEqual(error as? StreamingAudioEngineError, .invalidInputFormat)
        }
        XCTAssertEqual(device.node.attempts, 0)
        XCTAssertFalse(device.isRunning)
    }

    func testAnotherRouteChangeDuringStartTearsDownTheUnstableTap() {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        device.onStart = { [weak device] in device?.changeRoute() }
        XCTAssertThrowsError(try capture.start()) { error in
            XCTAssertEqual(error as? StreamingAudioEngineError, .invalidInputFormat)
        }
        XCTAssertFalse(device.isRunning)
        XCTAssertNil(device.node.tap)
    }

    func testRepeatedTapExceptionsExhaustTheBoundedRestartAndSignalFailure() async throws {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        try capture.start()
        let failed = expectation(description: "restart failure reaches the session")
        let watcher = Task {
            for await error in capture.failures {
                XCTAssertEqual(error, .restartFailed)
                failed.fulfill()
            }
        }
        defer { watcher.cancel() }
        device.node.rejectTaps = true
        device.changeRoute()
        await fulfillment(of: [failed], timeout: 7)
        XCTAssertEqual(device.node.attempts, 1 + 4)
        XCTAssertFalse(device.isRunning)
        XCTAssertNil(device.node.tap)
    }

    func testRetryReadsNewInputAndReleaseStopsTheRecoveredMicrophone() async throws {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        try capture.start()
        device.node.rejectTaps = true
        device.changeRoute()
        try await waitUntil { device.node.attempts == 2 }
        XCTAssertFalse(device.isRunning)

        device.node.hardware = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        device.node.rejectTaps = false
        try await waitUntil { device.node.attempts == 3 }
        XCTAssertEqual(device.node.installedFormat, device.node.hardware)
        XCTAssertTrue(device.isRunning)
        capture.finish()
        try await waitUntil { !device.isRunning }
        XCTAssertNil(device.node.tap)
    }

    func testReleaseDuringRetryBackoffCannotRestartMicrophone() async throws {
        let device = Device()
        let capture = StreamingAudioEngine(engine: device)
        defer { capture.stop() }
        try capture.start()
        device.node.rejectTaps = true
        device.changeRoute()
        try await waitUntil { device.node.attempts == 2 }
        capture.finish()
        device.node.rejectTaps = false
        // Wait past the next retry, which would now succeed if still armed.
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(device.node.attempts, 2)
        XCTAssertFalse(device.isRunning)
        XCTAssertNil(device.node.tap)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }
}
