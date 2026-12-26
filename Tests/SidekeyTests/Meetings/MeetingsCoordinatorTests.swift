import Security
import XCTest
@testable import Sidekey

/// Stage 1a skeleton tests for `MeetingsCoordinator`. The coordinator is the
/// wiring shell that subscribes the (still stubbed) detector / pill / recorder
/// / store protocols. At this stage only the feature-flag
/// gate is exercised: `start()` must be a no-op when `MeetingsConfig.isEnabled`
/// is `false`, and must subscribe the injected detector once when `true`.
///
/// Concrete implementations land in Stages 2-9; this test file pins the
/// contract so the rest of the feature can grow on top of a tested skeleton.
@MainActor
final class MeetingsCoordinatorTests: XCTestCase {
    /// In-test isolated `UserDefaults` suite so flipping
    /// `MeetingsConfig.isEnabled` here never leaks into the user's real
    /// preferences or pollutes other tests in the same process.
    private var testDefaults: UserDefaults!
    private var defaultsSuiteName: String!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "com.sidekey.meetings.tests.\(UUID().uuidString)"
        // `UserDefaults(suiteName:)` is the documented way to get an
        // isolated defaults store; force-unwrap is safe because the
        // suite name is non-nil and unique per test instance.
        testDefaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDown() {
        testDefaults.removePersistentDomain(forName: defaultsSuiteName)
        testDefaults = nil
        defaultsSuiteName = nil
        super.tearDown()
    }

    // A silent WAV still contains recorded frames. An empty chunk list
    // cannot stand in for a completed part in Reconnect tests.
    private func silentPart(_ id: UUID, seconds: Int) throws -> MeetingRecorder.FinalizedEvent {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("chunk-000.wav")
        try TurnAudioBuffer.wav(fromPCM16: Data(repeating: 0, count: seconds * 32000)).write(to: url)
        return .init(meetingId: id, chunkURLs: [url], totalDurationSeconds: Double(seconds), reason: .autoEnd)
    }

    func testEmptyAutoEndOffersNewRecordingAndRejectsStaleReconnect() async throws {
        let buffer = StubBuffer(), next = UUID(), empty = UUID()
        let pill = MeetingPillController(buffer: buffer)
        let processor = RecordingMeetingDirectProcessor(active: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = TestMicSource()
        let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
            detector: StubMeetingDetector(), pill: pill, buffer: buffer, recorderFactory: { _ in
                MeetingRecorder(micSource: mic, systemSource: TestSystemSource(),
                                micInUseProbe: TestMicInUse(), stagingRoot: root)
            }, stagingRoot: { root }, directProcessor: processor, meetingsEnabled: { true })
        await coordinator.handleFinalizedEvent(.init(meetingId: empty, chunkURLs: [],
                                                     totalDurationSeconds: 0, reason: .autoEnd))
        await coordinator.handleDetectorEvent(.triggered(meetingId: next))
        guard case .suggesting(let offered, _) = pill.state else { return XCTFail("Expected fresh call") }
        XCTAssertEqual(offered, next)
        await coordinator.handlePillEvent(.reconnect(previousMeetingId: empty, gapSeconds: 1, bufferSnapshot: Data()))
        XCTAssertFalse(coordinator.isRecording)
        await coordinator.handlePillEvent(.accept(meetingId: next, bufferSnapshot: Data()))
        mic.feed(Array(repeating: 0.25, count: 16000))
        await coordinator.handleStop(meetingId: next, reason: .user)
        await waitFor(condition: { processor.calls.count == 1 }, timeout: 2)
        XCTAssertEqual(processor.calls.map(\.meetingId), [next])
        XCTAssertNil(processor.calls.first?.continuation)
        let entry = try XCTUnwrap(MeetingFinalizeManifestStore().scan(stagingRoot: root).first)
        XCTAssertEqual(entry.manifest.durationSeconds, 1)
        XCTAssertNil(entry.manifest.continuation)
    }

    // MARK: - Feature flag gating

    func test_config_defaults_to_enabled_for_rollout() {
        let config = MeetingsConfig(defaults: testDefaults)

        XCTAssertTrue(
            config.isEnabled,
            "Missing UserDefaults key should run the prod detector by default."
        )
    }

    func test_config_explicit_false_remains_kill_switch() {
        let config = MeetingsConfig(defaults: testDefaults)

        config.isEnabled = false

        XCTAssertFalse(config.isEnabled)
    }

