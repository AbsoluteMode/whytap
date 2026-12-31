import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Stage 3 tests for `MeetingPillController` — the NSPanel host + state
/// machine for the meeting suggestion bar. Five tests pinned
/// by the plan's validation gate:
///
/// 1. `test_state_machine_transitions_suggesting_to_hidden_on_dismiss`
/// 2. `test_20s_deadline_emits_dismiss_with_reason_timeout`
/// 3. `test_yes_button_emits_accept_with_buffer_snapshot`
/// 4. `test_no_button_emits_dismiss_with_reason_user`
/// 5. `test_pill_position_top_center_on_active_screen`
///
/// Edge additionally exercises actual first clicks on a nonactivating
/// panel. The panel never appears on a display or becomes the key window.
@MainActor
final class MeetingPillControllerTests: XCTestCase {

    override func tearDown() {
        AppState.shared.meetingSuggestionActive = false
        AppState.shared.meetingSuggestionDeadline = nil
        AppState.shared.clearMeetingRecordingState()
        super.tearDown()
    }

    // MARK: - Stubs

    /// Captures buffer interactions so the Yes-button test can assert
    /// the controller really called `snapshot()` (and not, e.g.,
    /// `gc()` instead).
    final class StubBuffer: MeetingPillBufferAttaching, @unchecked Sendable {
        private let lock = NSLock()
        private var _startCalls = 0
        private var _gcCalls = 0
        private var _snapshotCalls = 0
        private var _snapshotReturn: Data = Data([0xDE, 0xAD, 0xBE, 0xEF])

        var startCalls: Int { lock.lock(); defer { lock.unlock() }; return _startCalls }
        var gcCalls: Int { lock.lock(); defer { lock.unlock() }; return _gcCalls }
        var snapshotCalls: Int { lock.lock(); defer { lock.unlock() }; return _snapshotCalls }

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
            _snapshotCalls += 1
            return _snapshotReturn
        }

