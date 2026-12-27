import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class HistoryDuringDropTests: XCTestCase {
    let key = HotkeyTapCombo(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(optionKey), keyTitle: "X")

    func testHoldDropLetsOnlyRegisteredShortcutAndFocusedHistoryKeysThrough() {
        var started = 0, finished = 0, cancelled = 0
        let monitor = SpaceHoldMonitor(
            onHotkey: { started += 1 }, onHotkeyReleased: { finished += 1 },
            onCancel: { cancelled += 1 },
            makeTap: { _ in nil }, enableTap: { _ in },
            scheduleThreshold: { _ in }, cancelThreshold: {},
            frontmostApp: { (pid_t(1234), "com.example.app") },
            isEditable: { _, _ in true }, postEvent: { _, _ in },
            runOnDetectorQueue: { $0() }, runEditableCheckOffTapThread: { $0() },
            dispatchCallback: { $0() }, log: { _, _ in }
        )
        func down(_ code: Int, _ flags: CGEventFlags = [], repeating: Bool = false) -> SpaceHoldMonitor.TapDecision {
            monitor.handleTapEvent(type: .keyDown, keyCode: UInt16(code), isRepeat: repeating, flags: flags)
        }
        defer {
            HistoryHotkeyRouting.setShortcut(nil)
            HistoryHotkeyRouting.setKey(false)
        }
        _ = down(kVK_Space)
        monitor.fireThreshold()
        XCTAssertEqual(started, 1)
        XCTAssertEqual(down(kVK_ANSI_X, .maskAlternate), .swallow)
        HistoryHotkeyRouting.setShortcut(key)
        XCTAssertEqual(down(kVK_ANSI_X, [.maskAlternate, .maskAlphaShift]), .passThrough)
        XCTAssertEqual(down(kVK_ANSI_X, .maskAlternate, repeating: true), .swallow)
        XCTAssertEqual(down(kVK_ANSI_X, [.maskAlternate, .maskCommand]), .swallow)
        XCTAssertEqual(down(kVK_DownArrow), .swallow)
        XCTAssertEqual(down(kVK_DownArrow, .maskCommand), .swallow)
        HistoryHotkeyRouting.setKey(true)
        XCTAssertEqual(down(kVK_ANSI_X), .swallow)
        XCTAssertEqual(down(kVK_Space, repeating: true), .swallow)
        XCTAssertEqual(down(kVK_DownArrow, [.maskSecondaryFn, .maskNumericPad]), .passThrough)
        XCTAssertEqual(down(kVK_UpArrow, repeating: true), .passThrough)
        for code in [kVK_UpArrow, kVK_DownArrow] {
            XCTAssertEqual(down(code, [.maskCommand, .maskSecondaryFn, .maskNumericPad]), .passThrough)
            XCTAssertEqual(down(code, .maskCommand, repeating: true), .passThrough)
            for extra: CGEventFlags in [.maskShift, .maskAlternate, .maskControl] {
                XCTAssertEqual(down(code, [.maskCommand, extra]), .swallow)
            }
        }
        XCTAssertEqual(down(kVK_LeftArrow, .maskCommand), .swallow)
        XCTAssertEqual(down(kVK_RightArrow, .maskCommand), .swallow)
        XCTAssertEqual(down(kVK_Return), .passThrough)
        XCTAssertEqual(down(kVK_Return, repeating: true), .swallow)
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
            XCTAssertEqual(down(code, [.maskCommand, .maskNumericPad]), .passThrough)
            XCTAssertEqual(down(code, .maskCommand, repeating: true), .swallow)
            XCTAssertEqual(down(code, [.maskCommand, .maskShift]), .swallow)
        }
        XCTAssertEqual(down(kVK_Escape), .passThrough)
        HistoryHotkeyRouting.setKey(false)
        XCTAssertEqual(down(kVK_Escape, repeating: true), .swallow)
        XCTAssertEqual(down(kVK_Return), .swallow)
        XCTAssertEqual(down(kVK_Return, .maskCommand), .swallow)
        HistoryHotkeyRouting.setShortcut(.init(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey), keyTitle: "B"))
        XCTAssertEqual(down(kVK_ANSI_X, .maskAlternate), .swallow)
        XCTAssertEqual(down(kVK_ANSI_B, .maskControl), .passThrough)
        XCTAssertEqual(cancelled, 0)
        XCTAssertEqual(monitor.handleTapEvent(type: .keyUp, keyCode: 49, isRepeat: false), .swallow)
        XCTAssertEqual(finished, 1)
        _ = down(kVK_Space)
        monitor.fireThreshold()
        XCTAssertEqual(down(kVK_Escape), .swallow)
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(finished, 1)
    }

    func testHistoryKeyboardIsReleasedBeforeExternalDelivery() {
        XCTAssertFalse(HistoryHotkeyRouting.yieldsKeyboard(.idle))
        XCTAssertFalse(HistoryHotkeyRouting.yieldsKeyboard(.recording))
        for phase in [AppPhase.transcribing, .finishing, .verifying, .inserting] {
            XCTAssertTrue(HistoryHotkeyRouting.yieldsKeyboard(phase))
        }
    }

    // Invoke the Carbon callback directly. No registered hotkey, event posting,
    // microphone, pasteboard or real history store.
    func testHistoryShortcutOpensAndClosesDuringDictationAndAgentWork() async throws {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let state = AppState()
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                            dropCleanupBrand: { nil }, agentProviderBrand: { nil })
            let bridge = IslandHoverHitBridge()
            var hasFocus = false, opens = 0, requests = 0
            var presentation: EdgePresentation?
            var actions = IslandActions.noOp
            actions.openHistory = { opens += 1; return .clipboard }
            actions.historyCards = { _ in
                [.clipboard(.init(id: 1, createdAt: Date(), payload: .text("Synthetic item")))]
            }
            actions.historyPasteTargetName = { "Test editor" }
            actions.pasteHistoryCards = { _ in XCTFail("Opening and closing never pastes") }
            let view = IslandView(compactHeight: 38, edge: EdgeAnchor(side: side, fraction: 0.5),
                onEdgeChange: { presentation = $0 }, appState: state,
                onKeyboardFocusRequest: { if !$0 { hasFocus = false } },
                onHistoryFocusRequest: { hasFocus = true }, hoverHitBridge: bridge, actions: actions,
                agentFlow: flow, cancelAgentFlow: { XCTFail("Agent was cancelled") })
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 940, height: 690),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(130))
                host.layoutSubtreeIfNeeded()
            }
            let binding = try XCTUnwrap(ToolHotkeyBinding.resolve([.clipboard: .combo(key)]).first)
            let shortcut = CarbonHotkeyMonitor(keyCode: key.keyCode, modifiers: key.modifiers,
                                                hotKeyIDValue: binding.hotKeyID, onHotkey: {
                guard case .openPanel(let panel) = HoverSlotRouter.effect(for: binding.tool) else {
                    return XCTFail("History hotkey should open a panel")
                }
                requests += 1
                state.programmaticHoverExpansion = true
                state.programmaticHoverPanelRequest = .init(panel: panel, token: requests)
            })
            try await settle()
            for phase in [AgentPhase.idle, .voiceRecording, .executing] {
                state.phase = phase == .idle ? .recording : .idle
                flow.dropPhaseChanged(state.phase)
                state.agentPhase = phase
                flow.agentPhaseChanged(phase)
                if state.phase == .recording { flow.dropTranscriptUpdated("Preserve my words") }
                try await settle()
                shortcut.handleHotKeyEvent()
                try await settle()
                XCTAssertTrue(bridge.dispatchEnabled && hasFocus)
                XCTAssertEqual(opens, requests)
                XCTAssertEqual(presentation?.fan?.command, .clipboard)
                XCTAssertNotNil(bridge.edgeHistoryKeys)
                bridge.dismissals.send()
                try await settle()
                XCTAssertFalse(bridge.dispatchEnabled || hasFocus)
                XCTAssertEqual(state.agentPhase, phase)
                if phase == .idle {
                    XCTAssertEqual(state.phase, .recording)
                    XCTAssertEqual(flow.dropFace.wing, .recording(transcript: "Preserve my words"))
                }
            }
            XCTAssertFalse(window.isKeyWindow || window.isVisible)
        }
    }
}