    func test_rounded_duration_seconds_rounds_nonzero_audio_up() {
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(0), 0)
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(-1), 0)
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(.nan), 0)
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(0.01), 1)
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(1.0), 1)
        XCTAssertEqual(MeetingsCoordinator.roundedDurationSeconds(1.01), 2)
    }

    func test_start_is_noop_when_disabled() {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = false

        let detector = StubMeetingDetector()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            meetingsEnabled: { true }
        )

        coordinator.start()

        XCTAssertEqual(detector.subscribeCallCount, 0)
    }

    func test_start_wires_detector_when_enabled() {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubMeetingDetector()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            meetingsEnabled: { true }
        )

        coordinator.start()

        XCTAssertEqual(detector.subscribeCallCount, 1)
    }

    // MARK: - Per-user meetingsEnabled gate (E4)

    /// OFF path: when the per-user meetingsEnabled flag is false, start()
    /// must NOT subscribe the detector even if the ops kill-switch is on.
    func test_start_noOp_whenMeetingsDisabled() {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubMeetingDetector()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            meetingsEnabled: { false }
        )

        coordinator.start()

        XCTAssertEqual(detector.subscribeCallCount, 0,
                       "start() must be a no-op when per-user meetingsEnabled is false")
    }

    /// ON path: when both the ops kill-switch and the per-user flag are
    /// true, start() must subscribe the detector exactly once.
    func test_start_subscribes_whenMeetingsEnabled() {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubMeetingDetector()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            meetingsEnabled: { true }
        )

        coordinator.start()

        XCTAssertEqual(detector.subscribeCallCount, 1,
                       "start() must subscribe the detector when both ops flag and per-user flag are true")
    }

    /// Disabling automatic suggestions ignores subsequent detector events.
    func test_stop_ignoresDetectorEvents() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { true }
        )
        coordinator.start()

        // Verify wired: trigger should propagate before stop().
        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))
        await waitFor(condition: {
            if case .suggesting = pill.state { return true }
            return false
        }, timeout: 1.0)

        // Dismiss so pill goes back to hidden.
        await pill._testTapDismiss()
        await waitFor(condition: { pill.state == .hidden }, timeout: 1.0)

        // Disable automatic suggestions.
        coordinator.stop()

        // Give a brief window for any stale tasks to drain.
        try await Task.sleep(nanoseconds: 20_000_000)

        // The next detector event must not show a suggestion.
        detector.feed(.triggered(meetingId: UUID()))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(pill.state, .hidden,
                       "After stop(), detector events must not reach the pill")
    }

    func test_detectorAndPillStillDeliverEventsAfterOffOnCycle() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)
        var capabilityOn = true
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { capabilityOn }
        )
        coordinator.start()
        let first = UUID()
        detector.feed(.triggered(meetingId: first))
        await waitFor(condition: {
            if case .suggesting(let id, _) = pill.state { return id == first }
            return false
        }, timeout: 1.0)
        await pill._testTapDismiss()
        await waitFor(condition: { detector.cooldownCalls == 1 }, timeout: 1.0)
        XCTAssertEqual(detector.cooldownCalls, 1, "Both streams must be live before toggling the setting")
        // Both existing consumers have received an event and are waiting for the next one.
        try await Task.sleep(for: .milliseconds(50))

        capabilityOn = false
        coordinator.stop()
        detector.feed(.triggered(meetingId: UUID()))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(pill.state, .hidden)

        capabilityOn = true
        coordinator.start()
        let second = UUID()
        detector.feed(.triggered(meetingId: second))
        await waitFor(condition: {
            if case .suggesting(let id, _) = pill.state { return id == second }
            return false
        }, timeout: 1.0)
        guard case .suggesting(let shown, _) = pill.state, shown == second else {
            return XCTFail("The detector must show new suggestions after re-enabling Meeting Notes")
        }
        await pill._testTapDismiss()
        await waitFor(condition: { detector.cooldownCalls == 2 }, timeout: 1.0)
        XCTAssertEqual(detector.cooldownCalls, 2, "The same pill stream must deliver actions exactly once")
    }

    func test_manualOptInPromptStillRespondsAfterDisablingMeetings() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)
        var capabilityOn = true
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { capabilityOn }
        )
        coordinator.start()
        detector.feed(.triggered(meetingId: UUID()))
        await waitFor(condition: {
            if case .suggesting = pill.state { return true }
            return false
        }, timeout: 1.0)
        guard case .suggesting = pill.state else { return XCTFail("Expected a detector suggestion") }
        try await Task.sleep(for: .milliseconds(50))

        capabilityOn = false
        coordinator.stop()
        XCTAssertEqual(pill.state, .hidden, "Turning off Meeting Notes removes the old automatic suggestion")
        await coordinator.toggleManualRecording()
        guard case .suggesting = pill.state else { return XCTFail("Expected a manual opt-in prompt") }
        await pill._testTapDismiss()
        await waitFor(condition: { detector.cooldownCalls == 1 }, timeout: 1.0)
        XCTAssertEqual(detector.cooldownCalls, 1, "The manual opt-in prompt still receives actions")
    }

    // MARK: - Protocol smoke test

    /// Smoke test: forces the compiler to materialise every protocol surface
    /// the Stage 1a skeleton exposes. If any signature changes between
    /// stages (e.g. concrete detector adds an argument), this test stops
    /// compiling and we revisit the contract intentionally.
    func test_meetings_feature_protocols_compile() {
        let detector: MeetingDetectorProtocol = StubMeetingDetector()
        let pill: MeetingPillDisplaying = StubMeetingPill()
        let recorder: MeetingRecording = StubMeetingRecorder()
        let store: MeetingsStoring = StubMeetingsStore()

        // Type-erase via Any so the compiler does not strip the bindings
        // as unused. The assertion is purely a "the bindings exist"
        // check; the real behaviour lives in Stages 2-9.
        let surfaces: [Any] = [detector, pill, recorder, store]
        XCTAssertEqual(surfaces.count, 4)
    }

    // MARK: - Manual toggle: capability-off enable prompt (⌥M / Record tile)

    /// ⌥M (or the Record tile) with the Meeting Notes capability OFF must not
    /// be a silent no-op: `toggleManualRecording()` shows the standard nudge
    /// as an enable prompt — spinning up the pill consumer that `start()`
    /// never launched (it is gated on the capability) — and accepting the
    /// nudge flips the capability on (opt-in) and starts the recorder in the
    /// same gesture.
    func test_manual_toggle_capability_off_shows_prompt_and_accept_opts_in() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-coordinator-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let mic = TestMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()
        var factoryCalls: [UUID] = []
        let factory: MeetingsCoordinator.RecorderFactory = { meetingId in
            factoryCalls.append(meetingId)
            return MeetingRecorder(
                micSource: mic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 60,
                sampleRate: 16_000
            )
        }

        // Capability starts OFF and flips through the injected opt-in seam —
        // the same seam production wires to `UserPreferencesCache`.
        var capabilityOn = false
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            recorderFactory: factory,
            meetingsEnabled: { capabilityOn },
            enableMeetingsCapability: { capabilityOn = true }
        )
        // Mirrors production: AppDelegate always calls start(), but with the
        // capability off it is a gated no-op (no consumers spun up).
        coordinator.start()

        await coordinator.toggleManualRecording()

        guard case .suggesting = pill.state else {
            return XCTFail("capability-off toggle must show the enable nudge; got \(pill.state)")
        }
        XCTAssertFalse(coordinator.isRecording, "recording must not start before the user accepts")
        XCTAssertFalse(capabilityOn, "capability must not flip before the user accepts")

        await pill._testTapAccept()

        await waitFor(
            condition: { capabilityOn && coordinator.isRecording },
            timeout: 2.0
        )
        XCTAssertTrue(capabilityOn, "accepting the enable nudge IS the opt-in")
        XCTAssertEqual(factoryCalls.count, 1, "accept must start the recorder")
        if case .recording = pill.state {} else {
            XCTFail("pill must be .recording after accept; got \(pill.state)")
        }
    }

    // MARK: - Stage 3 wiring integration test

    /// Stage 3 integration: end-to-end wire-up of detector → pill +
    /// buffer, including the reverse path of pill dismiss → buffer.gc +
    /// detector.engageCooldown.
    ///
    /// The test exercises four observable contracts:
    ///
    /// 1. Feeding `.triggered` onto the detector's event stream causes
    ///    the buffer to `start()` and the pill to enter `.suggesting`.
    /// 2. Hitting the pill's No-button (test seam) causes the buffer to
    ///    `gc()` AND the detector's `engageCooldown()` to be called.
    /// 3. Hitting the pill's Yes-button causes the coordinator to emit
    ///    an `AcceptEvent` on its `acceptEvents` stream carrying the
    ///    snapshot bytes for Stage 4 MeetingRecorder.
    /// 4. The feature-flag is still respected — with the flag off the
    ///    wiring does nothing, even when pill and buffer are injected.
    // MARK: - Stage 4: accept event spins up recorder, transitions pill

    /// Stage 4 contract: when the pill emits `.accept`, the coordinator
    /// (a) yields an AcceptEvent on its own stream (Stage 3 contract,
    /// preserved), AND (b) calls the recorder factory with the
    /// meetingId, calls `start()` on the returned recorder, transitions
    /// the pill to `.recording`, and the `isRecording` flag goes true.
    func test_accept_event_starts_recorder_and_transitions_pill_to_recording() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-coordinator-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let mic = TestMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()

        // Capture the factory invocation so the test can assert the
        // coordinator went through the recorder path on accept.
        var factoryCalls: [UUID] = []
        let factory: MeetingsCoordinator.RecorderFactory = { meetingId in
            factoryCalls.append(meetingId)
            return MeetingRecorder(
                micSource: mic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 60,
                sampleRate: 16_000
            )
        }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            recorderFactory: factory,
            meetingsEnabled: { true }
        )
        coordinator.start()

        XCTAssertFalse(coordinator.isRecording, "isRecording is false before any accept")

        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))
        await waitFor(condition: {
            if case .suggesting = pill.state { return true }
            return false
        }, timeout: 1.0)

        await pill._testTapAccept()

        await waitFor(
            condition: {
                if case .recording(let id, _, _) = pill.state, id == meetingId {
                    return coordinator.isRecording
                }
                return false
            },
            timeout: 2.0
        )

        XCTAssertEqual(factoryCalls, [meetingId],
                       "Factory must be called exactly once with the accepted meetingId")
        XCTAssertTrue(coordinator.isRecording,
                      "isRecording must flip true after recorder start")
        switch pill.state {
        case .recording(let id, _, _):
            XCTAssertEqual(id, meetingId, "Pill must reflect the recorder's meetingId")
        default:
            XCTFail("Pill must be in .recording after accept; got \(pill.state)")
        }
    }

    /// Stage 4 contract: auto-end watcher fires inside the recorder when
    /// the mic-in-use probe reports `false` for longer than the threshold;
    /// the coordinator observes the FinalizedEvent on the recorder's
    /// stream, clears `isRecording`, hides the pill.
    func test_auto_end_finalizes_recorder_and_hides_pill() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-coordinator-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let mic = TestMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()
        let factory: MeetingsCoordinator.RecorderFactory = { _ in
            // Short auto-end threshold (and no startup grace) so the
            // test does not wait 10s.
            MeetingRecorder(
                micSource: mic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 0.1,
                autoEndStartupGraceSeconds: 0,
                sampleRate: 16_000
            )
        }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            recorderFactory: factory,
            meetingsEnabled: { true }
        )
        coordinator.start()

        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))
        await waitFor(condition: {
            if case .suggesting = pill.state { return true }
            return false
        }, timeout: 1.0)
        await pill._testTapAccept()

        // Wait until the recorder actually starts.
        await waitFor(condition: {
            coordinator.isRecording && {
                if case .recording = pill.state { return true }
                return false
            }()
        }, timeout: 2.0)

        // Model a real call lifecycle. The initial cached `false` is not a
        // meeting-end signal; auto-end arms only after an active mic is later
        // released.
        micInUse.feed(true)
        micInUse.feed(false)

        // Wait for the coordinator to observe FinalizedEvent + clean up.
        await waitFor(condition: {
            !coordinator.isRecording && pill.state == .hidden
        }, timeout: 2.0)

        XCTAssertFalse(coordinator.isRecording,
                       "isRecording must flip false after auto-end FinalizedEvent")
        XCTAssertEqual(pill.state, .hidden,
                       "Pill must be hidden after auto-end finalize")
    }

    /// A rejoin well inside the 3-minute grace is a deliberate user
    /// return — the coordinator must ask via the Reconnect pill, not
    /// resume on its own.
    func test_rejoin_inside_grace_offers_previous_meeting_reconnect() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)
        let clock = MovableClock()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { true },
            now: { clock.now }
        )

        let previousId = UUID()
        await coordinator.handleFinalizedEvent(try silentPart(previousId, seconds: 42))

        // Well inside the grace period.
        clock.advance(by: 20)

        let freshDetectorId = UUID()
        await coordinator.handleDetectorEvent(.triggered(meetingId: freshDetectorId))

        guard case .suggestingReconnect(
            let shownDetectorId,
            let shownPreviousId,
            let gapSeconds,
            _
        ) = pill.state else {
            return XCTFail("Expected reconnect suggestion, got \(pill.state)")
        }
        XCTAssertEqual(shownDetectorId, freshDetectorId)
        XCTAssertEqual(shownPreviousId, previousId)
        XCTAssertEqual(gapSeconds, 20, accuracy: 0.5)
        XCTAssertLessThan(gapSeconds, MeetingsConfig.reconnectGracePeriodSeconds)
    }

    func test_rejoin_during_finalize_cleanup_keeps_the_reconnect_prompt_visible() async throws {
        let buffer = GatedFinalizeCleanupBuffer()
        let pill = MeetingPillController(buffer: buffer)
        let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
            detector: StubMeetingDetector(), pill: pill, buffer: buffer, meetingsEnabled: { true })
        let id = UUID()
        let part = try silentPart(id, seconds: 42)
        let cleanup = Task { await coordinator.handleFinalizedEvent(part) }
        for _ in 0..<100 {
            if await buffer.enteredGC { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let entered = await buffer.enteredGC
        XCTAssertTrue(entered)
        await coordinator.handleDetectorEvent(.triggered(meetingId: UUID()))
        await buffer.releaseGC()
        await cleanup.value
        guard case .suggestingReconnect(_, let previous, _, _) = pill.state else {
            return XCTFail("Finalize cleanup must not hide a newer Reconnect prompt: \(pill.state)")
        }
        XCTAssertEqual(previous, id)
    }

    func test_rejoin_at_179_seconds_offers_reconnect_but_181_starts_a_new_note() async throws {
        XCTAssertEqual(MeetingsConfig.reconnectGracePeriodSeconds, 180)
        for gap in [179.0, 181.0] {
            let clock = MovableClock()
            let buffer = StubBuffer()
            let pill = MeetingPillController(buffer: buffer)
            let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
                detector: StubMeetingDetector(), pill: pill, buffer: buffer,
                meetingsEnabled: { true }, now: { clock.now })
            let previous = UUID()
            await coordinator.handleFinalizedEvent(try silentPart(previous, seconds: 30))
            clock.advance(by: gap)
            let fresh = UUID()
            await coordinator.handleDetectorEvent(.triggered(meetingId: fresh))
            if gap < 180 {
                guard case .suggestingReconnect(_, let old, _, _) = pill.state else {
                    return XCTFail("Reconnect must stay available for three minutes")
                }
                XCTAssertEqual(old, previous)
            } else {
                guard case .suggesting(let id, _) = pill.state else {
                    return XCTFail("A later call must offer a new note")
                }
                XCTAssertEqual(id, fresh)
            }
        }
    }

    func test_recovery_uses_latest_manifest_after_an_earlier_part_finishes() async throws {
        for finalizeDuringRecovery in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let firstId = UUID(), secondId = UUID()
            let manifests = MeetingFinalizeManifestStore()
            func stage(_ id: UUID, start: Double, final: Bool) throws -> MeetingFinalizeManifest {
                let dir = root.appendingPathComponent(id.uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try TurnAudioBuffer.wav(fromPCM16: Data(repeating: 1, count: 32000)).write(to: dir.appendingPathComponent("chunk-000.wav"))
                let manifest = MeetingFinalizeManifest(recorderMeetingId: id,
                    startedAt: Date(timeIntervalSince1970: start), endedAt: Date(timeIntervalSince1970: start),
                    durationSeconds: final ? 1 : 0, language: "en", chunkFileNames: ["chunk-000.wav"], isFinal: final)
                try manifests.write(manifest, to: dir)
                return manifest
            }
            _ = try stage(firstId, start: 1000, final: true)
            _ = try stage(secondId, start: 1100, final: false)
            let processor = RecordingMeetingDirectProcessor(active: true)
            processor.onProcess = { event in
                if finalizeDuringRecovery && event.meetingId == firstId {
                    let finalized = MeetingFinalizeManifest(recorderMeetingId: secondId,
                        startedAt: Date(timeIntervalSince1970: 1100), endedAt: Date(timeIntervalSince1970: 1101),
                        durationSeconds: 1, language: "ru", chunkFileNames: ["chunk-000.wav"], isFinal: true)
                    try? manifests.write(finalized, to: root.appendingPathComponent(secondId.uuidString))
                }
            }
            let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
                detector: StubMeetingDetector(), stagingRoot: { root }, directProcessor: processor,
                meetingsEnabled: { true })
            await coordinator.recoverFinalizeManifestsOnLaunch()
            XCTAssertEqual(processor.calls.map(\.meetingId), [firstId, secondId])
            XCTAssertEqual(processor.calls.last?.language, finalizeDuringRecovery ? "ru" : "en",
                "Stop's final language supersedes the startup snapshot")
            XCTAssertEqual(processor.calls.last?.endedAt, Date(timeIntervalSince1970: 1101),
                "A recovered partial recording must include its recorded duration in the end time")
        }
    }

    func test_duplicate_finalize_does_not_reset_edited_metadata_or_call_processor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingsStore(rootDirectory: root)
        let id = UUID(), start = Date(timeIntervalSince1970: 1000)
        _ = try await store.storeProcessedRecording(recordingId: id, startedAt: start,
            endedAt: start.addingTimeInterval(42), duration: 42, title: "Original",
            markdown: "# Original", transcript: [], continuation: nil)
        _ = try await store.update(id: id, markdown: "# Edited", version: 7)
        let before = try await store.list().first
        let processor = RecordingMeetingDirectProcessor(active: true)
        let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
            detector: StubMeetingDetector(), meetingsStore: store, directProcessor: processor,
            meetingsEnabled: { true })
        await coordinator.dispatchFinalizedForProcessing(event: .init(meetingId: id, chunkURLs: [],
            totalDurationSeconds: 1, reason: .user), startedAt: Date())
        let after = try await store.list().first
        XCTAssertEqual(after?.serverVersion, before?.serverVersion)
        XCTAssertEqual(after?.durationSeconds, before?.durationSeconds)
        XCTAssertEqual(after?.startedAt, before?.startedAt)
        XCTAssertTrue(processor.calls.isEmpty)
        await store.close()
    }

    func test_processing_parts_of_one_meeting_is_serial_and_keeps_each_manifest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let processor = RecordingMeetingDirectProcessor(active: true)
        processor.delaySeconds = 0.1
        let coordinator = MeetingsCoordinator(config: MeetingsConfig(defaults: testDefaults),
            detector: StubMeetingDetector(), directProcessor: processor, meetingsEnabled: { true })
        let parent = UUID(), secondId = UUID()
        func event(_ id: UUID) throws -> MeetingRecorder.FinalizedEvent {
            let dir = root.appendingPathComponent(id.uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("chunk-000.wav")
            try Data([0]).write(to: url)
            return .init(meetingId: id, chunkURLs: [url], totalDurationSeconds: 10, reason: .autoEnd)
        }
        let first = try event(parent), second = try event(secondId)
        let firstJob = Task {
            await coordinator.dispatchFinalizedForProcessing(event: first, startedAt: Date())
        }
        await waitFor(condition: { processor.calls.count == 1 }, timeout: 1)
        var firstFinishedBeforeSecond = false
        processor.onProcess = { event in
            if event.meetingId == secondId { firstFinishedBeforeSecond = processor.finishedIds.contains(parent) }
        }
        let secondJob = Task {
            await coordinator.dispatchFinalizedForProcessing(event: second, startedAt: Date(),
                continuation: .init(meetingId: parent, precedingRecordingId: parent,
                    startedAt: Date(), audioOffsetSeconds: 10, gapSeconds: 120))
        }
        await waitFor(condition: {
            MeetingFinalizeManifestStore().manifestExists(in: root.appendingPathComponent(secondId.uuidString))
        }, timeout: 1)
        XCTAssertEqual(processor.calls.count, 1, "Second part waits while its manifest is durable")
        await firstJob.value
        await secondJob.value
        XCTAssertTrue(firstFinishedBeforeSecond)
        XCTAssertEqual(processor.calls.map(\.meetingId), [parent, secondId])
        XCTAssertEqual(processor.calls.last?.continuation?.meetingId, parent)
    }

    /// Whytap cannot tell "the user rejoined THIS meeting" from "the user
    /// walked into a different one" — a real Teams → Zoom hop re-fired 7
    /// seconds after the auto-end and got silently glued onto the previous
    /// recording (two meetings, one transcript, one summary). Resuming is
    /// the user's call, so every re-fire inside the grace window asks via
    /// the Notes / Reconnect / Skip pill, however fast it lands.
    func test_immediate_rejoin_after_auto_end_asks_before_resuming() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-rejoin-asks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        // A working factory: the coordinator *could* resume on its own here,
        // so a passing assertion means it chose to ask, not that it failed.
        let mic = TestMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()
        let factoryIds = FactoryIdBox()
        let factory: MeetingsCoordinator.RecorderFactory = { meetingId in
            factoryIds.ids.append(meetingId)
            return MeetingRecorder(
                micSource: mic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 60,
                sampleRate: 16_000
            )
        }

        let clock = MovableClock()
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            pill: pill,
            buffer: buffer,
            recorderFactory: factory,
            meetingsEnabled: { true },
            now: { clock.now }
        )

        let previousId = UUID()
        await coordinator.handleFinalizedEvent(try silentPart(previousId, seconds: 21))

        // The gap measured in the field between leaving Teams and the Zoom
        // call re-arming the detector.
        clock.advance(by: 7)
        let freshDetectorId = UUID()
        await coordinator.handleDetectorEvent(.triggered(meetingId: freshDetectorId))

        XCTAssertFalse(
            coordinator.isRecording,
            "an immediate rejoin must not resume the previous recording on its own"
        )
        XCTAssertTrue(
            factoryIds.ids.isEmpty,
            "no recorder may start before the user answers the pill"
        )
        guard case .suggestingReconnect(
            let shownDetectorId,
            let shownPreviousId,
            let gapSeconds,
            _
        ) = pill.state else {
            return XCTFail("Expected reconnect suggestion, got \(pill.state)")
        }
        XCTAssertEqual(shownDetectorId, freshDetectorId)
        XCTAssertEqual(shownPreviousId, previousId)
        XCTAssertEqual(gapSeconds, 7, accuracy: 0.5)
    }

    /// While a user-accepted Reconnect is still suspended inside
    /// `recorder.start()` the coordinator has no `activeRecorder` yet — a
    /// manual ⌥M toggle in that window must treat the start as in flight
    /// (no-op), not spin up a second recorder that later fights the first
    /// over coordinator ownership.
    func test_manual_toggle_during_reconnect_start_does_not_double_start() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-inflight-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let gatedMic = GatedMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()
        let factoryIds = FactoryIdBox()
        let clock = MovableClock()
        let processor = RecordingMeetingDirectProcessor(active: true)
        let factory: MeetingsCoordinator.RecorderFactory = { meetingId in
            factoryIds.ids.append(meetingId)
            return MeetingRecorder(
                micSource: gatedMic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 60,
                sampleRate: 16_000
            )
        }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            pill: pill,
            buffer: buffer,
            recorderFactory: factory, stagingRoot: { stagingRoot }, directProcessor: processor,
            meetingsEnabled: { true }, now: { clock.now }
        )

        let previousId = UUID()
        await coordinator.handleFinalizedEvent(try silentPart(previousId, seconds: 21))

        clock.advance(by: 179)
        await coordinator.handleDetectorEvent(.triggered(meetingId: UUID()))
        clock.advance(by: 10)
        // The full decision window remains available even though the user
        // answers just after the original three-minute candidate deadline.
        // The user answered the pill with Reconnect; its recorder start is
        // gated inside the audio stack.
        let reconnect = Task {
            await coordinator.handlePillEvent(.reconnect(
                previousMeetingId: previousId,
                gapSeconds: 179,
                bufferSnapshot: Data()
            ))
        }
        await waitFor(condition: { factoryIds.ids.count == 1 }, timeout: 1.0)

        await coordinator.recoverFinalizeManifestsOnLaunch()
        XCTAssertEqual(processor.calls.count, 1, "Wake recovery must skip a part still starting")
        // Manual toggle lands while that start is still suspended. Run it as
        // its own task: in the buggy world it spawns a second recorder that
        // also suspends on the gate, and an inline await here would deadlock
        // the test before the assertion.
        let toggle = Task {
            await coordinator.toggleManualRecording()
        }
        // Give the toggle a beat to reach the in-flight window in both the
        // fixed (no-op) and buggy (second factory call) worlds.
        try? await Task.sleep(nanoseconds: 150_000_000)

        gatedMic.open()
        await reconnect.value
        await toggle.value

        XCTAssertTrue(coordinator.isRecording)
        XCTAssertNotEqual(factoryIds.ids.first, previousId, "Continuation must use fresh audio/checkpoints")
        await coordinator.recoverFinalizeManifestsOnLaunch()
        XCTAssertEqual(processor.calls.count, 1, "Wake recovery must skip a live part")
        XCTAssertEqual(
            factoryIds.ids.count, 1,
            "manual toggle during an in-flight start must not create a second recorder"
        )
        gatedMic.feed(Array(repeating: 0.4, count: 1600))
        await coordinator.handleStop(meetingId: factoryIds.ids[0], reason: .autoEnd)
        await waitFor(condition: { processor.calls.count == 2 }, timeout: 1)
        XCTAssertEqual(processor.calls.last?.continuation?.meetingId, previousId)
        XCTAssertEqual(processor.calls.last?.continuation?.audioOffsetSeconds, 21)
        clock.advance(by: 1)
        await coordinator.handleDetectorEvent(.triggered(meetingId: UUID()))
        guard case .suggestingReconnect(_, let logicalId, _, _) = pill.state else {
            return XCTFail("Another rejoin must still target the original meeting")
        }
        XCTAssertEqual(logicalId, previousId)
    }


    func test_reconnect_marker_is_inserted_at_segment_boundary() {
        let transcript = [
            TranscriptSegment(speaker: "A", start: 0, end: 2, text: "Hello"),
            TranscriptSegment(speaker: "B", start: 12, end: 14, text: "Back")
        ]
        let result = MeetingsCoordinator.insertingReconnectMarkers(
            [.init(afterAudioSeconds: 10, gapSeconds: 94)],
            into: transcript
        )

        XCTAssertEqual(result.map(\.text), ["Hello", "Reconnected after 1m 34s", "Back"])
        XCTAssertEqual(result[1].start, 10)
        XCTAssertEqual(result[1].speaker, "Whytap")
    }

    func test_detector_to_pill_wiring() async {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let expectedSnapshot = Data([0x01, 0x02, 0x03, 0x04])
        buffer.setSnapshotReturn(expectedSnapshot)
        let pill = MeetingPillController(buffer: buffer)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { true }
        )

        coordinator.start()

        // (1) Feed a trigger event onto the detector's stream.
        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))

        // Wait for the coordinator's draining task to observe the event
        // and propagate to buffer + pill. We poll with a short deadline
        // so a regression manifests as a quick failure, not a hang.
        await waitFor(
            condition: {
                guard buffer.startCalls >= 1 else { return false }
                guard case .suggesting(let id, _) = pill.state else { return false }
                return id == meetingId
            },
            timeout: 1.0
        )

        XCTAssertGreaterThanOrEqual(buffer.startCalls, 1,
                                    "Trigger must call buffer.start()")
        switch pill.state {
        case .suggesting(let id, _):
            XCTAssertEqual(id, meetingId)
        default:
            XCTFail("Expected pill.state == .suggesting, got \(pill.state)")
        }

        // (2) Dismiss via the pill's No-button seam. Expect buffer.gc()
        // and detector.engageCooldown() to be called by the coordinator
        // in reaction to the pill's `.dismiss` event.
        await pill._testTapDismiss()

        await waitFor(
            condition: { buffer.gcCalls >= 1 && detector.cooldownCalls >= 1 },
            timeout: 1.0
        )

        XCTAssertGreaterThanOrEqual(buffer.gcCalls, 1,
                                    "Dismiss must call buffer.gc()")
        XCTAssertGreaterThanOrEqual(detector.cooldownCalls, 1,
                                    "Dismiss must call detector.engageCooldown()")
        XCTAssertEqual(pill.state, .hidden,
                       "Pill must be hidden after dismiss")

        // (3) Accept flow: re-trigger, hit Yes-button, expect an
        // AcceptEvent on the coordinator's acceptEvents stream.
        let secondMeetingId = UUID()
        detector.feed(.triggered(meetingId: secondMeetingId))
        await waitFor(
            condition: {
                if case .suggesting(let id, _) = pill.state {
                    return id == secondMeetingId
                }
                return false
            },
            timeout: 1.0
        )

        // Drain one event from acceptEvents with a small deadline.
        let acceptStream = coordinator.acceptEvents
        let acceptTask = Task<MeetingsCoordinator.AcceptEvent?, Never> {
            for await event in acceptStream {
                return event
            }
            return nil
        }
        await pill._testTapAccept()
        let accept = await withTimeout(seconds: 1.0) {
            await acceptTask.value
        }
        acceptTask.cancel()

        XCTAssertNotNil(accept, "Expected an AcceptEvent within 1s")
        XCTAssertEqual(accept?.meetingId, secondMeetingId)
        XCTAssertEqual(accept?.bufferSnapshot, expectedSnapshot)
    }

    func test_context_end_hides_suggestion_without_cooldown() async {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            meetingsEnabled: { true }
        )

        coordinator.start()

        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))
        await waitFor(
            condition: {
                guard buffer.startCalls >= 1 else { return false }
                guard case .suggesting(let id, _) = pill.state else { return false }
                return id == meetingId
            },
            timeout: 1.0
        )

        detector.feed(.contextEnded)

        await waitFor(
            condition: { pill.state == .hidden && buffer.gcCalls >= 1 },
            timeout: 1.0
        )

        XCTAssertEqual(pill.state, .hidden)
        XCTAssertGreaterThanOrEqual(buffer.gcCalls, 1)
        XCTAssertEqual(
            detector.cooldownCalls,
            0,
            "Leaving the meeting should clear the suggestion without treating it as a user Skip."
        )
    }

    // MARK: - Finalized event -> local processing pipeline

    /// `handleFinalizedEvent` (user Stop) hands the recorded chunks to the
    /// configured processor in a detached task and returns immediately.
    /// Before processing starts a `manifest.json` is written next to the
    /// chunks so an app quit mid-processing keeps the recording recoverable.
    /// The spy processor never cleans the staging dir up (the real ones do),
    /// which lets the test observe that manifest afterwards.
    func test_handle_finalized_event_dispatches_to_processor_and_persists_manifest() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        PrivacyPreferences(defaults: testDefaults).selectedLanguage = AppLanguage.find(code: "ru")

        let detector = StubMeetingDetector()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let recorderId = UUID()
        let recorderDir = tempRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        let chunk0URL = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let chunk1URL = try writeChunk(name: "chunk-001.wav", bytes: [0x02], in: recorderDir)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        let event = MeetingRecorder.FinalizedEvent(
            meetingId: recorderId,
            chunkURLs: [chunk0URL, chunk1URL],
            totalDurationSeconds: 60,
            reason: .user
        )

        await coordinator.handleFinalizedEvent(event)

        // Processing runs inside a `Task.detached`; poll until the processor
        // has been reached before asserting on it.
        await waitFor(condition: { directProcessor.calls.count == 1 }, timeout: 2.0)

        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertEqual(directProcessor.calls.first?.meetingId, recorderId)
        XCTAssertEqual(directProcessor.calls.first?.chunkURLs, [chunk0URL, chunk1URL])
        XCTAssertEqual(directProcessor.calls.first?.language, "ru")
        XCTAssertEqual(directProcessor.calls.first?.reason, .user)

        let manifestStore = MeetingFinalizeManifestStore()
        XCTAssertTrue(
            manifestStore.manifestExists(in: recorderDir),
            "manifest must be written next to the chunks before processing"
        )
        let scanned = manifestStore.scan(stagingRoot: tempRoot)
        XCTAssertEqual(scanned.count, 1)
        XCTAssertEqual(scanned.first?.manifest.recorderMeetingId, recorderId)
        XCTAssertEqual(scanned.first?.manifest.durationSeconds, 60)
        XCTAssertEqual(scanned.first?.manifest.language, "ru")
        XCTAssertEqual(scanned.first?.manifest.isFinal, true)
        XCTAssertEqual(
            scanned.first?.manifest.chunkFileNames,
            ["chunk-000.wav", "chunk-001.wav"]
        )
    }

    func test_handle_finalized_event_noop_when_flag_off() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = false

        let detector = StubMeetingDetector()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-tests-off-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempRoot, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        let chunkURL = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: tempRoot)
        let event = MeetingRecorder.FinalizedEvent(
            meetingId: UUID(),
            chunkURLs: [chunkURL],
            totalDurationSeconds: 30,
            reason: .user
        )

        await coordinator.handleFinalizedEvent(event)
        // Give the detached dispatch a window to (wrongly) reach the processor.
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(directProcessor.calls.isEmpty, "Feature off must not process the recording")
        XCTAssertFalse(
            MeetingFinalizeManifestStore().manifestExists(in: tempRoot),
            "Feature off must not stage a manifest"
        )
    }

    /// The BYOK route: an active direct processor receives the finalized
    /// event with the recording's absolute start and the pinned language,
    /// and a successful run broadcasts `.newMeetingAvailable`.
    func test_dispatch_routes_to_direct_processor_and_emits_new_meeting() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true
        PrivacyPreferences(defaults: testDefaults).selectedLanguage = AppLanguage.find(code: "ru")

        let detector = StubMeetingDetector()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events { return event }
            return nil
        }

        let meetingId = UUID()
        let startedAt = Date(timeIntervalSince1970: 1_700_500_000)
        await coordinator.dispatchFinalizedForProcessing(
            event: MeetingRecorder.FinalizedEvent(
                meetingId: meetingId,
                chunkURLs: [],
                totalDurationSeconds: 60,
                reason: .user
            ),
            startedAt: startedAt
        )

        let emitted = await withTimeout(seconds: 1.0) { await eventTask.value }
        eventTask.cancel()

        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertEqual(directProcessor.calls.first?.meetingId, meetingId)
        XCTAssertEqual(directProcessor.calls.first?.startedAt, startedAt)
        XCTAssertEqual(directProcessor.calls.first?.language, "ru")

        if case .newMeetingAvailable(let id)? = emitted {
            XCTAssertEqual(id, meetingId)
        } else {
            XCTFail("Expected .newMeetingAvailable, got \(String(describing: emitted))")
        }
    }

    /// Neither pipeline configured (the BYOK processor declines, no local
    /// processor wired): the recording stays staged for a later launch and
    /// the meeting is surfaced as failed with the Settings > Keys & models hint.
    func test_dispatch_marks_meeting_failed_when_no_processor_configured() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let directProcessor = RecordingMeetingDirectProcessor(active: false)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-no-processor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let recorderId = UUID()
        let recorderDir = tempRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        let chunk0 = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let store = try MeetingsStore(rootDirectory: tempRoot.appendingPathComponent("store"))

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events { return event }
            return nil
        }

        await coordinator.dispatchFinalizedForProcessing(
            event: MeetingRecorder.FinalizedEvent(
                meetingId: recorderId,
                chunkURLs: [chunk0],
                totalDurationSeconds: 30,
                reason: .user
            ),
            startedAt: Date()
        )

        let emitted = await withTimeout(seconds: 1.0) { await eventTask.value }
        eventTask.cancel()

        XCTAssertTrue(directProcessor.calls.isEmpty, "an inactive BYOK processor must not be invoked")
        if case .meetingFailed(let id, let error)? = emitted {
            XCTAssertEqual(id, recorderId)
            XCTAssertEqual(error, MeetingsCoordinator.processorNotConfiguredMessage)
        } else {
            XCTFail("Expected .meetingFailed, got \(String(describing: emitted))")
        }

        let row = try await store.list().first
        XCTAssertEqual(row?.id, recorderId)
        XCTAssertEqual(row?.progressStatus, .failed)
        XCTAssertEqual(row?.failureReason, MeetingsCoordinator.processorNotConfiguredMessage)

        // The staged recording is kept for a later launch.
        XCTAssertTrue(MeetingFinalizeManifestStore().manifestExists(in: recorderDir))
        XCTAssertTrue(FileManager.default.fileExists(atPath: chunk0.path))
    }

    // MARK: - Task 5a durability: manifest lifecycle + launch recovery

    /// Helper: write a WAV chunk into `dir`, returning its URL. Mirrors the
    /// chunk files `MeetingRecorder.ChunkWriter` lays down.
    private func writeChunk(name: String, bytes: [UInt8], in dir: URL) throws -> URL {
        let wav = dir.appendingPathComponent(name)
        try Data(bytes).write(to: wav)
        return wav
    }

    /// The manifest is written into the recorder's staging dir BEFORE the
    /// processor runs. The spy records whether it was already on disk at
    /// `process` time: that ordering is the durability guarantee itself.
    func test_dispatch_writes_manifest_before_processing() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-manifest-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        let chunk0 = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)

        let manifestStore = MeetingFinalizeManifestStore()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        var manifestPresentAtProcess: Bool?
        directProcessor.onProcess = { _ in
            manifestPresentAtProcess = manifestStore.manifestExists(in: recorderDir)
        }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        await coordinator.dispatchFinalizedForProcessing(
            event: MeetingRecorder.FinalizedEvent(
                meetingId: recorderId,
                chunkURLs: [chunk0],
                totalDurationSeconds: 30,
                reason: .user
            ),
            startedAt: Date()
        )

        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertEqual(
            manifestPresentAtProcess, true,
            "manifest must already be on disk when the processor starts"
        )
    }

    /// When the processor throws, the manifest + chunks are left on disk so
    /// the next launch can retry, the store row is marked failed with the
    /// error, and `.meetingFailed` is broadcast. This is the core "never
    /// lose a recorded meeting" guarantee.
    func test_dispatch_keeps_manifest_and_marks_failed_when_processor_throws() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-manifest-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        // Recorder dir holds the chunks (recorder writes under
        // stagingRoot/<recorderUUID>/). The manifest must land here too.
        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        let chunk0 = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let chunk1 = try writeChunk(name: "chunk-001.wav", bytes: [0x02], in: recorderDir)
        let store = try MeetingsStore(rootDirectory: stagingRoot.appendingPathComponent("store"))

        let failure = MeetingBYOKProcessingError.upstreamError("simulated 503")
        let expectedReason = String(describing: failure)
        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        directProcessor.error = failure

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events { return event }
            return nil
        }

        await coordinator.dispatchFinalizedForProcessing(
            event: MeetingRecorder.FinalizedEvent(
                meetingId: recorderId,
                chunkURLs: [chunk0, chunk1],
                totalDurationSeconds: 90,
                reason: .user
            ),
            startedAt: Date()
        )

        let emitted = await withTimeout(seconds: 1.0) { await eventTask.value }
        eventTask.cancel()

        XCTAssertEqual(directProcessor.calls.count, 1)
        if case .meetingFailed(let id, let error)? = emitted {
            XCTAssertEqual(id, recorderId)
            XCTAssertEqual(error, expectedReason)
        } else {
            XCTFail("Expected .meetingFailed, got \(String(describing: emitted))")
        }

        // Manifest + chunks must survive for launch recovery.
        let manifestStore = MeetingFinalizeManifestStore()
        XCTAssertTrue(
            manifestStore.manifestExists(in: recorderDir),
            "Manifest must survive a processing failure so launch recovery can pick it up"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: chunk0.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: chunk1.path))

        // The persisted manifest carries the recording metadata so recovery
        // can rebuild the finalized event faithfully.
        let scanned = manifestStore.scan(stagingRoot: stagingRoot)
        XCTAssertEqual(scanned.count, 1)
        XCTAssertEqual(scanned.first?.manifest.recorderMeetingId, recorderId)
        XCTAssertEqual(scanned.first?.manifest.durationSeconds, 90)
        XCTAssertEqual(
            scanned.first?.manifest.chunkFileNames.sorted(),
            ["chunk-000.wav", "chunk-001.wav"]
        )

        let row = try await store.list().first
        XCTAssertEqual(row?.id, recorderId)
        XCTAssertEqual(row?.progressStatus, .failed)
        XCTAssertEqual(row?.failureReason, expectedReason)
    }

    /// End-to-end through a REAL accept -> start -> auto-end cycle (modeled
    /// on `test_auto_end_finalizes_recorder_and_hides_pill`): an auto-ended
    /// recording is held for the reconnect grace window (with its grace
    /// manifest already on disk), and resolving the next nudge WITHOUT
    /// reconnecting (Skip) releases it into the processing pipeline with the
    /// chunks the recorder actually wrote.
    func test_auto_end_processes_immediately_and_skip_does_not_dispatch_twice() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubEmittingDetector()
        let buffer = StubBuffer()
        let pill = MeetingPillController(buffer: buffer)
        let directProcessor = RecordingMeetingDirectProcessor(active: true)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-autoend-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let mic = TestMicSource()
        let sys = TestSystemSource()
        let micInUse = TestMicInUse()
        let factory: MeetingsCoordinator.RecorderFactory = { _ in
            MeetingRecorder(
                micSource: mic,
                systemSource: sys,
                micInUseProbe: micInUse,
                stagingRoot: stagingRoot,
                chunkRotationSeconds: 60,
                autoEndMicReleasedSeconds: 0.1,
                autoEndStartupGraceSeconds: 0,
                sampleRate: 16_000
            )
        }

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            recorderFactory: factory,
            stagingRoot: { stagingRoot },
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )
        coordinator.start()

        let meetingId = UUID()
        detector.feed(.triggered(meetingId: meetingId))
        await waitFor(condition: {
            if case .suggesting = pill.state { return true }
            return false
        }, timeout: 1.0)
        await pill._testTapAccept()

        await waitFor(condition: {
            coordinator.isRecording && {
                if case .recording = pill.state { return true }
                return false
            }()
        }, timeout: 2.0)

        // Feed real mic samples so the recorder writes a non-empty chunk on
        // finalize (an empty recording would have nothing to hand over).
        mic.feed(Array(repeating: Float(0.5), count: 1600))
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Model a real call lifecycle: auto-end arms only after an active mic
        // is later released.
        micInUse.feed(true)
        micInUse.feed(false)

        await waitFor(condition: {
            !coordinator.isRecording && pill.state == .hidden
        }, timeout: 2.0)

        await waitFor(condition: { directProcessor.calls.count == 1 }, timeout: 2.0)
        XCTAssertEqual(directProcessor.calls.count, 1, "Auto-end must process before any reconnect decision")
        let manifestStore = MeetingFinalizeManifestStore()
        XCTAssertTrue(
            manifestStore.manifestExists(in: stagingRoot.appendingPathComponent(meetingId.uuidString)),
            "the grace manifest keeps the held recording recoverable across a quit"
        )

        // Skip on the next nudge releases the held recording into processing.
        await coordinator.handlePillEvent(.dismiss(reason: .user))

        await waitFor(condition: { directProcessor.calls.count == 1 }, timeout: 2.0)
        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertEqual(directProcessor.calls.first?.meetingId, meetingId)
        XCTAssertEqual(directProcessor.calls.first?.reason, .autoEnd)
        XCTAssertEqual(
            directProcessor.calls.first?.chunkURLs.isEmpty, false,
            "the recorder's chunks must reach the processor"
        )
    }

    /// Launch recovery from a staged manifest dir: the coordinator rebuilds
    /// the finalized event from the manifest (timestamps, chunks) and re-runs
    /// the SAME processing path the in-session Stop uses, so the note lands
    /// in the store and `.newMeetingAvailable` fires.
    func test_recover_from_manifest_reprocesses_and_emits_new_meeting() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubMeetingDetector()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-recover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let store = try MeetingsStore(rootDirectory: stagingRoot.appendingPathComponent("store"))

        // Seed a manifest dir as if a previous run crashed after Stop but
        // before processing finished.
        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        _ = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        _ = try writeChunk(name: "chunk-001.wav", bytes: [0x02], in: recorderDir)
        let manifestStore = MeetingFinalizeManifestStore()
        let recorderStartedAt = Date(timeIntervalSince1970: 1_700_400_000)
        let recorderEndedAt = Date(timeIntervalSince1970: 1_700_400_120)
        try await store.upsertProgress(
            meta: MeetingMetaWithLocalState(
                id: recorderId,
                startedAt: recorderStartedAt,
                endedAt: recorderEndedAt,
                durationSeconds: 120,
                title: nil,
                syncStatus: .new,
                serverVersion: 1,
                createdAt: recorderStartedAt,
                progressStatus: .failed,
                statusUpdatedAt: recorderEndedAt,
                failureReason: "Processing will retry when Whytap restarts"
            ),
            status: .failed,
            failureReason: "Processing will retry when Whytap restarts"
        )
        try manifestStore.write(
            MeetingFinalizeManifest(
                recorderMeetingId: recorderId,
                startedAt: recorderStartedAt,
                endedAt: recorderEndedAt,
                durationSeconds: 120,
                language: "en",
                chunkFileNames: ["chunk-000.wav", "chunk-001.wav"],
                isFinal: true
            ),
            to: recorderDir
        )

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            stagingRoot: { stagingRoot },
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        // Listen for the newMeetingAvailable event (processing finished).
        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events {
                return event
            }
            return nil
        }

        await coordinator.recoverFinalizeManifestsOnLaunch()

        let event = await withTimeout(seconds: 2.0) { await eventTask.value }
        eventTask.cancel()

        // Processed once, with the manifest's metadata and both chunks.
        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertEqual(directProcessor.calls.first?.meetingId, recorderId)
        XCTAssertEqual(directProcessor.calls.first?.startedAt, recorderStartedAt)
        XCTAssertEqual(
            directProcessor.calls.first?.chunkURLs.map(\.lastPathComponent),
            ["chunk-000.wav", "chunk-001.wav"]
        )

        XCTAssertNotNil(event, "Recovery must re-run processing so the note lands in the store")
        if case .newMeetingAvailable(let id)? = event {
            XCTAssertEqual(id, recorderId)
        } else {
            XCTFail("Expected .newMeetingAvailable, got \(String(describing: event))")
        }

        let rows = try await store.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, recorderId)
        XCTAssertEqual(rows.first?.progressStatus, .ready)
        XCTAssertNil(rows.first?.failureReason)
    }

    /// Two launch-recovery passes kicked back-to-back (launch + wake) must
    /// serialize: the second scan runs only after the first finished, sees
    /// the meeting already `.ready` in the store, and reconciles the stale
    /// manifest instead of processing the same staged recording twice.
    func test_launch_recovery_serializes_concurrent_passes_without_double_processing() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let detector = StubMeetingDetector()
        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        directProcessor.delaySeconds = 0.15

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-recover-serialized-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        let store = try MeetingsStore(rootDirectory: stagingRoot.appendingPathComponent("store"))

        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        _ = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let manifestStore = MeetingFinalizeManifestStore()
        try manifestStore.write(
            MeetingFinalizeManifest(
                recorderMeetingId: recorderId,
                startedAt: Date(timeIntervalSince1970: 1_700_400_000),
                endedAt: Date(timeIntervalSince1970: 1_700_400_060),
                durationSeconds: 60,
                language: nil,
                chunkFileNames: ["chunk-000.wav"],
                isFinal: true
            ),
            to: recorderDir
        )

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            stagingRoot: { stagingRoot },
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        coordinator.resumePendingProcessingOnLaunch()
        coordinator.resumePendingProcessingOnLaunch()

        // The second pass, once it runs, finds the meeting stored and drops
        // the stale manifest; that is the visible end of both passes.
        await waitFor(condition: {
            !manifestStore.manifestExists(in: recorderDir)
        }, timeout: 3.0)

        XCTAssertEqual(
            directProcessor.calls.count, 1,
            "the second pass must skip the meeting the first pass already stored"
        )
        XCTAssertFalse(manifestStore.manifestExists(in: recorderDir))
        let row = try await store.list().first
        XCTAssertEqual(row?.id, recorderId)
        XCTAssertEqual(row?.progressStatus, .ready)
    }

    /// A row can say `.failed` while the complete note is already on disk (a
    /// stale status from an interrupted earlier run). Launch recovery must
    /// treat the durable local note as the truth: repair the row to `.ready`,
    /// drop the stale manifest, and NOT re-process the recording.
    func test_launch_recovery_repairs_false_failure_when_local_note_exists() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let meetingId = UUID()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-ready-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let meetingsRoot = tempRoot.appendingPathComponent("Meetings")
        let store = try MeetingsStore(rootDirectory: meetingsRoot)
        let meta = MeetingMetaWithLocalState(
            id: meetingId,
            startedAt: Date(timeIntervalSince1970: 1_700_500_000),
            endedAt: Date(timeIntervalSince1970: 1_700_500_120),
            durationSeconds: 120,
            title: "Complete local note",
            syncStatus: .read,
            serverVersion: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_500_130),
            progressStatus: .failed,
            failureReason: "Processing timed out"
        )
        try await store.insert(meta: meta, markdown: "# Complete local note\n\nDone.")

        let stagingRoot = tempRoot.appendingPathComponent("meetings-staging")
        let recorderDir = stagingRoot.appendingPathComponent(meetingId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        _ = try writeChunk(name: "chunk-000.wav", bytes: [0xAB], in: recorderDir)
        let manifestStore = MeetingFinalizeManifestStore()
        try manifestStore.write(
            MeetingFinalizeManifest(
                recorderMeetingId: meetingId,
                startedAt: Date(timeIntervalSince1970: 1_700_500_000),
                endedAt: Date(timeIntervalSince1970: 1_700_500_120),
                durationSeconds: 120,
                language: nil,
                chunkFileNames: ["chunk-000.wav"],
                isFinal: true
            ),
            to: recorderDir
        )

        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            stagingRoot: { stagingRoot },
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )

        await coordinator.recoverFinalizeManifestsOnLaunch()

        let repaired = try await store.list().first
        XCTAssertEqual(repaired?.progressStatus, .ready)
        XCTAssertNil(repaired?.failureReason)
        XCTAssertTrue(directProcessor.calls.isEmpty, "a durable local note must not be re-processed")
        XCTAssertFalse(
            manifestStore.manifestExists(in: recorderDir),
            "the stale manifest of a stored meeting is reconciled away"
        )
    }

    // MARK: - Keychain prompt unavailable (dark wake)

    /// Recovery can run while macOS cannot show a Keychain access prompt: the
    /// lid is closing or the Mac is in a dark wake. The key read then fails
    /// with `errSecInDarkWake`, which says nothing about the meeting. The row
    /// keeps its earlier failure reason, the manifest stays, and the next pass
    /// (`startReady()` after a full wake) processes the meeting.
    func test_recovery_in_dark_wake_keeps_previous_failure_and_processes_after_full_wake() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-recover-dark-wake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        let store = try MeetingsStore(rootDirectory: stagingRoot.appendingPathComponent("store"))

        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        _ = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let startedAt = Date(timeIntervalSince1970: 1_700_600_000)
        let endedAt = Date(timeIntervalSince1970: 1_700_600_060)
        let earlierFailure = String(describing: MeetingBYOKProcessingError.upstreamError("simulated 503"))
        try await store.upsertProgress(
            meta: MeetingMetaWithLocalState(
                id: recorderId,
                startedAt: startedAt,
                endedAt: endedAt,
                durationSeconds: 60,
                title: nil,
                syncStatus: .new,
                serverVersion: 1,
                createdAt: startedAt
            ),
            status: .failed,
            failureReason: earlierFailure
        )
        let manifestStore = MeetingFinalizeManifestStore()
        try manifestStore.write(
            MeetingFinalizeManifest(
                recorderMeetingId: recorderId,
                startedAt: startedAt,
                endedAt: endedAt,
                durationSeconds: 60,
                language: nil,
                chunkFileNames: ["chunk-000.wav"],
                isFinal: true
            ),
            to: recorderDir
        )

        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        directProcessor.error = KeychainError.unhandledError(errSecInDarkWake)
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            stagingRoot: { stagingRoot },
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )
        // The first event across both passes must be the stored meeting, not
        // a failure from the dark-wake pass.
        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events { return event }
            return nil
        }

        // Dark wake: the key read cannot show its prompt.
        await coordinator.recoverFinalizeManifestsOnLaunch()

        XCTAssertEqual(directProcessor.calls.count, 1)
        let deferred = try await store.list().first
        XCTAssertEqual(deferred?.progressStatus, .failed)
        XCTAssertEqual(
            deferred?.failureReason, earlierFailure,
            "a Keychain prompt that cannot be shown must not replace the meeting's real failure"
        )
        XCTAssertTrue(manifestStore.manifestExists(in: recorderDir))

        // Full wake: the AppDelegate's `.full` rearm runs startReady(), which
        // resumes pending processing again.
        directProcessor.error = nil
        coordinator.resumePendingProcessingOnLaunch()

        let event = await withTimeout(seconds: 2.0) { await eventTask.value }
        eventTask.cancel()

        XCTAssertEqual(directProcessor.calls.count, 2)
        if case .newMeetingAvailable(let id)? = event {
            XCTAssertEqual(id, recorderId)
        } else {
            XCTFail("Expected .newMeetingAvailable after the full wake, got \(String(describing: event))")
        }
        let processed = try await store.list().first
        XCTAssertEqual(processed?.progressStatus, .ready)
        XCTAssertNil(processed?.failureReason)
    }

    /// A fresh Stop whose key read hits a dark wake (the lid closed right
    /// after the meeting) is not a failed meeting either: no failure event,
    /// the row stays queued as transcribing and the manifest stays for the
    /// full-wake pass.
    func test_dispatch_in_dark_wake_keeps_meeting_queued_without_failure() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-dispatch-dark-wake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        let recorderId = UUID()
        let recorderDir = stagingRoot.appendingPathComponent(recorderId.uuidString)
        try FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)
        let chunk0 = try writeChunk(name: "chunk-000.wav", bytes: [0x01], in: recorderDir)
        let store = try MeetingsStore(rootDirectory: stagingRoot.appendingPathComponent("store"))

        let directProcessor = RecordingMeetingDirectProcessor(active: true)
        directProcessor.error = KeychainError.unhandledError(errSecInDarkWake)
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            meetingsStore: store,
            directProcessor: directProcessor,
            meetingsEnabled: { true }
        )
        let eventTask = Task<MeetingsCoordinatorEvent?, Never> {
            for await event in coordinator.events { return event }
            return nil
        }

        await coordinator.dispatchFinalizedForProcessing(
            event: MeetingRecorder.FinalizedEvent(
                meetingId: recorderId,
                chunkURLs: [chunk0],
                totalDurationSeconds: 60,
                reason: .user
            ),
            startedAt: Date()
        )

        // Dispatch has returned, so any event it emitted is already buffered.
        // A cancelled listener still receives buffered events, then nil.
        eventTask.cancel()
        let emitted = await eventTask.value

        XCTAssertEqual(directProcessor.calls.count, 1)
        XCTAssertNil(emitted, "a dark-wake Keychain read must not broadcast .meetingFailed")
        let row = try await store.list().first
        XCTAssertEqual(row?.progressStatus, .transcribing)
        XCTAssertNil(row?.failureReason)
        XCTAssertTrue(MeetingFinalizeManifestStore().manifestExists(in: recorderDir))
    }

    // MARK: - Manual refresh (repairLocalTitle)

    /// The sidebar "Refresh" item re-derives the row title from the LOCAL
    /// note's H1 (no network): a note whose heading no longer matches the
    /// stored title gets the stale title repaired in place.
    func test_repair_local_title_rederives_sidebar_title_from_note_h1() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let meetingId = UUID()
        let markdown = "<!-- protocol:v1 -->\n# Updated title\n\nbody"

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-repair-title-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(
            at: tempRoot, withIntermediateDirectories: true
        )
        let store = try MeetingsStore(rootDirectory: tempRoot)

        // Seed the store with a title that no longer matches the note's H1.
        let seedMeta = MeetingMetaWithLocalState(
            id: meetingId,
            startedAt: Date(timeIntervalSince1970: 1_700_500_000),
            endedAt: Date(timeIntervalSince1970: 1_700_500_120),
            durationSeconds: 120,
            title: "Stale title",
            syncStatus: .read,
            serverVersion: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_500_130)
        )
        try await store.insert(meta: seedMeta, markdown: markdown)

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            meetingsStore: store,
            meetingsEnabled: { true }
        )

        await coordinator.repairLocalTitle(id: meetingId)

        let rows = try await store.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(
            rows.first?.title, "Updated title",
            "repairLocalTitle must refresh the sidebar title from the note's H1"
        )
        // Only the derived title changes: the note body and version are untouched.
        let storedMarkdown = try await store.markdown(id: meetingId)
        XCTAssertEqual(storedMarkdown, markdown)
        XCTAssertEqual(rows.first?.serverVersion, 1)
    }

    /// No local note (a meeting still processing, or one whose markdown never
    /// landed) means there is nothing to derive from: the existing title is
    /// preserved and the call completes without throwing.
    func test_repair_local_title_preserves_title_without_local_note() async throws {
        let config = MeetingsConfig(defaults: testDefaults)
        config.isEnabled = true

        let meetingId = UUID()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("coord-repair-title-noop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(
            at: tempRoot, withIntermediateDirectories: true
        )
        let store = try MeetingsStore(rootDirectory: tempRoot)
        try await store.upsertProgress(
            meta: MeetingMetaWithLocalState(
                id: meetingId,
                startedAt: Date(timeIntervalSince1970: 1_700_500_000),
                endedAt: Date(timeIntervalSince1970: 1_700_500_120),
                durationSeconds: 120,
                title: "In progress",
                syncStatus: .new,
                serverVersion: 1,
                createdAt: Date(timeIntervalSince1970: 1_700_500_130),
                progressStatus: .transcribing
            ),
            status: .transcribing
        )

        let coordinator = MeetingsCoordinator(
            config: config,
            detector: StubMeetingDetector(),
            meetingsStore: store,
            meetingsEnabled: { true }
        )

        await coordinator.repairLocalTitle(id: meetingId)

        let rows = try await store.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.title, "In progress")
        XCTAssertEqual(rows.first?.progressStatus, .transcribing)
    }

    // MARK: - Async helpers

    /// Polls `condition` every 10ms up to `timeout`. Returns silently
    /// once the condition becomes true; XCTest assertions in the caller
    /// will then either pass or surface a precise failure.
    private func waitFor(
        condition: @escaping () async -> Bool,
        timeout: TimeInterval
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Runs `work` with a deadline. Returns nil on timeout. Useful for
    /// AsyncStream consumption where the alternative is a hung test.
    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        work: @escaping () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

// MARK: - Stubs

/// Records `subscribe()` invocations from `MeetingsCoordinator.start()`.
/// Concrete `MeetingDetector` lands in Stage 2.
@MainActor
private final class StubMeetingDetector: MeetingDetectorProtocol {
    private(set) var subscribeCallCount = 0

    func subscribe() {
        subscribeCallCount += 1
    }
}

@MainActor
private final class StubMeetingPill: MeetingPillDisplaying {}

@MainActor
private final class StubMeetingRecorder: MeetingRecording {}

@MainActor
private final class StubMeetingsStore: MeetingsStoring {}

/// BYOK direct-processor spy: records every `process` call so the
/// coordinator tests can assert what flowed through the finalize / recovery
/// pipeline. Returns the recorder meeting id as the stored id, mirroring the
/// real processor. Never touches the staging dir, so manifests written by
/// the coordinator remain observable after processing.
@MainActor
private final class RecordingMeetingDirectProcessor: MeetingDirectProcessing {
    struct Call: Equatable {
        let meetingId: UUID
        let startedAt: Date
        let language: String?
        let storeProvided: Bool
        let chunkURLs: [URL]
        let reason: MeetingRecorderStopReason
        let endedAt: Date?
        let continuation: MeetingContinuation?
    }

    var active: Bool
    /// When non-nil, `process` throws this instead of returning: drives the
    /// "processing failed, manifest survives" durability path.
    var error: Error?
    /// Artificial processing time so a test can overlap two recovery passes.
    var delaySeconds: TimeInterval = 0
    /// Observed at the top of `process`, before any delay or throw, so a test
    /// can inspect on-disk state at the moment processing starts.
    var onProcess: (@MainActor (MeetingRecorder.FinalizedEvent) -> Void)?
    private(set) var calls: [Call] = []
    private(set) var finishedIds: [UUID] = []

    init(active: Bool) {
        self.active = active
    }

    func shouldProcessDirectly() -> Bool {
        active
    }

    func process(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date,
        language: String?,
        meetingsStore: MeetingsStore?,
        continuation: MeetingContinuation?, endedAt: Date?
    ) async throws -> UUID {
        calls.append(Call(
            meetingId: event.meetingId,
            startedAt: startedAt,
            language: language,
            storeProvided: meetingsStore != nil,
            chunkURLs: event.chunkURLs,
            reason: event.reason, endedAt: endedAt, continuation: continuation
        ))
        onProcess?(event)
        if delaySeconds > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
        }
        if let error { throw error }
        finishedIds.append(event.meetingId)
        return continuation?.meetingId ?? event.meetingId
    }
}

