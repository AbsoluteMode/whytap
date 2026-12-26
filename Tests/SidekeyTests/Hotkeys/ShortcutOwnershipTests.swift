import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Sidekey

@MainActor
final class ShortcutOwnershipTests: XCTestCase {
    private func carbon(_ combo: HotkeyTapCombo, press: @escaping () -> Void,
                        release: @escaping () -> Void = {},
                        dispatch: @escaping CarbonHotkeyMonitor.DispatchFn = { $0() }) -> CarbonHotkeyMonitor {
        CarbonHotkeyMonitor(keyCode: combo.keyCode, modifiers: combo.modifiers, hotKeyIDValue: 100,
                            onHotkey: press, onHotkeyReleased: release,
                            registerHotKey: { _, _, _, _, _, _ in XCTFail(); return -1 },
                            unregisterHotKey: { _ in XCTFail(); return -1 },
                            installHandler: { _, _, _, _, _, _ in XCTFail(); return -1 },
                            removeHandler: { _ in XCTFail(); return -1 }, dispatchOnMain: dispatch)
    }

    func testSettingsOwnsRegisteredApprovalAndMeetingKeysUntilRelease() {
        let recording = HotkeyRecordingSession<Int>()
        var received: [HotkeyShortcut] = []
        var fired = 0
        recording.start(1, current: nil, monitorsEvents: false) { shortcut, _ in received.append(shortcut) }
        defer { recording.stop() }
        XCTAssertTrue(HotkeyRecordingCapture.isActive)
        for combo in [HotkeyConfiguration.agentAccept, .optionM, HotkeyConfiguration.agentDecline] {
            let monitor = carbon(combo, press: { fired += 1 }, release: { fired += 1 })
            monitor.handleHotKeyEvent()
            monitor.handleHotKeyReleaseEvent()
        }
        XCTAssertEqual(fired, 0)
        XCTAssertEqual(received, [.combo(HotkeyConfiguration.agentAccept), .combo(.optionM), .combo(HotkeyConfiguration.agentDecline)])
    }

    func testReleasingRecorderEndsOnlyItsOwnCaptureOnce() {
        var stops = 0
        var first: HotkeyRecordingSession<Int>? = HotkeyRecordingSession()
        var second: HotkeyRecordingSession<String>? = HotkeyRecordingSession()
        first?.start(1, current: nil, monitorsEvents: false, onStop: { stops += 1 }) { _, _ in XCTFail() }
        second?.start("next", current: nil, monitorsEvents: false, onStop: { stops += 1 }) { _, _ in XCTFail() }
        first = nil
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(HotkeyRecordingCapture.isActive)
        XCTAssertTrue(AppState.shared.hotkeyRecordingActive)
        second = nil
        XCTAssertEqual(stops, 2)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertFalse(AppState.shared.hotkeyRecordingActive)
    }