        func gc() async {
            lock.lock(); defer { lock.unlock() }
            _gcCalls += 1
        }
    }

    // MARK: - Helpers

    /// Collects up to `count` events with a deadline so the negative /
    /// no-fire tests never hang. Mirrors the helper pattern from
    /// `MeetingDetectorTests`.
    private func collectEvents(
        from stream: AsyncStream<MeetingPillEvent>,
        count: Int,
        within seconds: Double
    ) async -> [MeetingPillEvent] {
        await withTaskGroup(of: [MeetingPillEvent].self) { group in
            group.addTask {
                var collected: [MeetingPillEvent] = []
                for await event in stream {
                    collected.append(event)
                    if collected.count >= count { return collected }
                }
                return collected
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }

    private func makeController(buffer: MeetingPillBufferAttaching) -> MeetingPillController {
        // Headless — we never call `installPanel()` in tests so XCTest
        // does not need a key window. The state machine + events stream
        // are fully exercisable without a real NSPanel on screen.
        MeetingPillController(buffer: buffer)
    }

    private final class OffscreenPrompt: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    func testMeetingPanelTracksMovementWithoutTakingFocusOrChoosingAnAction() async throws {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let panel = MeetingPillPanel(controller: controller)
        panel.isReleasedWhenClosed = false
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        await Task.yield()
        XCTAssertTrue(panel.acceptsMouseMovedEvents)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertGreaterThan(panel.backgroundColor.alphaComponent, 0)
        XCTAssertLessThan(panel.backgroundColor.alphaComponent, 0.01)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        let host = try XCTUnwrap(panel.contentView as? MeetingPromptHost)
        // Use a separate state for the visible content so the real panel
        // controller never requests an on-screen window in this test.
        let sample = makeController(buffer: buffer)
        sample.show(.suggesting(meetingId: UUID(), deadline: .now.addingTimeInterval(20)))
        let before = sample.state
        let size = before.edgeRibbon.size
        host.rootView = MeetingPillView(controller: sample, edgeSide: .left)
        panel.setContentSize(size)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        host.updateTrackingAreas()
        XCTAssertTrue(host.trackingAreas.contains {
            $0.owner as? MeetingPromptHost === host &&
                $0.options.contains([.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect])
        })
        let moves: [(CGPoint, MeetingNudgeAction?)] = [
            (CGPoint(x: 30, y: 18), .takeNotes),
            (CGPoint(x: size.width - 74, y: 18), .takeNotes),
            (CGPoint(x: size.width - 60, y: 18), nil),
            (CGPoint(x: size.width - 28, y: 18), .skip),
            (CGPoint(x: 62, y: 40), nil),
            (CGPoint(x: 62, y: size.height - 20), nil)
        ]
        for (point, expected) in moves {
            XCTAssertNotNil(host.hitTest(point))
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            panel.sendEvent(event)
            XCTAssertEqual(host.rootView.hovered, expected)
        }
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(sample.state, before)
        XCTAssertEqual(buffer.snapshotCalls, 0)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testEdgeFirstClickSelectsOnlyTheVisibleChoice() async throws {
        let current = UUID(), previous = UUID(), sample = Data([1, 2, 3])
        let accept = MeetingPillEvent.accept(meetingId: current, bufferSnapshot: sample)
        let reconnect = MeetingPillEvent.reconnect(previousMeetingId: previous, gapSeconds: 42, bufferSnapshot: sample)
        let skip = MeetingPillEvent.dismiss(reason: .user)
        let cases: [(IslandPosition, Bool, CGFloat, MeetingPillEvent)] = [
            (.left, false, 74, accept), (.right, false, 28, skip),
            (.right, true, 206, accept), (.left, true, 116, reconnect), (.left, true, 28, skip),
            (.top, true, 206, accept), (.bottom, true, 116, reconnect), (.top, true, 28, skip)
        ]
        for (side, rejoining, trailing, expected) in cases {
            let buffer = StubBuffer()
            buffer.setSnapshotReturn(sample)
            let controller = makeController(buffer: buffer)
            let deadline = Date().addingTimeInterval(20)
            controller.show(rejoining
                ? .suggestingReconnect(meetingId: current, previousMeetingId: previous, gapSeconds: 42, deadline: deadline)
                : .suggesting(meetingId: current, deadline: deadline))
            let width: CGFloat = side == .top || side == .bottom ? 340 : .infinity
            let size = controller.state.edgeRibbon.size(fitting: width)
            let x = size.width - trailing
            let highlight: MeetingNudgeAction = expected == skip ? .skip : expected == accept ? .takeNotes : .reconnect
            XCTAssertEqual(controller.state.edgeRibbon.hover(at: CGPoint(x: x, y: 18), width: size.width), highlight)
            let window = OffscreenPrompt(
                contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let host = MeetingPromptHost(rootView: MeetingPillView(controller: controller, edgeSide: side, edgeWidth: width))
            host.sizingOptions = []
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(260))
            XCTAssertTrue(host.acceptsFirstMouse(for: nil))
            func click(_ point: CGPoint) async throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            let before = controller.state
            try await click(CGPoint(x: 30, y: size.height - 25)) // heading and countdown
            try await click(CGPoint(x: 30, y: 40)) // gap between heading and choices
            try await click(CGPoint(x: size.width - 60, y: 18)) // gap before Skip
            try await Task.sleep(for: .milliseconds(160))
            XCTAssertEqual(controller.state, before)
            XCTAssertEqual(buffer.snapshotCalls, 0)
            try await click(CGPoint(x: x, y: 18))
            let results = await collectEvents(from: controller.events, count: 1, within: 0.65)
            XCTAssertEqual(results, [expected], "\(side) x=\(x)")
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertEqual(buffer.snapshotCalls, expected == skip ? 0 : 1)
            XCTAssertEqual(controller.state, .hidden)
        }
    }

    func testEdgeReturnChoosesPrimaryActionOnlyOnce() async throws {
        for ribbon: EdgeMeetingRibbon in [.detected, .enable, .reconnect(179)] {
            var actions: [MeetingNudgeAction] = []
            let size = ribbon.size(fitting: 321)
            let window = OffscreenPrompt(
                contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let view = EdgeMeetingPrompt(side: .left, deadline: .now.addingTimeInterval(20),
                                         ribbon: ribbon, maximumWidth: 321, reduced: true) { actions.append($0) }
            let host = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let key = try XCTUnwrap(window.firstResponder as? MeetingNudgeKeyHandler.KeyView)
            key.handler?(.return)
            key.handler?(.escape)
            XCTAssertEqual(actions, [ribbon.gapLabel == nil ? .takeNotes : .reconnect])
            XCTAssertFalse(window.isKeyWindow)
        }
    }

    func testEdgeKeyWhileClosingCannotAcceptAReplacementMeeting() async throws {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        controller.show(.suggesting(meetingId: UUID(), deadline: .now.addingTimeInterval(20)))
        let window = OffscreenPrompt(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000),
            size: controller.state.edgeRibbon.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        let host = MeetingPromptHost(rootView: MeetingPillView(controller: controller, edgeSide: .right))
        window.isReleasedWhenClosed = false
        host.sizingOptions = []
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let key = try XCTUnwrap(window.firstResponder as? MeetingNudgeKeyHandler.KeyView)
        key.handler?(.return)
        let replacement = MeetingPillState.suggesting(meetingId: UUID(), deadline: .now.addingTimeInterval(20))
        controller.show(replacement)
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertEqual(controller.state, replacement)
        XCTAssertEqual(buffer.snapshotCalls, 0)
        let newKey = try XCTUnwrap(window.firstResponder as? MeetingNudgeKeyHandler.KeyView)
        newKey.handler?(.escape)
        let result = await collectEvents(from: controller.events, count: 1, within: 0.5)
        XCTAssertEqual(result, [.dismiss(reason: .user)])
        XCTAssertFalse(window.isKeyWindow)
    }

    private func loadSource(named relativePath: String) throws -> String {
        let candidates = candidateSourceURLs(for: relativePath)
        for url in candidates {
            if let data = try? Data(contentsOf: url), let source = String(data: data, encoding: .utf8) {
                return source
            }
        }
        throw XCTSkip(
            "\(relativePath) source not reachable from test bundle — tried: "
                + candidates.map(\.path).joined(separator: ", ")
        )
    }

    private func candidateSourceURLs(for relativePath: String) -> [URL] {
        let env = ProcessInfo.processInfo.environment
        var roots: [URL] = []
        if let srcroot = env["SRCROOT"] { roots.append(URL(fileURLWithPath: srcroot)) }
        if let packagePath = env["PACKAGE_PATH"] { roots.append(URL(fileURLWithPath: packagePath)) }

        let thisFile = URL(fileURLWithPath: #filePath)
        var cursor = thisFile.deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path) {
                roots.append(cursor)
                break
            }
            cursor = cursor.deletingLastPathComponent()
        }

        return roots.map { $0.appendingPathComponent("Sources/Sidekey/\(relativePath)") }
    }

    // MARK: - (1) State transitions

    /// `show(.suggesting)` flips `state` to `.suggesting`; `hide()`
    /// flips it back to `.hidden`. Smoke test for the public surface.
    func test_state_machine_transitions_suggesting_to_hidden_on_dismiss() async {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)

        XCTAssertEqual(controller.state, .hidden,
                       "Pill must start hidden so it does not flash on launch")

        let meetingId = UUID()
        let deadline = Date().addingTimeInterval(30)
        controller.show(.suggesting(meetingId: meetingId, deadline: deadline))

        switch controller.state {
        case .suggesting(let id, let d):
            XCTAssertEqual(id, meetingId)
            XCTAssertEqual(d.timeIntervalSince1970, deadline.timeIntervalSince1970, accuracy: 0.001)
        default:
            XCTFail("Expected .suggesting after show, got \(controller.state)")
        }

        controller.hide()
        XCTAssertEqual(controller.state, .hidden,
                       "hide() must reset state to .hidden")
    }

    // MARK: - (2) Nudge timeout emits .dismiss(reason: .timeout)

    /// The suggesting UI owns the countdown so it can pause while the
    /// user hovers either half of the nudge. When that UI reports a
    /// timeout, the controller emits `.dismiss(reason: .timeout)` and
    /// transitions to `.hidden`.
    func test_nudge_timeout_action_emits_dismiss_with_reason_timeout() async {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let stream = controller.events
        let meetingId = UUID()
        let deadline = Date().addingTimeInterval(
            MeetingsConfig.pillDecisionTimeoutSeconds
        )
        controller.show(.suggesting(meetingId: meetingId, deadline: deadline))

        XCTAssertEqual(MeetingsConfig.pillDecisionTimeoutSeconds, 20, accuracy: 0.001)

        controller._testSuggestionTimedOut()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        XCTAssertEqual(events.count, 1, "Expected one dismiss event after deadline")
        if case .dismiss(let reason) = events.first {
            XCTAssertEqual(reason, .timeout)
        } else {
            XCTFail("Expected .dismiss(reason: .timeout), got \(String(describing: events.first))")
        }
        XCTAssertEqual(controller.state, .hidden,
                       "After deadline the pill must be hidden")
    }

    func test_suggesting_state_marks_meeting_prompt_active_for_dynamic_island() {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let meetingId = UUID()

        XCTAssertFalse(AppState.shared.meetingSuggestionActive)

        controller.show(
            .suggesting(
                meetingId: meetingId,
                deadline: Date().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
            )
        )

        XCTAssertTrue(AppState.shared.meetingSuggestionActive)
        XCTAssertNotNil(AppState.shared.meetingSuggestionDeadline)

        controller.hide()

        XCTAssertFalse(AppState.shared.meetingSuggestionActive)
        XCTAssertNil(AppState.shared.meetingSuggestionDeadline)
    }

    func test_recording_state_marks_meeting_recorder_active_for_dynamic_island() {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let meetingId = UUID()

        XCTAssertFalse(AppState.shared.meetingRecordingActive)

        controller.show(.recording(meetingId: meetingId, audioLevel: 0.62, duration: 14.4))

        XCTAssertFalse(AppState.shared.meetingSuggestionActive)
        XCTAssertNil(AppState.shared.meetingSuggestionDeadline)
        XCTAssertTrue(AppState.shared.meetingRecordingActive)
        XCTAssertFalse(AppState.shared.meetingRecordingPaused)
        XCTAssertEqual(AppState.shared.meetingRecordingDuration, 14.4, accuracy: 0.001)
        XCTAssertEqual(AppState.shared.meetingRecordingLevels.last ?? -1, 0.62, accuracy: 0.001)

        controller.updateLiveState(audioLevel: 0.27, duration: 15.1)

        XCTAssertEqual(AppState.shared.meetingRecordingDuration, 15.1, accuracy: 0.001)
        XCTAssertEqual(AppState.shared.meetingRecordingLevels.last ?? -1, 0.27, accuracy: 0.001)

        controller.hide()

        XCTAssertFalse(AppState.shared.meetingRecordingActive)
        XCTAssertEqual(AppState.shared.meetingRecordingDuration, 0, accuracy: 0.001)
        XCTAssertTrue(AppState.shared.meetingRecordingLevels.isEmpty)
    }

    func testOnlyMeterTicksChangeTintAndANewMeetingStartsFresh() {
        let controller = makeController(buffer: StubBuffer())
        let meter = AppState.shared.meetingMeter
        defer { controller.hide() }
        controller.show(.recording(meetingId: UUID(), audioLevel: 0, duration: 0))
        controller.updateAudioLevel(.init(mic: 0, system: 0.8))
        controller.updateAudioLevel(.init(mic: 0.8, system: 0))
        XCTAssertEqual(meter.tint, 0.6)
        controller.updateLiveState(audioLevel: 0.8, duration: 1)
        XCTAssertEqual(meter.tint, 0.6)
        controller.show(.recording(meetingId: UUID(), audioLevel: 0, duration: 0))
        XCTAssertNil(meter.tint)
        controller.updateAudioLevel(.init(mic: 0.7, system: 0.7))
        XCTAssertEqual(meter.tint, 0.5)
        controller.pause()
        controller.updateAudioLevel(.init(mic: 0, system: 0.7))
        controller.resume()
        XCTAssertNil(meter.tint)
        XCTAssertEqual(meter.levels.last, IslandMeetingRecordingSlot.minimumVisibleLevel)
    }

    func testMeterTicksKeepEverySampleWithoutInvalidatingTheWholeApp() {
        let controller = makeController(buffer: StubBuffer())
        let state = AppState.shared
        controller.show(.recording(meetingId: UUID(), audioLevel: 0.2, duration: 0))
        var changes = 0
        let observer = state.objectWillChange.sink { changes += 1 }
        defer { observer.cancel(); controller.hide() }
        var history = state.meetingRecordingLevels
        for i in 1...64 {
            let duration = Double(i) / 32
            let level = Double(i) / 64
            history = IslandMeetingRecordingSlot.appendingLevel(to: history, level: level)
            controller.updateLiveState(audioLevel: level, duration: duration)
            XCTAssertEqual(state.meetingRecordingDuration, duration)
            XCTAssertEqual(state.meetingRecordingLevels, history)
            XCTAssertEqual(state.meetingMeter.elapsed, IslandMeetingRecordingSlot.formattedElapsed(duration))
        }
        XCTAssertEqual(changes, 0)
        controller.pause()
        XCTAssertTrue(state.meetingRecordingPaused)
        XCTAssertEqual(changes, 1)
        controller.resume()
        XCTAssertFalse(state.meetingRecordingPaused)
        XCTAssertEqual(changes, 2)
        controller.updateLiveState(audioLevel: 0.5, duration: 3_661.125)
        XCTAssertEqual(state.meetingRecordingDuration, 3_661.125)
        XCTAssertEqual(state.meetingMeter.elapsed, "1:01")
        controller.hide()
        XCTAssertEqual(state.meetingMeter.elapsed, "00:00")
        XCTAssertTrue(state.meetingRecordingLevels.isEmpty)
    }

    func test_suggestion_follows_edge_inside_the_usable_screen() {
        let frame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = NSRect(x: 0, y: 76, width: 1512, height: 868)
        let auxLeft = NSRect(x: 0, y: 944, width: 670, height: 38)
        let auxRight = NSRect(x: 842, y: 944, width: 670, height: 38)

        var screen = IslandScreenDescriptor(uuid: "internal", frame: frame, visibleFrame: visible,
            safeAreaTopInset: 38, auxiliaryTopLeftArea: auxLeft, auxiliaryTopRightArea: auxRight)
        for side in [IslandPosition.left, .top, .right, .bottom] {
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            let request = MeetingPillPanel.suggestionFrame(on: screen)
            XCTAssertEqual(request.size, EdgeMeetingRibbon.detected.size)
            XCTAssertTrue(visible.contains(request))
            let orb = screen.edge.orbCenter(in: visible)
            XCTAssertFalse(request.contains(orb))
            XCTAssertEqual(side.horizontal ? request.midX : request.midY, side.horizontal ? orb.x : orb.y, accuracy: 0.5)
        }
    }

    func test_suggestion_nudge_has_no_inline_progress_surface() throws {
        let nudgeSource = try loadSource(named: "Meetings/EdgeMeetingPrompt.swift")

        XCTAssertFalse(
            nudgeSource.contains("DrainProgressSurface"),
            "The Edge light announces the meeting."
        )
        XCTAssertFalse(
            nudgeSource.contains("Canvas"),
            "Inline canvas progress fought the hover animation; the nudge should not own progress drawing anymore."
        )
    }

    func test_suggestion_nudge_is_keyed_by_meeting_id_for_reconnects() throws {
        let source = try loadSource(named: "Meetings/MeetingPillView.swift")
        XCTAssertTrue(source.contains(".suggesting(let meetingId, let deadline)"))
        XCTAssertTrue(source.contains(".suggestingReconnect(let meetingId, _, _, let deadline)"))
        XCTAssertTrue(source.contains("EdgeMeetingPrompt("))
        XCTAssertTrue(source.contains(".id(meetingId)"))
        XCTAssertTrue(source.contains("guard controller.state == expected"))
    }

    func test_meeting_prompt_and_recording_states_do_not_draw_panel_shadow() {
        XCTAssertFalse(MeetingPillPanel.hasWindowShadow(for: .suggesting(
            meetingId: UUID(),
            deadline: Date().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
        )))
        XCTAssertFalse(MeetingPillPanel.hasWindowShadow(for: .recording(
            meetingId: UUID(),
            audioLevel: 0,
            duration: 0
        )))
        XCTAssertFalse(MeetingPillPanel.hasWindowShadow(for: .paused(
            meetingId: UUID(),
            audioLevel: 0,
            duration: 0
        )))
    }

    // MARK: - (3) Yes button emits .accept with buffer snapshot

    /// The Yes button must:
    /// - Trigger a `buffer.snapshot()` call.
    /// - Emit `.accept(meetingId, snapshot)` carrying the snapshot's
    ///   bytes so Stage 4 MeetingRecorder can splice them at the head
    ///   of the recording.
    /// - Transition the pill to `.hidden`.
    func test_yes_button_emits_accept_with_buffer_snapshot() async {
        let buffer = StubBuffer()
        let expectedSnapshot = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x01, 0x02])
        buffer.setSnapshotReturn(expectedSnapshot)

        let controller = makeController(buffer: buffer)
        let stream = controller.events
        let meetingId = UUID()
        controller.show(.suggesting(
            meetingId: meetingId,
            deadline: Date().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
        ))

        await controller._testTapAccept()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        XCTAssertEqual(events.count, 1, "Expected one accept event")
        if case .accept(let id, let snapshot) = events.first {
            XCTAssertEqual(id, meetingId, "Accept must carry the meetingId from show()")
            XCTAssertEqual(snapshot, expectedSnapshot,
                           "Accept must carry the bytes returned by buffer.snapshot()")
        } else {
            XCTFail("Expected .accept, got \(String(describing: events.first))")
        }
        XCTAssertEqual(buffer.snapshotCalls, 1, "snapshot() must be called once on Yes")
        XCTAssertEqual(controller.state, .hidden,
                       "Pill must transition to .hidden after accept")
    }

    func test_reconnect_button_emits_previous_meeting_gap_and_snapshot() async {
        let buffer = StubBuffer()
        let expectedSnapshot = Data([0xCA, 0xFE])
        buffer.setSnapshotReturn(expectedSnapshot)
        let controller = makeController(buffer: buffer)
        let stream = controller.events
        let previousId = UUID()
        controller.show(.suggestingReconnect(
            meetingId: UUID(),
            previousMeetingId: previousId,
            gapSeconds: 94,
            deadline: Date().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
        ))

        await controller._testTapReconnect()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        guard case .reconnect(let id, let gap, let snapshot)? = events.first else {
            return XCTFail("Expected reconnect event, got \(String(describing: events.first))")
        }
        XCTAssertEqual(id, previousId)
        XCTAssertEqual(gap, 94)
        XCTAssertEqual(snapshot, expectedSnapshot)
        XCTAssertEqual(controller.state, .hidden)
    }

    func test_reconnect_gap_label_is_compact_and_exact() {
        XCTAssertEqual(EdgeMeetingRibbon.reconnect(94).gapLabel, "after 1m 34s")
        XCTAssertEqual(EdgeMeetingRibbon.reconnect(8).gapLabel, "after 8s")
    }

    // MARK: - (4) No button emits .dismiss with reason .user

    /// The No button emits `.dismiss(reason: .user)` (distinct from the
    /// deadline's `.timeout`) and transitions to `.hidden`. The
    /// coordinator uses this distinction for the cooldown timer (both
    /// engage cooldown, but observability separates them).
    func test_no_button_emits_dismiss_with_reason_user() async {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let stream = controller.events
        controller.show(.suggesting(
            meetingId: UUID(),
            deadline: Date().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
        ))

        await controller._testTapDismiss()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        XCTAssertEqual(events.count, 1, "Expected one dismiss event")
        if case .dismiss(let reason) = events.first {
            XCTAssertEqual(reason, .user,
                           "No-button must emit .user (timeout is the deadline case)")
        } else {
            XCTFail("Expected .dismiss(reason: .user), got \(String(describing: events.first))")
        }
        XCTAssertEqual(controller.state, .hidden,
                       "Pill must transition to .hidden after user dismiss")
    }

    // MARK: - (Stage 4) Pause/resume events transition .recording <-> .paused

    /// `pause()` while in `.recording` must transition the controller to
    /// `.paused` and emit a `.pause(meetingId)` event onto the events stream
    /// so the coordinator can call `recorder.pause()`. Symmetric to
    /// `accept` / `dismiss`: same single-source-of-truth, no silent state
    /// drift between view and coordinator.
    func test_pause_event_transitions_to_paused_state() async {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let stream = controller.events
        let meetingId = UUID()
        controller.show(.recording(meetingId: meetingId, audioLevel: 0.5, duration: 1.0))

        controller.pause()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        XCTAssertEqual(events.count, 1, "Expected one pause event")
        if case .pause(let id) = events.first {
            XCTAssertEqual(id, meetingId,
                           "Pause event must carry the meetingId from the recording state")
        } else {
            XCTFail("Expected .pause, got \(String(describing: events.first))")
        }
        switch controller.state {
        case .paused(let id, _, _):
            XCTAssertEqual(id, meetingId)
        default:
            XCTFail("Controller must be in .paused after pause(); got \(controller.state)")
        }
    }

    /// `resume()` while in `.paused` must emit `.resume(meetingId)` and
    /// transition back to `.recording`. The waveform / timer rebind on
    /// the new state without bouncing through `.hidden`.
    func test_resume_event_transitions_back_to_recording() async {
        let buffer = StubBuffer()
        let controller = makeController(buffer: buffer)
        let stream = controller.events
        let meetingId = UUID()
        controller.show(.paused(meetingId: meetingId, audioLevel: 0.0, duration: 5.0))

        controller.resume()

        let events = await collectEvents(from: stream, count: 1, within: 1.0)
        XCTAssertEqual(events.count, 1, "Expected one resume event")
        if case .resume(let id) = events.first {
            XCTAssertEqual(id, meetingId,
                           "Resume event must carry the meetingId from the paused state")
        } else {
            XCTFail("Expected .resume, got \(String(describing: events.first))")
        }
        switch controller.state {
        case .recording(let id, _, _):
            XCTAssertEqual(id, meetingId)
        default:
            XCTFail("Controller must be in .recording after resume(); got \(controller.state)")
        }
    }

    func test_narrow_external_screen_uses_two_rows_for_reconnect() {
        let visible = NSRect(x: -22500, y: -20300, width: 380, height: 820)
        var screen = IslandScreenDescriptor(uuid: "auxiliary", frame: visible, visibleFrame: visible,
            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        let ribbon = EdgeMeetingRibbon.reconnect(42)
        for side in [IslandPosition.top, .bottom, .left, .right] {
            screen.edge = EdgeAnchor(side: side, fraction: 1)
            let frame = MeetingPillPanel.suggestionFrame(on: screen, ribbon: ribbon)
            XCTAssertEqual(frame.size, ribbon.size(fitting: MeetingPillPanel.edgeWidth(on: screen)))
            XCTAssertEqual(frame.height, 84)
            XCTAssertTrue(visible.contains(frame))
        }
    }
}