// MARK: - Stage 3 wiring test stubs

/// Detector stub conforming to `MeetingDetectorEventEmitting` so the
/// Stage 3 wiring test can feed `.triggered` events synchronously and
/// observe `engageCooldown()` calls without instantiating the real
/// `MeetingDetector` (which transitively pulls in FluidAudio and
/// CoreAudio). Headless and side-effect-free.
@MainActor
private final class StubEmittingDetector: MeetingDetectorEventEmitting {
    private(set) var subscribeCallCount = 0
    private(set) var cooldownCalls = 0

    let events: AsyncStream<MeetingDetectorEvent>
    private let continuation: AsyncStream<MeetingDetectorEvent>.Continuation

    init() {
        let (stream, cont) = AsyncStream<MeetingDetectorEvent>.makeStream()
        self.events = stream
        self.continuation = cont
    }

    func subscribe() {
        subscribeCallCount += 1
    }

    func engageCooldown() {
        cooldownCalls += 1
    }

    nonisolated func feed(_ event: MeetingDetectorEvent) {
        continuation.yield(event)
    }
}

/// Conforms to the buffer protocol so the Stage 3 wiring test can
/// observe `start()` / `gc()` / `snapshot()` calls without allocating
/// the real 1.9 MB `PrerecordBuffer`. Lock-guarded counters keep the
/// shared mutable state safe to read from XCTest's MainActor while the
/// coordinator may still be running its drain task in the background.
private final class StubBuffer: MeetingPillBufferAttaching, @unchecked Sendable {
    private let lock = NSLock()
    private var _startCalls = 0
    private var _gcCalls = 0
    private var _snapshotReturn: Data = Data()

