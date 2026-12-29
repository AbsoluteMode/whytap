import AVFoundation
import SidekeyTestBootstrap
import XCTest
@testable import Sidekey

/// Threading contract for `MicCaptureSource`: the blocking engine/HAL work
/// (`MicEngineOperating.startCapture` / `stopCapture`) stalls for seconds
/// while a meeting's audio devices come up (Bluetooth switching to HFP,
/// Zoom claiming the input device), so it must never run on the main
/// thread — running it there froze the UI right after clicking Take notes.
@MainActor
final class MicCaptureSourceTests: XCTestCase {

    func testRouteChangingDuringTapInstallationReportsAnErrorAndCanRecover() throws {
        let node = WhytapTestAudioNode()
        node.hardware = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        node.rejectTaps = true
        XCTAssertThrowsError(try AVAudioEngineMicOperator.installTap(on: node, format: node.hardware) { _ in })
        XCTAssertNil(node.tap)
        node.rejectTaps = false
        try AVAudioEngineMicOperator.installTap(on: node, format: node.hardware) { _ in }
        XCTAssertNotNil(node.tap)
    }

    func testNewInputRouteRetriesAfterFiveFailuresAndStopDisarmsIt() async throws {
        let engine = ThreadRecordingMicOperator()
        var warnings = 0
        let source = MicCaptureSource(engineOperator: engine, retryDelays: [0, 0, 0, 0, 0],
            routeDebounce: 1_000_000, onUnavailable: { warnings += 1 }, ensureAccess: {})
        try await source.start()
        engine.failBetween = 2...6
        func change() {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        }
        change()
        for _ in 0..<200 where warnings == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(warnings, 1)
        XCTAssertEqual(engine.startCallCount.get(), 6)
        change()
        for _ in 0..<200 where engine.startCallCount.get() < 7 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(engine.startCallCount.get(), 7)
        await source.stop()
        change()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(engine.startCallCount.get(), 7)
        XCTAssertEqual(warnings, 1)
    }

    func testResumeWaitsForBlockedRouteRestartAndRecordsAfterItsFailure() async throws {
        let engine = ThreadRecordingMicOperator()
        let unblock = DispatchSemaphore(value: 0)
        engine.blockSecondStart = unblock
        engine.failBetween = 2...2
        defer { unblock.signal() }
        let mic = MicCaptureSource(engineOperator: engine, retryDelays: [0, 0], routeDebounce: 0, ensureAccess: {})
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        let recorder = MeetingRecorder(micSource: mic, systemSource: MeetingRecorderTests.StubSystemSource(),
            micInUseProbe: MeetingRecorderTests.StubMicInUse(), stagingRoot: staging)
        try await recorder.start(prerecordSnapshot: Data(), meetingId: UUID())
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        for _ in 0..<200 where engine.startCallCount.get() < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(engine.startCallCount.get(), 2)
        await recorder.pause()
        var entered = false
        let resume = Task { @MainActor in
            entered = true
            try await recorder.resume()
        }
        for _ in 0..<200 where !entered { await Task.yield() }
        XCTAssertTrue(entered)
        XCTAssertTrue(recorder.isPaused, "Resume must not report success while the engine is still starting")
        unblock.signal()
        try await resume.value
        XCTAssertFalse(recorder.isPaused)
        XCTAssertEqual(engine.startCallCount.get(), 3)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        for i in 0..<1024 { buffer.floatChannelData?[0][i] = 0.25 }
        engine.send(buffer)
        let event = await recorder.stop(reason: .user)
        let wav = try XCTUnwrap(event.chunkURLs.first)
        let pcm = try MeetingPCM16WAVReader.readPCM16Data(from: wav)
        XCTAssertEqual(pcm.count, 2048)
        XCTAssertTrue(pcm.contains { $0 != 0 })
        XCTAssertEqual(engine.stopCallCount.get(), 2)
    }