extension HistoryDuringDropTests {
    func testHeldComboModifiersOnlyBelongToDropWhileHistoryIsFocused() throws {
        var cancelled = 0
        let monitor = SpaceHoldMonitor(
            triggerKeyCode: UInt16(kVK_ANSI_D), requiredModifiers: .maskAlternate,
            onHotkey: {}, onHotkeyReleased: {}, onCancel: { cancelled += 1 },
            makeTap: { _ in nil }, enableTap: { _ in },
            scheduleThreshold: { _ in }, cancelThreshold: {},
            frontmostApp: { (1234, "com.example.app") }, isEditable: { _, _ in true },
            postEvent: { _, _ in }, runOnDetectorQueue: { $0() }, runEditableCheckOffTapThread: { $0() },
            dispatchCallback: { $0() }, log: { _, _ in }
        )
        func down(_ code: Int, _ flags: CGEventFlags, synthetic: Bool = false) -> SpaceHoldMonitor.TapDecision {
            monitor.handleTapEvent(type: .keyDown, keyCode: UInt16(code), isRepeat: false,
                                   flags: flags, isSynthetic: synthetic)
        }
        defer {
            HistoryHotkeyRouting.setShortcut(nil)
            HistoryHotkeyRouting.setKey(false)
        }
        _ = down(kVK_ANSI_D, .maskAlternate)
        monitor.fireThreshold()
        HistoryHotkeyRouting.setShortcut(key)
        XCTAssertEqual(down(kVK_ANSI_X, .maskAlternate), .passThrough)
        XCTAssertEqual(down(kVK_Return, .maskAlternate), .swallow)
        HistoryHotkeyRouting.setKey(true)
        for code in [kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow,
                     kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape] {
            XCTAssertEqual(down(code, .maskAlternate), .passThrough)
            XCTAssertEqual(down(code, []), .passThrough)
        }
        XCTAssertEqual(down(kVK_DownArrow, [.maskAlternate, .maskCommand]), .passThrough)
        XCTAssertEqual(down(kVK_UpArrow, [.maskAlternate, .maskCommand, .maskShift]), .swallow)
        XCTAssertEqual(down(kVK_Return, [.maskAlternate, .maskCommand]), .passThrough)
        XCTAssertEqual(down(kVK_ANSI_KeypadEnter, [.maskAlternate, .maskCommand, .maskNumericPad]), .passThrough)
        XCTAssertEqual(down(kVK_Return, [.maskAlternate, .maskCommand, .maskControl]), .swallow)
        XCTAssertEqual(cancelled, 0)
        let row = HistoryStripCard.clipboard(.init(id: 1, createdAt: Date(), payload: .text("fixture")))
        func action(_ code: Int, _ flags: NSEvent.ModifierFlags) -> HistoryKeyAction {
            HistoryKeyDecision.action(keyCode: UInt16(code), hovered: row, selection: [row],
                                      modifiers: flags, heldDropModifiers: .maskAlternate)
        }
        XCTAssertEqual(action(kVK_DownArrow, .option), .move(1))
        XCTAssertEqual(action(kVK_DownArrow, [.option, .command]), .move(1))
        XCTAssertEqual(action(kVK_UpArrow, [.option, .command, .shift]), .pass)
        XCTAssertEqual(action(kVK_LeftArrow, .option), .switchSource(-1))
        XCTAssertEqual(action(kVK_Escape, .option), .clearSelection)
        XCTAssertTrue(HistoryKeyDecision.unmodified(.option, heldDropModifiers: .maskAlternate))
        XCTAssertFalse(HistoryKeyDecision.unmodified([.option, .shift], heldDropModifiers: .maskAlternate))
        XCTAssertEqual(action(kVK_Return, .option), .paste([row]))
        XCTAssertEqual(action(kVK_Return, [.option, .command]), .toggleSelection)
        XCTAssertEqual(action(kVK_ANSI_KeypadEnter, [.option, .command, .numericPad]), .toggleSelection)
        XCTAssertEqual(action(kVK_Return, [.option, .command, .control]), .pass)
        // A Command already held for Drop is not an extra selection gesture.
        XCTAssertEqual(HistoryKeyDecision.action(keyCode: UInt16(kVK_Return), hovered: row, selection: [],
                                                 modifiers: .command, heldDropModifiers: .maskCommand), .paste([row]))
        XCTAssertEqual(action(kVK_Return, [.option, .shift]), .pass)
        HistoryHotkeyRouting.setKey(false)
        XCTAssertEqual(down(kVK_ANSI_V, .maskCommand), .swallow)
        let event = try XCTUnwrap(AutoPasteEngine.targetedKeyEvent(
            UInt16(kVK_ANSI_V), true, .maskCommand, source: CGEventSource(stateID: .privateState)
        ))
        let tag = event.getIntegerValueField(.eventSourceUserData)
        XCTAssertEqual(tag, SpaceHoldMonitor.syntheticEventTag)
        XCTAssertEqual(event.flags, .maskCommand)
        XCTAssertEqual(down(kVK_ANSI_V, event.flags, synthetic: tag == SpaceHoldMonitor.syntheticEventTag), .passThrough)
        XCTAssertEqual(monitor.handleTapEvent(type: .keyUp, keyCode: UInt16(kVK_ANSI_D), isRepeat: false), .swallow)
    }