    var startCalls: Int { lock.lock(); defer { lock.unlock() }; return _startCalls }
    var gcCalls: Int { lock.lock(); defer { lock.unlock() }; return _gcCalls }

    func setSnapshotReturn(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        _snapshotReturn = data
    }

    func start() async {
        lock.lock(); defer { lock.unlock() }
        _startCalls += 1
    }

    func snapshot() async -> Data {
        lock.lock(); defer { lock.unlock() }
        return _snapshotReturn
    }

    func gc() async {
        lock.lock(); defer { lock.unlock() }
        _gcCalls += 1
    }
}

// MARK: - Stage 4 recorder factory test stubs

/// Hand-driven mic source for the Stage 4 coordinator tests. Same shape
/// as `MeetingRecorderTests.StubMicSource` but kept locally so the two
/// test files do not have to share test-only types (and each test file
/// stays self-contained).
/// Movable test clock for the coordinator's injectable `now` seam. All
/// mutation happens on the test's MainActor context, so the unchecked
/// Sendable is safe in practice.
private final class MovableClock: @unchecked Sendable {
    private(set) var now = Date()
    func advance(by interval: TimeInterval) {
        now = now.addingTimeInterval(interval)
    }
}

/// Captures the meeting ids the coordinator hands to its recorder
/// factory. Class box so the @MainActor factory closure can append
/// without capturing a mutable local.
private final class FactoryIdBox: @unchecked Sendable {
    var ids: [UUID] = []
}