    func testRecorderChangeInvalidatesQueuedActionsAndOnlyCurrentSessionCanStop() {
        let first = HotkeyRecordingSession<Int>()
        let second = HotkeyRecordingSession<Int>()
        var work: [() -> Void] = []
        var fired = 0
        let monitor = carbon(HotkeyConfiguration.agentAccept, press: { fired += 1 }, dispatch: { work.append($0) })
        monitor.handleHotKeyEvent()
        first.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        second.start(2, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        XCTAssertNil(first.target)
        first.stop()
        XCTAssertTrue(AppState.shared.hotkeyRecordingActive)
        second.stop()
        work.forEach { $0() }
        XCTAssertEqual(fired, 0)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
    }

    func testComboTeardownEndsStartedHoldOnceWithoutTurningPendingIntoTap() {
        var actions: [String] = []
        for held in [false, true] {
            let controller = AgentComboGestureController(tapAction: .text, holdEnabled: true, captureSnapshot: { nil },
                onSnapshot: { _ in }, onTextTap: { actions.append("tap") }, onVoiceTap: {},
                onHoldStart: { actions.append("start") }, onHoldEnd: { actions.append("end") })
            controller.pressed()
            if held { controller.thresholdElapsedForTesting() }
        }
        XCTAssertEqual(actions, ["start", "end"])
    }

    private func key(_ type: NSEvent.EventType, _ code: Int, flags: UInt = 0) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .init(rawValue: flags),
            timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(code)))
    }

    func testArmedApprovalCannotConsumeRecorderInputIncludingLocalFallback() async throws {
        let approval = AgentApprovalKeys()
        let recorder = HotkeyRecordingSession<Int>()
        let prompt = PermissionPrompt(id: "test", toolName: "example", summary: "demo", inputJSON: "{}")
        var decisions: [Bool] = []
        var recorded: [HotkeyShortcut] = []
        let combo = HotkeyConfiguration.agentAccept
        let monitor = carbon(combo, press: { approval.choose(true, for: approval.presentation) })
        defer { recorder.stop(); approval.dismiss() }
        for presentedFirst in [true, false] {
            func show() { approval.present(prompt, flags: { [] }) { decisions.append($0) } }
            if presentedFirst { show() }
            recorder.start(1, current: nil, monitorsEvents: false) { value, _ in recorded.append(value) }
            if !presentedFirst { show() }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(approval.armed)
            XCTAssertNil(recorder.handle(try key(.flagsChanged, kVK_Option, flags: 0x80020)))
            monitor.handleHotKeyEvent()
            monitor.handleHotKeyReleaseEvent()
            XCTAssertTrue(recorded.isEmpty)
            XCTAssertNil(recorder.handle(try key(.flagsChanged, kVK_Option)))
            XCTAssertEqual(recorded, [.combo(combo)])
            XCTAssertFalse(approval.handle(keyCode: combo.keyCode, flags: .option, repeating: false))
            XCTAssertEqual(decisions, [])
            recorder.stop()
            recorded.removeAll()
        }
        monitor.handleHotKeyEvent()
        monitor.handleHotKeyReleaseEvent()
        XCTAssertEqual(decisions, [true])
    }

    func testFeatureRecorderRejectsRegisteredMeetingWithoutFiringAndAcceptsRetry() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HotkeyPreferences(defaults: defaults)
        let session = HotkeyRecordingSession<FeatureHotkey>()
        let editor = FeatureShortcutEditor(hotkey: .googleVoice, preferences: prefs, recording: session)
        defer { editor.cancel() }
        editor.startRecording(monitorsEvents: false)
        let meeting = carbon(.optionM, press: { XCTFail("Meeting fired") })
        meeting.handleHotKeyEvent()
        meeting.handleHotKeyReleaseEvent()
        XCTAssertTrue(editor.isRecording)
        XCTAssertTrue(editor.conflicts.first?.actionTitles.contains("Meeting record") == true)
        XCTAssertNil(session.handle(try key(.keyDown, kVK_ANSI_Period, flags: 0x80020)))
        XCTAssertNil(session.handle(try key(.keyUp, kVK_ANSI_Period)))
        XCTAssertEqual(prefs.googleSearchVoiceShortcut, .combo(.optionPeriod))
        XCTAssertFalse(editor.isRecording)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
    }

    func testRightModifierTapWaitsForReleaseAndLosesToChords() throws {
        let down = try key(.flagsChanged, kVK_RightCommand, flags: 0x100010)
        let up = try key(.flagsChanged, kVK_RightCommand)
        var fired = 0
        let monitor = ModifierOnlyHotkeyMonitor(key: .rightCommand, onHotkey: { fired += 1 })
        monitor.handle(down)
        XCTAssertEqual(fired, 0)
        monitor.handle(try key(.keyDown, kVK_ANSI_C, flags: 0x100010))
        monitor.handle(up)
        monitor.handle(down)
        HotkeyFlags.noteConsumedChord()
        monitor.handle(up)
        monitor.handle(down)
        monitor.handle(try key(.flagsChanged, kVK_Shift, flags: 0x120010))
        monitor.handle(try key(.flagsChanged, kVK_Shift, flags: 0x100010))
        monitor.handle(up)
        XCTAssertEqual(fired, 0)
        monitor.handle(down)
        monitor.handle(up)
        XCTAssertEqual(fired, 1)
    }

    func testFirstNewPressAfterRecorderConsumedThePreviousRelease() throws {
        let down = try key(.flagsChanged, kVK_RightCommand, flags: 0x100010)
        let up = try key(.flagsChanged, kVK_RightCommand)
        var taps = 0
        let monitor = ModifierOnlyHotkeyMonitor(key: .rightCommand, onHotkey: { taps += 1 })
        let state = RightCmdGestureStateMachine(captureSnapshot: { nil })
        state.configure(onSnapshot: { _ in }, onTap: { taps += 1 }, onHoldStart: { XCTFail() },
            onHoldEnd: { XCTFail() }, onCancel: { XCTFail() }, onScheduleThreshold: {}, onCancelThreshold: {})
        monitor.handle(down)
        _ = state.handle(.flagsChanged(rawFlags: 0x100010))
        let recorder = HotkeyRecordingSession<Int>()
        recorder.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        recorder.stop()
        XCTAssertEqual(taps, 0)
        monitor.handle(down)
        monitor.handle(up)
        _ = state.handle(.flagsChanged(rawFlags: 0x100010))
        _ = state.handle(.flagsChanged(rawFlags: 0))
        XCTAssertEqual(taps, 2)
    }

    func testQueuedActorActionExpiresEvenAfterTheRecorderCloses() async {
        var fired: [Int] = []
        HotkeyRecordingCapture.enqueueAction { fired.append(1) }
        let recorder = HotkeyRecordingSession<Int>()
        recorder.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        HotkeyRecordingCapture.enqueueAction { fired.append(2) }
        recorder.stop()
        await withCheckedContinuation { resumed in
            HotkeyRecordingCapture.enqueueAction {
                fired.append(3)
                resumed.resume()
            }
        }
        XCTAssertEqual(fired, [3])
    }

    func testHoldDoesNotStartDuringCaptureAndReleasesExactlyOnce() throws {
        let down = try key(.flagsChanged, kVK_RightOption, flags: 0x80040)
        let up = try key(.flagsChanged, kVK_RightOption)
        var actions: [String] = []
        let monitor = ModifierOnlyHotkeyMonitor(key: .rightOption, onHotkey: { actions.append("start") },
            onHotkeyReleased: { actions.append("end") }, onCancel: { actions.append("cancel") })
        monitor.handle(down)
        let session = HotkeyRecordingSession<Int>()
        session.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        monitor.thresholdElapsed()
        session.stop()
        monitor.handle(up)
        monitor.handle(down)
        monitor.thresholdElapsed()
        monitor.handle(up)
        monitor.handle(down)
        monitor.thresholdElapsed()
        monitor.handle(try key(.keyDown, kVK_ANSI_M, flags: 0x80040))
        monitor.handle(up)
        XCTAssertEqual(actions, ["start", "end", "start", "cancel"])
    }

    func testMissingAppKitLetterAndLateTimersCannotStartAgentOrSearch() {
        let state = RightCmdGestureStateMachine(captureSnapshot: { nil })
        state.configure(onSnapshot: { _ in }, onTap: { XCTFail() }, onHoldStart: { XCTFail() },
            onHoldEnd: { XCTFail() }, onCancel: { XCTFail() }, onScheduleThreshold: {}, onCancelThreshold: {},
            onGoogleTextTap: { XCTFail() }, onGoogleHoldStart: { XCTFail() })
        let session = HotkeyRecordingSession<Int>()
        for flags: UInt64 in [0x100010, 0x80040] {
            _ = state.handle(.flagsChanged(rawFlags: flags))
            let intercepted = carbon(.optionM, press: {})
            intercepted.handleHotKeyEvent()
            _ = state.handle(.flagsChanged(rawFlags: 0))
            XCTAssertEqual(state.state, .idle)
            _ = state.handle(.flagsChanged(rawFlags: flags))
            session.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
            _ = state.handle(.thresholdElapsed)
            _ = state.handle(.googleGraceElapsed)
            _ = state.handle(.flagsChanged(rawFlags: flags))
            session.stop()
            _ = state.handle(.flagsChanged(rawFlags: 0))
            XCTAssertEqual(state.state, .idle)
        }
    }

    func testRightOptionBeforeVoiceComboCannotCancelGoogleToggle() {
        let state = RightCmdGestureStateMachine(captureSnapshot: { nil })
        state.configure(onSnapshot: { _ in }, onTap: { XCTFail() }, onHoldStart: { XCTFail() },
            onHoldEnd: { XCTFail() }, onCancel: { XCTFail() }, onScheduleThreshold: {}, onCancelThreshold: {},
            onGoogleTextTap: { XCTFail() }, onGoogleHoldStart: { XCTFail() }, onGoogleCancel: { XCTFail() })
        _ = state.handle(.flagsChanged(rawFlags: 0x80040))
        _ = state.handle(.keyDown(keyCode: Int64(kVK_ANSI_Period), rawFlags: 0x80040))
        _ = state.handle(.flagsChanged(rawFlags: 0))
        XCTAssertEqual(state.state, .idle)
    }

    func testHeldDropAndItsDelayedStartYieldToRecording() {
        var work: [() -> Void] = []
        let monitor = SpaceHoldMonitor(triggerKeyCode: CGKeyCode(kVK_ANSI_D), requiredModifiers: .maskAlternate,
            onHotkey: { XCTFail("Drop started") }, onHotkeyReleased: { XCTFail("Unowned release") },
            onCancel: { XCTFail() }, scheduleThreshold: { _ in }, cancelThreshold: {},
            frontmostApp: { (123, "test") }, isEditable: { _, _ in true }, postEvent: { _, _ in XCTFail() },
            runOnDetectorQueue: { $0() }, runEditableCheckOffTapThread: { $0() }, dispatchCallback: { work.append($0) })
        let recorder = HotkeyRecordingSession<Int>()
        func trigger(_ type: CGEventType) -> SpaceHoldMonitor.TapDecision {
            monitor.handleTapEvent(type: type, keyCode: CGKeyCode(kVK_ANSI_D), isRepeat: false, flags: .maskAlternate)
        }
        XCTAssertEqual(trigger(.keyDown), .swallow)
        monitor.fireThreshold()
        recorder.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        _ = trigger(.keyUp)
        work.forEach { $0() }
        XCTAssertEqual(trigger(.keyDown), .passThrough)
        monitor.fireThreshold()
        XCTAssertEqual(trigger(.keyUp), .passThrough)
        recorder.stop()
        XCTAssertEqual(trigger(.keyDown), .swallow)
        recorder.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        recorder.stop()
        monitor.fireThreshold()
        XCTAssertEqual(trigger(.keyUp), .passThrough)
    }
}
