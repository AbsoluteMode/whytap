import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The answer close interceptor must react to BARE Escape only.
/// Modified Escape chords (⌘⎋, ⌥⎋, …) are other apps' / the system's
/// shortcuts, and non-Escape keys must never trigger the close.
final class EscapeCloseEventMonitorTests: XCTestCase {
    func testBareEscapeTriggers() {
        XCTAssertTrue(EscapeCloseEventMonitor.isBareEscape(keyCode: 53, modifierFlags: []))
    }

    func testModifiedEscapeChordsDoNotTrigger() {
        for flags in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            XCTAssertFalse(
                EscapeCloseEventMonitor.isBareEscape(keyCode: 53, modifierFlags: flags),
                "Escape with \(flags) is a chord, not the bare close key"
            )
        }
    }

    func testKeyboardStateModifiersDoNotBlockEscape() {
        // Caps Lock / fn are keyboard state, not a chord — Esc stays bare Esc.
        XCTAssertTrue(EscapeCloseEventMonitor.isBareEscape(keyCode: 53, modifierFlags: [.capsLock]))
        XCTAssertTrue(EscapeCloseEventMonitor.isBareEscape(keyCode: 53, modifierFlags: [.function]))
    }

    func testOtherKeysDoNotTrigger() {
        XCTAssertFalse(EscapeCloseEventMonitor.isBareEscape(keyCode: 12, modifierFlags: []))
        XCTAssertFalse(EscapeCloseEventMonitor.isBareEscape(keyCode: 0, modifierFlags: []))
    }

    func testOnlyFirstAnswerPressIsConsumedThroughRelease() {
        var filter = EscapeCloseKeyFilter()
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: false).swallow)
        filter.showAnswer()
        let first = filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: false)
        XCTAssertTrue(first.swallow)
        XCTAssertNotNil(first.closeGeneration)
        filter.hideAnswer()
        let repeated = filter.decide(type: .keyDown, keyCode: 53, flags: .maskCommand, isRepeat: true)
        XCTAssertTrue(repeated.swallow)
        XCTAssertNil(repeated.closeGeneration)
        XCTAssertTrue(filter.decide(type: .keyUp, keyCode: 53, flags: [], isRepeat: false).swallow)
        XCTAssertFalse(filter.needsTap)
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: false).swallow)
        XCTAssertFalse(filter.decide(type: .keyUp, keyCode: 53, flags: [], isRepeat: false).swallow)
    }

    func testPreheldEscapeAndModifiedChordsStayWithUnderlyingApp() {
        var filter = EscapeCloseKeyFilter()
        filter.showAnswer()
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: true).swallow)
        XCTAssertFalse(filter.decide(type: .keyUp, keyCode: 53, flags: [], isRepeat: false).swallow)
        for flags in [CGEventFlags.maskCommand, .maskAlternate, .maskControl, .maskShift] {
            XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 53, flags: flags, isRepeat: false).swallow)
            XCTAssertFalse(filter.decide(type: .keyUp, keyCode: 53, flags: flags, isRepeat: false).swallow)
        }
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 0, flags: [], isRepeat: false).swallow)
        XCTAssertTrue(filter.answerVisible)
        XCTAssertTrue(filter.decide(type: .keyDown, keyCode: 53, flags: .maskAlphaShift, isRepeat: false).swallow)
    }

    func testMissingReleaseCannotStealNextPhysicalPress() {
        var filter = EscapeCloseKeyFilter()
        filter.showAnswer()
        XCTAssertTrue(filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: false).swallow)
        filter.hideAnswer()
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: 53, flags: [], isRepeat: false).swallow)
        XCTAssertFalse(filter.needsTap)
    }
}

/// Synthetic events enter a fake tap callback directly; never post input or
/// install an event tap in the user's session.
@MainActor
final class EscapeCloseTapLifecycleTests: XCTestCase {
    func testShotReceivesEscapeBeforeEditAndTheNextPressStillClosesEdit() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        var closes = 0
        monitor.setOnHotkey { closes += 1 }
        try monitor.start()
        defer { ShotHotkeyRouting.isActive = false; monitor.stop() }