/// Mic source whose `start()` suspends until `open()` — lets tests hold
/// the coordinator inside `recorder.start()` and probe the in-flight
/// window (MainActor reentrancy) deterministically. The gate is
/// reusable: any number of `start()` calls suspend until `open()`, and
/// calls after `open()` pass straight through (a buggy double-start must
/// fail an assertion, not deadlock the suite). `failOnStart` makes the
/// gated start throw once released, exercising slow-failure paths.
private final class GatedMicSource: MicSourcing, @unchecked Sendable {
    let samples: AsyncStream<[Float]>
    private let samplesContinuation: AsyncStream<[Float]>.Continuation
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let failOnStart: Bool

    init(failOnStart: Bool = false) {
        let (stream, cont) = AsyncStream<[Float]>.makeStream()
        self.samples = stream
        self.samplesContinuation = cont
        self.failOnStart = failOnStart
    }

    func start() async throws {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                cont.resume()
                return
            }
            waiters.append(cont)
            lock.unlock()
        }
        if failOnStart {
            throw NSError(
                domain: "GatedMicSource", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "simulated slow start failure"]
            )
        }
    }

    func stop() async {}

    func feed(_ frames: [Float]) { samplesContinuation.yield(frames) }

    /// Releases every suspended `start()` and lets future ones pass.
    func open() {
        lock.lock()
        opened = true
        let resumed = waiters
        waiters.removeAll()
        lock.unlock()
        resumed.forEach { $0.resume() }
    }
}