    func testOnlyTheOriginalOpenHistoryAndUnchangedFieldCanResumeOnce() {
        let keys = HistoryHoverKeyMonitor()
        var sameField = true
        let field = AutoPasteEngine.ReturnedField { sameField }
        var handoff = HistoryKeyboardHandoff()
        func resume(_ current: HistoryHoverKeyMonitor?, _ focus: AutoPasteEngine.ReturnedField?,
                    active: Bool = true, available: Bool = true) -> Bool {
            handoff.resume(keys: current, field: focus, drawerActive: active, keyboardAvailable: available)
        }
        XCTAssertFalse(resume(keys, field))
        handoff.yield(keys: keys, field: field)
        XCTAssertTrue(resume(keys, field))
        XCTAssertFalse(resume(keys, field))
        handoff.yield(keys: keys, field: field)
        XCTAssertFalse(resume(HistoryHoverKeyMonitor(), field))
        handoff.yield(keys: keys, field: field)
        XCTAssertFalse(resume(keys, .init { true }))
        handoff.yield(keys: keys, field: field)
        XCTAssertFalse(resume(keys, field, active: false))
        handoff.yield(keys: keys, field: field)
        XCTAssertFalse(resume(keys, field, available: false))
        handoff.yield(keys: keys, field: field)
        sameField = false
        XCTAssertFalse(resume(keys, field))
    }
}