    func testStopWhileResumeWaitsForThePreviousRoutePreventsLateCapture() async throws {
        let engine = ThreadRecordingMicOperator()
        let unblock = DispatchSemaphore(value: 0)
        engine.blockSecondStart = unblock
        defer { unblock.signal() }
        let mic = MicCaptureSource(engineOperator: engine, retryDelays: [0, 0], routeDebounce: 0, ensureAccess: {})
        try await mic.start()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        for _ in 0..<200 where engine.startCallCount.get() < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(engine.startCallCount.get(), 2)
        await mic.stop()
        var entered = false
        let resume = Task { @MainActor in
            entered = true
            try await mic.start()
        }
        for _ in 0..<200 where !entered { await Task.yield() }
        XCTAssertTrue(entered)
        await mic.stop()
        unblock.signal()
        try await resume.value
        XCTAssertEqual(engine.startCallCount.get(), 2)
        XCTAssertEqual(engine.stopCallCount.get(), 2, "The late engine start must be torn down")
    }

    func testEngineStartRunsOffMainThread() async throws {
        let engineOperator = ThreadRecordingMicOperator()
        let source = MicCaptureSource(
            engineOperator: engineOperator,
            ensureAccess: {}
        )

        try await source.start()

        XCTAssertEqual(
            engineOperator.startThread.get(), false,
            "engine start must run off the main thread (nil = never ran)"
        )
        await source.stop()
    }

    func testEngineStopRunsOffMainThread() async throws {
        let engineOperator = ThreadRecordingMicOperator()
        let source = MicCaptureSource(
            engineOperator: engineOperator,
            ensureAccess: {}
        )
        try await source.start()

        await source.stop()

        XCTAssertEqual(
            engineOperator.stopThread.get(), false,
            "engine stop must run off the main thread (nil = never ran)"
        )
    }

    /// `stop()` racing a suspended `start()` must not leave a live capture
    /// behind. Whichever way the race resolves — start bails before touching
    /// the engine, or starts and is torn back down — the invariant is
    /// "every startCapture is matched by a stopCapture".
    func testStopDuringStartLeavesNoLiveCapture() async throws {
        let engineOperator = ThreadRecordingMicOperator()
        let gate = AsyncGate()
        let source = MicCaptureSource(
            engineOperator: engineOperator,
            ensureAccess: { await gate.wait() }
        )

        let startTask = Task { try await source.start() }
        // Let start() reach and suspend inside the permission gate before
        // stop() arrives, so the race is really "stop during start".
        await Task.yield()
        await source.stop()
        gate.open()
        try await startTask.value

        XCTAssertEqual(
            engineOperator.startCallCount.get(),
            engineOperator.stopCallCount.get(),
            "a capture started concurrently with stop() must be torn back down"
        )
    }
}

// MARK: - Test doubles

/// Records which thread each engine operation ran on. First value wins so a
/// later legitimate off-main call cannot mask an initial main-thread one.
private final class ThreadRecordingMicOperator: NSObject, MicEngineOperating, @unchecked Sendable {
    var failBetween: ClosedRange<Int>?
    var blockSecondStart: DispatchSemaphore?
    private let lock = NSLock()
    private var callback: (@Sendable (AVAudioPCMBuffer) -> Void)?

    func send(_ buffer: AVAudioPCMBuffer) {
        let current = lock.withLock { callback }
        current?(buffer)
    }

    let startThread = FirstBoolBox()
    let stopThread = FirstBoolBox()
    let startCallCount = CounterBox()
    let stopCallCount = CounterBox()

    var configurationChangeObject: AnyObject { self }

    func startCapture(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        startThread.set(Thread.isMainThread)
        startCallCount.increment()
        if startCallCount.get() == 2, let blockSecondStart,
           blockSecondStart.wait(timeout: .now() + 5) != .success { throw CocoaError(.fileReadUnknown) }
        if failBetween?.contains(startCallCount.get()) == true { throw CocoaError(.fileReadUnknown) }
        lock.withLock { callback = onBuffer }
    }

    func stopCapture() {
        lock.withLock { callback = nil }
        stopThread.set(Thread.isMainThread)
        stopCallCount.increment()
    }
}

private final class FirstBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    func set(_ newValue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if value == nil { value = newValue }
    }

    func get() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        value += 1
    }

    func get() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Suspends waiters until opened — lets a test hold `start()` inside its
/// permission gate while `stop()` slips in.
private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated func open() {
        Task { await self.openInside() }
    }

    private func openInside() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