private final class TestMicSource: MicSourcing, @unchecked Sendable {
    let samples: AsyncStream<[Float]>
    private let continuation: AsyncStream<[Float]>.Continuation

    init() {
        let (stream, cont) = AsyncStream<[Float]>.makeStream()
        self.samples = stream
        self.continuation = cont
    }

    func start() async throws {}
    func stop() async {}

    nonisolated func feed(_ chunk: [Float]) {
        continuation.yield(chunk)
    }
}

/// System audio source stub for the Stage 4 coordinator tests.
private final class TestSystemSource: SystemAudioBufferStreaming, @unchecked Sendable {
    private let stream: AsyncStream<[Float]>
    private let continuation: AsyncStream<[Float]>.Continuation

    init() {
        let (stream, cont) = AsyncStream<[Float]>.makeStream()
        self.stream = stream
        self.continuation = cont
    }

    func audioBufferStream() -> AsyncStream<[Float]> { stream }
}

/// MicInUseProbe stub for the Stage 4 coordinator tests.
private final class TestMicInUse: MicInUseProbing, @unchecked Sendable {
    private let stream: AsyncStream<Bool>
    private let continuation: AsyncStream<Bool>.Continuation

    init() {
        let (stream, cont) = AsyncStream<Bool>.makeStream()
        self.stream = stream
        self.continuation = cont
    }

    func subscribe() -> AsyncStream<Bool> { stream }
    func stop() {}

    nonisolated func feed(_ inUse: Bool) {
        continuation.yield(inUse)
    }
}

private actor GatedFinalizeCleanupBuffer: MeetingPillBufferAttaching {
    private(set) var enteredGC = false
    private var continuation: CheckedContinuation<Void, Never>?
    func start() async {}
    func snapshot() async -> Data { Data() }
    func gc() async {
        enteredGC = true
        await withCheckedContinuation { continuation = $0 }
    }
    func releaseGC() { continuation?.resume(); continuation = nil }
}