        ShotHotkeyRouting.isActive = true
        XCTAssertFalse(tap.send(.keyDown))
        ShotHotkeyRouting.isActive = false
        XCTAssertFalse(tap.send(.keyDown, isRepeat: true))
        XCTAssertFalse(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 0)

        XCTAssertTrue(tap.send(.keyDown))
        // Opening Shot mid-press must not leave the tap waiting for key-up.
        ShotHotkeyRouting.isActive = true
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 1)
    }

    func testPinnedCaseClaimsExactlyOnePressAheadOfCompetingTapsThenReleases() async throws {
        let state = AppState()
        let pin = IslandCasePin(projectID: UUID())
        state.casePin = pin
        state.phase = .recording
        state.caseApprovalActive = true
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(priority: true, tap: tap, escapeIsDown: { true })
        var closes = 0
        monitor.setOnHotkey { [weak monitor] in
            closes += 1
            state.closeCasePin(pin.id)
            monitor?.stop()
        }
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        event.flags = []
        XCTAssertFalse(pinnedCaseConsumesEscape(.keyDown, event))
        try monitor.start()
        XCTAssertFalse(tap.send(.keyDown, flags: .maskCommand))
        XCTAssertFalse(tap.send(.keyDown, keyCode: 0))
        // A newly installed approval/Drop hook sees this physical press first.
        XCTAssertTrue(pinnedCaseConsumesEscape(.keyDown, event))
        await settle()
        XCTAssertNil(state.casePin)
        XCTAssertTrue(state.caseApprovalActive)
        XCTAssertEqual(state.phase, .recording)
        XCTAssertEqual(closes, 1)
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertTrue(pinnedCaseConsumesEscape(.keyUp, event))
        await settle()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(pinnedCaseConsumesEscape(.keyDown, event))
        XCTAssertEqual(closes, 1)
    }

    func testPinnedCaseCrossAndDelayedEscapeCannotCloseNextOpening() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(priority: true, tap: tap, escapeIsDown: { true })
        let state = AppState()
        let old = IslandCasePin(projectID: UUID())
        let new = IslandCasePin(projectID: old.projectID)
        state.casePin = old
        monitor.setOnHotkey { state.closeCasePin(old.id) }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown))
        state.closeCasePin(old.id)
        monitor.stop()
        state.casePin = new
        monitor.setOnHotkey { state.closeCasePin(new.id) }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(state.casePin, new)
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertNil(state.casePin)
        monitor.stop()
    }

    func testDismissalDrainsPressThenDisposesTapAndPassesNextEscape() async throws {
        let tap = FakeEscapeCloseTap()
        var held = true
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { held })
        var closes = 0
        monitor.setOnHotkey { [weak monitor] in closes += 1; monitor?.stop() }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertEqual(closes, 0, "Close is deferred off the event tap thread")
        await settle()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(tap.stops, 0, "Retain ownership until this press finishes")
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertFalse(tap.send(.keyDown, keyCode: 0))
        held = false
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(tap.send(.keyDown))
        XCTAssertFalse(tap.send(.keyUp))
        XCTAssertEqual(closes, 1)
    }

    func testClickDismissalImmediatelyReleasesEscape() throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        monitor.setOnHotkey {}
        try monitor.start()
        monitor.stop()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(tap.send(.keyDown))
    }

    func testRecorderGetsEscapeAheadOfPinnedCaseAndAnswer() async throws {
        for priority in [true, false] {
            let tap = FakeEscapeCloseTap()
            let monitor = EscapeCloseEventMonitor(priority: priority, tap: tap, escapeIsDown: { false })
            var closes = 0
            monitor.setOnHotkey { closes += 1 }
            try monitor.start()
            let recorder = HotkeyRecordingSession<Int>()
            recorder.start(1, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
            XCTAssertFalse(tap.send(.keyDown))
            recorder.stop()
            XCTAssertFalse(tap.send(.keyUp))
            await settle()
            XCTAssertEqual(closes, 0)
            XCTAssertTrue(tap.send(.keyDown))
            XCTAssertTrue(tap.send(.keyUp))
            await settle()
            XCTAssertEqual(closes, 1)
            monitor.stop()
        }
    }

    func testHistoryOwnsEscapeBeforeTheAnswerOrEdit() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        var closes = 0
        monitor.setOnHotkey { closes += 1 }
        try monitor.start()
        defer { HistoryHotkeyRouting.setKey(false); monitor.stop() }
        HistoryHotkeyRouting.setKey(true)
        XCTAssertFalse(tap.send(.keyDown))
        HistoryHotkeyRouting.setKey(false)
        XCTAssertFalse(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 1)
    }

    func testSuspendedAnswerLetsDropCancelWithoutTranscribingOnRelease() throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        monitor.setOnHotkey { XCTFail("The answer must not take Drop's cancel") }
        try monitor.start()
        var drop = SpaceHoldDetector()
        _ = drop.handle(.spaceKeyDown(isRepeat: false))
        _ = drop.handle(.thresholdFired)
        _ = drop.handle(.editableResolved(isEditable: true))
        XCTAssertEqual(drop.state, .armed)
        monitor.stop() // The interaction publisher suspends answer ownership.
        XCTAssertFalse(tap.send(.keyDown))
        XCTAssertEqual(drop.handle(.escapeKeyDown), [.cancelDrop])
        XCTAssertFalse(drop.handle(.spaceKeyUp).contains(.stopAndTranscribe))
    }

    private final class LanguagePanel: NSPanel {
        var keyForTesting = false
        override var isKeyWindow: Bool { keyForTesting }
    }

    func testLanguageEditorGetsEscapeWhileAgentAnswerStaysOpen() async throws {
        let store = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: store, dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        await store.consume(AsyncStream { $0.yield(.summaryDelta(text: "Answer")); $0.finish() })
        flow.refreshFromResponseStore()
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertNil(store.displayedPermission)
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        monitor.setOnHotkey { store.reset(); flow.refreshFromResponseStore() }
        try monitor.start()
        defer { monitor.stop() }

        let bridge = IslandHoverHitBridge()
        var dismissed = false
        let dismissal = bridge.dismissals.sink { dismissed = true }
        defer { dismissal.cancel() }
        let picker = IslandLanguagePickerPanel(selectedLanguage: nil, onSelectLanguage: { _ in XCTFail() })
            .environment(\.islandHoverNavigation, IslandHoverNavigationContext(bridge: bridge, context: "fixture"))
        let host = NSHostingView(rootView: picker.frame(width: 328, height: 145))
        let panel = LanguagePanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 328, height: 145),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.keyForTesting = false; panel.close() }
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        await settle()
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(LanguageSearchEscapeRouting.isFocused)
        panel.keyForTesting = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        XCTAssertTrue(LanguageSearchEscapeRouting.isFocused)
        XCTAssertTrue(panel.makeFirstResponder(nil))
        XCTAssertFalse(LanguageSearchEscapeRouting.isFocused)
        XCTAssertTrue(panel.makeFirstResponder(editor))
        XCTAssertTrue(LanguageSearchEscapeRouting.isFocused)
        editor.string = "e"
        editor.didChangeText()
        await settle()

        func localEscape() async {
            let swallowed = tap.send(.keyDown)
            XCTAssertFalse(swallowed)
            if !swallowed { editor.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
            XCTAssertFalse(tap.send(.keyUp))
            await settle()
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(flow.answerPanelVisible)
        }
        await localEscape()
        XCTAssertTrue(editor.string.isEmpty)
        XCTAssertFalse(dismissed)
        await localEscape()
        XCTAssertTrue(dismissed)
        panel.keyForTesting = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertFalse(LanguageSearchEscapeRouting.isFocused)
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertFalse(flow.answerPanelVisible)
    }

    func testPinnedApprovalStillReceivesEscapeBeforeLanguageSearch() async throws {
        let editor = NSTextView()
        LanguageSearchEscapeRouting.setFocused(editor, true)
        defer { LanguageSearchEscapeRouting.setFocused(editor, false) }
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(priority: true, tap: tap, escapeIsDown: { false })
        var closes = 0
        monitor.setOnHotkey { closes += 1 }
        try monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 1)
    }

    func testMissingKeyUpIsCleanedWithoutStealingAnotherPress() async throws {
        let tap = FakeEscapeCloseTap()
        var held = true
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { held })
        monitor.setOnHotkey { [weak monitor] in monitor?.stop() }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown))
        await settle()
        held = false
        monitor.releaseFinishedPress()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(tap.send(.keyDown))
    }

    func testOldQueuedCloseCannotDismissNewAnswer() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { true })
        var closes = 0
        monitor.setOnHotkey { [weak monitor] in closes += 1; monitor?.stop() }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown))
        monitor.stop()
        try monitor.start()
        await settle()
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(tap.installs, 1, "Reuse the draining tap for the new answer")
        XCTAssertTrue(tap.send(.keyDown, isRepeat: true))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(tap.stops, 0)
        XCTAssertTrue(tap.send(.keyDown))
        await settle()
        XCTAssertEqual(closes, 1)
        _ = tap.send(.keyUp)
        await settle()
    }

    func testUnavailableTapDoesNotFallBackToDoubleAction() {
        let tap = FakeEscapeCloseTap()
        tap.available = false
        let monitor = EscapeCloseEventMonitor(tap: tap)
        monitor.setOnHotkey { XCTFail("Unavailable interception must not passively close too") }
        XCTAssertThrowsError(try monitor.start())
        XCTAssertFalse(tap.send(.keyDown))
    }

    func testReleaseBeforeMainQueueDismissalStillClosesOnce() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        var closes = 0
        monitor.setOnHotkey { [weak monitor] in closes += 1; monitor?.stop() }
        try monitor.start()
        XCTAssertTrue(tap.send(.keyDown))
        XCTAssertTrue(tap.send(.keyUp))
        await settle()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(tap.send(.keyDown))
    }

    func testRevokedPermissionStopsInsteadOfPersistentlyReenabling() async throws {
        let tap = FakeEscapeCloseTap()
        let monitor = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false }, canReenable: { false })
        monitor.setOnHotkey { XCTFail("A disabled tap must not dismiss through passive observation") }
        try monitor.start()
        XCTAssertFalse(tap.send(.tapDisabledByTimeout))
        await settle()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertFalse(tap.send(.keyDown))
    }

    func testControllerReleaseClearsGlobalSession() async throws {
        let tap = FakeEscapeCloseTap()
        var monitor: EscapeCloseEventMonitor? = EscapeCloseEventMonitor(tap: tap, escapeIsDown: { false })
        monitor?.setOnHotkey {}
        try monitor?.start()
        monitor = nil
        XCTAssertFalse(tap.send(.keyDown))
        await settle()
        XCTAssertEqual(tap.stops, 1)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

@MainActor
final class FakeEscapeCloseTap: EscapeCloseTapDriving {
    var available = true
    var installs = 0
    var stops = 0
    private var callback: CGEventTapCallBack?

    func install(callback: @escaping CGEventTapCallBack) -> Bool {
        self.callback = callback
        installs += 1
        return available
    }

    func enable(_ enabled: Bool) { if !enabled { stops += 1 } }

    func send(_ type: CGEventType, keyCode: CGKeyCode = 53, flags: CGEventFlags = [], isRepeat: Bool = false) -> Bool {
        guard let callback, let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: type == .keyDown)
        else { return false }
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return callback(OpaquePointer(bitPattern: 1)!, type, event, nil) == nil
    }
}
