import AppKit
import Carbon.HIToolbox
import WhytapCaseKit
import XCTest
@testable import Sidekey

/// Event values are passed directly to the recorder. Never post a key,
/// install a monitor, change focus or use production defaults.
@MainActor
final class IslandHoverHotkeyTests: XCTestCase {
    private var preferences: HotkeyPreferences!
    private var layout: HoverLayoutStore!
    private var bridge: IslandHoverHitBridge!
    private var defaults: UserDefaults!
    private var focusRequests: [Bool] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        let suite = "hover-hotkeys-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { [defaults] in defaults?.removePersistentDomain(forName: suite) }
        preferences = HotkeyPreferences(defaults: defaults)
        layout = HoverLayoutStore(defaults: defaults)
        layout.replaceEditableSlots(with: [.notes, .screenshot])
        bridge = IslandHoverHitBridge()
        bridge.layoutStore = layout
        bridge.hotkeys = preferences
        bridge.setEnabled(true)
        bridge.monitorsHotkeyEvents = false
        bridge.requestHotkeyFocus = { [unowned self] wantsFocus in
            self.focusRequests.append(wantsFocus)
            return wantsFocus
        }
    }

    override func tearDown() async throws {
        bridge.setEnabled(false)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertFalse(AppState.shared.hotkeyRecordingActive)
    }

    private func start() throws -> IslandHoverHotkeyEditor {
        let items = IslandHoverToolMenu.items(for: .init(surface: .tile, tool: .screenshot), slots: layout.slots)
        XCTAssertEqual(items.map(\.title), ["Set Hotkey", "Remove from Hover"])
        bridge.toolMenuWillOpen()
        IslandHoverToolMenu.menu(for: items, bridge: bridge).performActionForItem(at: 0)
        XCTAssertNil(bridge.hotkeyEditor, "The menu still owns the keys")
        bridge.toolMenuDidClose()
        return try XCTUnwrap(bridge.hotkeyEditor)
    }

    private func feed(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags = [],
                      repeating: Bool = false) {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: repeating, keyCode: UInt16(code))!
        XCTAssertNotNil(bridge.hotkeyEditor)
        XCTAssertNil(bridge.hotkeyEditor?.handle(event), "The recorder consumes every key")
    }

    private func option(_ code: Int) {
        feed(.flagsChanged, kVK_Option, .option)
        feed(.keyDown, code, .option)
        feed(.keyUp, code, .option)
        XCTAssertFalse(bridge.hotkeyEditor?.canConfirm ?? true)
        feed(.flagsChanged, kVK_Option)
    }

    func testReleasePreviewsOnlyCheckmarkSavesAndMCPAndSettingsSeeTheSameValue() throws {
        let editor = try start()
        let settings = ToolboxHotkeyController(tool: .screenshot, preferences: preferences)
        let mcp = AppControlToolbox(layout: { self.layout }, hotkeys: { self.preferences })
        bridge.notePointer(inside: false)
        bridge.notePointer(inside: true)
        bridge.notePointer(inside: false)
        XCTAssertTrue(bridge.holdsDrawer)
        option(kVK_ANSI_D)
        XCTAssertTrue(editor.canConfirm)
        XCTAssertNil(settings.shortcut)
        feed(.keyDown, kVK_Return)
        XCTAssertNil(settings.shortcut, "Return alone does not save")
        editor.perform(.confirm)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertEqual(focusRequests, [true, false])
        XCTAssertEqual(settings.shortcut, .combo(.optionD))
        let help = HelpWindowContent.hotkeyRows(for: preferences.configuration)
        XCTAssertEqual(help.first { $0.title == "Tool — Shot" }?.contents, HotkeyTapCombo.optionD.contents)
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).toolShortcuts[.screenshot], .combo(.optionD))
        let rows = try XCTUnwrap(mcp.handle("hotkeys_get", [:]).data.object?["hotkeys"]?.array)
        XCTAssertEqual(rows.first { $0.object?["id"] == .string("tool.screenshot") }?.object?["keys"], .string("option+d"))
        let change = try start()
        option(kVK_ANSI_S)
        XCTAssertEqual(settings.shortcut, .combo(.optionD))
        change.perform(.confirm)
        XCTAssertEqual(settings.shortcut, AppControlHotkeys.shortcut(from: "option+s"))
        XCTAssertTrue(mcp.handle("hotkey_set", ["hotkey": .string("tool.screenshot"), "keys": .string("option+f"),
                                                "expected": .string("option+s")]).ok)
        XCTAssertEqual(settings.shortcut, AppControlHotkeys.shortcut(from: "option+f"))
    }

    func testEdgeCanBindAnUnpinnedToolAndReleasesTheRecorderOnNavigation() throws {
        let before = layout.slots
        XCTAssertFalse(bridge.editHotkey(for: .clipboard, in: .edgeShortcuts))
        bridge.setSurface(.edgeShortcuts)
        XCTAssertTrue(bridge.editHotkey(for: .clipboard, in: .edgeShortcuts))
        let editor = try XCTUnwrap(bridge.hotkeyEditor)
        option(kVK_ANSI_M)
        XCTAssertFalse(editor.canConfirm)
        XCTAssertNotNil(editor.warning)
        option(kVK_ANSI_D)
        XCTAssertTrue(editor.canConfirm)
        XCTAssertNil(preferences.toolShortcuts[.clipboard])
        editor.perform(.confirm)
        XCTAssertEqual(preferences.configuration.edgeBindings()[.clipboard], .combo(.optionD))
        XCTAssertNil(preferences.configuration.edgeBindings(unavailable: [.clipboard])[.clipboard])
        XCTAssertEqual(preferences.configuration.edgeBindings()[.meetingRecord], .combo(.optionM))
        XCTAssertEqual(layout.slots, before)
        XCTAssertTrue(bridge.editHotkey(for: .notes, in: .edgeShortcuts))
        option(kVK_ANSI_S)
        bridge.setSurface(.navigation)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertNil(preferences.toolShortcuts[.notes])
        XCTAssertEqual(focusRequests, [true, false, true, false])
    }

    private func startEdge() throws -> IslandHoverHotkeyEditor {
        bridge.setSurface(.edgeShortcuts)
        XCTAssertTrue(bridge.editHotkey(for: .dropMode, in: .edgeShortcuts))
        return try XCTUnwrap(bridge.hotkeyEditor)
    }

    func testEdgeReturnAndKeypadEnterConfirmOnceAfterRelease() throws {
        for (index, code) in [kVK_Return, kVK_ANSI_KeypadEnter].enumerated() {
            let editor = try startEdge()
            option(index == 0 ? kVK_ANSI_D : kVK_ANSI_F)
            let draft = try XCTUnwrap(editor.draft)
            XCTAssertNotEqual(preferences.toolShortcuts[.dropMode], draft)
            let flags: NSEvent.ModifierFlags = index == 0 ? [] : .numericPad
            feed(.keyDown, code, flags)
            for _ in 0..<3 { feed(.keyDown, code, flags, repeating: true) }
            XCTAssertTrue(bridge.hotkeyEditor === editor)
            XCTAssertNotEqual(preferences.toolShortcuts[.dropMode], draft)
            feed(.keyUp, code, flags)
            XCTAssertNil(bridge.hotkeyEditor)
            XCTAssertTrue(bridge.edgePickerOwnsFocus)
            XCTAssertFalse(HotkeyRecordingCapture.isActive)
            XCTAssertEqual(HotkeyPreferences(defaults: defaults).configuration.edgeBindings()[.dropMode], draft)
            editor.perform(.confirm)
            XCTAssertEqual(focusRequests.count, (index + 1) * 2)
        }
        XCTAssertEqual(focusRequests, [true, false, true, false])
    }

    func testEdgeEnterIgnoresEmptyUnreleasedModifiedAndRepeatedInput() throws {
        let editor = try startEdge()
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_Return)
        feed(.flagsChanged, kVK_Option, .option)
        feed(.keyDown, kVK_ANSI_D, .option)
        feed(.flagsChanged, kVK_Option)
        feed(.keyDown, kVK_ANSI_KeypadEnter, .numericPad)
        XCTAssertNil(editor.draft)
        feed(.keyUp, kVK_ANSI_KeypadEnter, .numericPad)
        feed(.keyUp, kVK_ANSI_D)
        XCTAssertTrue(editor.canConfirm)
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
            for flags: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
                feed(.keyDown, code, flags)
                feed(.keyUp, code, flags)
            }
            feed(.keyDown, code, repeating: true)
            feed(.keyUp, code)
        }
        XCTAssertNil(preferences.toolShortcuts[.dropMode])
        XCTAssertEqual(editor.draft, .combo(.optionD))
        feed(.keyDown, kVK_Escape)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertNil(preferences.toolShortcuts[.dropMode])
    }

    func testEdgeEnterNeedsItsMatchingReleaseAndAnUninterruptedPress() throws {
        let editor = try startEdge()
        option(kVK_ANSI_D)
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_ANSI_KeypadEnter)
        XCTAssertTrue(bridge.hotkeyEditor === editor)
        feed(.keyDown, kVK_Tab)
        feed(.keyUp, kVK_Tab)
        feed(.keyUp, kVK_Return)
        XCTAssertEqual(editor.focused, .confirm)
        XCTAssertNil(preferences.toolShortcuts[.dropMode])
        feed(.keyDown, kVK_ANSI_KeypadEnter)
        feed(.keyUp, kVK_ANSI_KeypadEnter)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertEqual(preferences.toolShortcuts[.dropMode], .combo(.optionD))
    }

    func testEdgeEnterRespectsTabFocusAndSpaceStillActivatesTheButton() throws {
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
            let editor = try startEdge()
            option(kVK_ANSI_D)
            feed(.keyDown, kVK_Tab)
            feed(.keyUp, kVK_Tab)
            XCTAssertEqual(editor.focused, .confirm)
            feed(.keyDown, kVK_Tab)
            feed(.keyUp, kVK_Tab)
            XCTAssertEqual(editor.focused, .cancel)
            feed(.keyDown, code, repeating: true)
            feed(.keyDown, code)
            feed(.keyUp, code)
            XCTAssertNil(bridge.hotkeyEditor)
            XCTAssertNil(preferences.toolShortcuts[.dropMode])
        }
        _ = try startEdge()
        option(kVK_ANSI_D)
        feed(.keyDown, kVK_Tab)
        feed(.keyDown, kVK_Space)
        XCTAssertEqual(preferences.toolShortcuts[.dropMode], .combo(.optionD))
    }

    func testEdgeEnterRechecksConflictsAndConcurrentChanges() throws {
        let editor = try startEdge()
        option(kVK_ANSI_M)
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_Return)
        XCTAssertNotNil(editor.warning)
        XCTAssertNil(preferences.toolShortcuts[.dropMode])
        option(kVK_ANSI_D)
        feed(.keyDown, kVK_ANSI_KeypadEnter)
        preferences.assignToolShortcut(.combo(.optionD), to: .notes)
        feed(.keyUp, kVK_ANSI_KeypadEnter)
        XCTAssertNotNil(editor.warning)
        XCTAssertNil(preferences.toolShortcuts[.dropMode])
        option(kVK_ANSI_F)
        preferences.assignToolShortcut(.combo(.optionSpace), to: .dropMode)
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_Return)
        XCTAssertTrue(editor.warning?.contains("elsewhere") == true)
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_Return)
        XCTAssertEqual(preferences.toolShortcuts[.dropMode], .combo(.optionSpace))
        option(kVK_ANSI_F)
        feed(.keyDown, kVK_Return)
        feed(.keyUp, kVK_Return)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertEqual(preferences.toolShortcuts[.dropMode], AppControlHotkeys.shortcut(from: "option+f"))
        XCTAssertEqual(preferences.toolShortcuts[.notes], .combo(.optionD))
    }

    func testRegisteredShortcutIsCapturedInsteadOfFiringAndCanBeRetried() throws {
        let editor = try start()
        var fired = 0
        let carbon = CarbonHotkeyMonitor(
            keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey), hotKeyIDValue: 123,
            onHotkey: { fired += 1 }, onHotkeyReleased: { fired += 1 },
            registerHotKey: { _, _, _, _, _, _ in XCTFail(); return -1 },
            unregisterHotKey: { _ in XCTFail(); return -1 },
            installHandler: { _, _, _, _, _, _ in XCTFail(); return -1 },
            removeHandler: { _ in XCTFail(); return -1 }, dispatchOnMain: { $0() })
        feed(.flagsChanged, kVK_Option, .option)
        carbon.handleHotKeyEvent()
        XCTAssertEqual(editor.keys, HotkeyTapCombo.optionM.contents)
        XCTAssertNil(editor.draft)
        carbon.handleHotKeyReleaseEvent()
        XCTAssertNil(editor.draft)
        feed(.flagsChanged, kVK_Option)
        XCTAssertEqual(fired, 0)
        XCTAssertTrue(editor.warning?.contains("Meeting record") == true)
        XCTAssertFalse(editor.canConfirm)
        editor.perform(.confirm)
        XCTAssertNil(preferences.toolShortcuts[.screenshot])
        feed(.keyDown, kVK_Space)
        feed(.keyUp, kVK_Space)
        XCTAssertTrue(editor.warning?.contains("Drop") == true)
        option(kVK_ANSI_D)
        XCTAssertTrue(editor.canConfirm)
        feed(.keyDown, kVK_Tab)
        XCTAssertEqual(editor.focused, .confirm)
        feed(.keyDown, kVK_Return)
        XCTAssertEqual(preferences.toolShortcuts[.screenshot], .combo(.optionD))
        carbon.handleHotKeyEvent()
        carbon.handleHotKeyReleaseEvent()
        XCTAssertEqual(fired, 2, "Normal dispatch resumes")
    }

    func testMoreBindingSurvivesPinAndUnpinAndNeverFiresDuringRecording() throws {
        bridge.setMoreToolsExpanded(true)
        let settings = ToolboxHotkeyController(tool: .quit, preferences: preferences)
        let mcp = AppControlToolbox(layout: { self.layout }, hotkeys: { self.preferences })
        let initial = layout.slots
        XCTAssertTrue(bridge.editHotkey(for: .quit, in: .moreTools))
        option(kVK_ANSI_D)
        XCTAssertNil(settings.shortcut)
        bridge.hotkeyEditor?.perform(.confirm)
        XCTAssertEqual(layout.slots, initial)
        XCTAssertEqual(settings.shortcut, .combo(.optionD))
        let rows = try XCTUnwrap(mcp.handle("hotkeys_get", [:]).data.object?["hotkeys"]?.array)
        XCTAssertEqual(rows.first { $0.object?["id"] == .string("tool.quit") }?.object?["keys"], .string("option+d"))

        func resolved() throws -> ToolHotkeyBinding {
            let saved = HotkeyPreferences(defaults: defaults).toolShortcuts
            return try XCTUnwrap(ToolHotkeyBinding.resolve(saved).first { $0.tool == .quit })
        }
        let binding = try resolved()
        guard case .combo(let combo) = binding.shortcut else { return XCTFail("Expected a key combination") }
        var actions = IslandActions.noOp
        var quitCalls = 0
        actions.quitApplication = { quitCalls += 1 }
        let monitor = CarbonHotkeyMonitor(
            keyCode: combo.keyCode, modifiers: combo.modifiers, hotKeyIDValue: binding.hotKeyID,
            onHotkey: { HoverSlotRouter.effect(for: binding.tool).invoke(on: actions) },
            onHotkeyReleased: {},
            registerHotKey: { _, _, _, _, _, _ in XCTFail(); return -1 },
            unregisterHotKey: { _ in XCTFail(); return -1 },
            installHandler: { _, _, _, _, _, _ in XCTFail(); return -1 },
            removeHandler: { _ in XCTFail(); return -1 }, dispatchOnMain: { $0() })
        func fire() {
            monitor.handleHotKeyEvent()
            monitor.handleHotKeyReleaseEvent()
        }
        fire()
        XCTAssertEqual(quitCalls, 1)
        XCTAssertTrue(bridge.pin(.quit))
        XCTAssertEqual(try resolved(), binding)
        XCTAssertFalse(bridge.editHotkey(for: .quit, in: .moreTools))
        fire()
        XCTAssertEqual(quitCalls, 2)
        XCTAssertTrue(bridge.editHotkey(for: .quit))
        option(kVK_ANSI_S)
        feed(.keyDown, kVK_Escape)
        XCTAssertTrue(bridge.unpin(.quit))
        XCTAssertEqual(try resolved(), binding)
        XCTAssertEqual(layout.slots, initial)
        fire()
        XCTAssertEqual(quitCalls, 3)

        XCTAssertTrue(bridge.editHotkey(for: .filler, in: .moreTools))
        feed(.flagsChanged, kVK_Option, .option)
        fire()
        feed(.flagsChanged, kVK_Option)
        XCTAssertEqual(quitCalls, 3)
        XCTAssertTrue(bridge.hotkeyEditor?.warning?.contains("Quit") == true)
        bridge.hotkeyEditor?.perform(.confirm)
        XCTAssertNil(preferences.toolShortcuts[.filler])
        XCTAssertEqual(try resolved(), binding)
        feed(.keyDown, kVK_Escape)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertTrue(bridge.editHotkey(for: .quit, in: .moreTools))
        option(kVK_ANSI_S)
        feed(.keyDown, kVK_Tab)
        feed(.keyDown, kVK_Return)
        XCTAssertEqual(try resolved().shortcut, AppControlHotkeys.shortcut(from: "option+s"))
        XCTAssertEqual(settings.shortcut, try resolved().shortcut)
        XCTAssertEqual(layout.slots, initial)
    }

    func testMoreMenuAndEditorCannotOutliveTheirCellOrOverwriteAnotherEdit() throws {
        bridge.setMoreToolsExpanded(true)
        bridge.toolMenuWillOpen()
        XCTAssertTrue(bridge.editHotkey(for: .quit, in: .moreTools))
        XCTAssertTrue(layout.pin(.quit))
        bridge.toolMenuDidClose()
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertTrue(layout.unpin(.quit))
        XCTAssertTrue(bridge.editHotkey(for: .quit, in: .moreTools))
        option(kVK_ANSI_D)
        preferences.assignToolShortcut(.combo(.optionSpace), to: .quit)
        bridge.hotkeyEditor?.perform(.confirm)
        XCTAssertTrue(bridge.hotkeyEditor?.warning?.contains("elsewhere") == true)
        option(kVK_ANSI_S)
        bridge.setMoreToolsExpanded(false)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertFalse(bridge.editHotkey(for: .quit, in: .moreTools))
        XCTAssertEqual(preferences.toolShortcuts[.quit], .combo(.optionSpace))
        XCTAssertEqual(focusRequests, [true, false])
    }

    func testMoreRejectsUnavailableToolsAndFailedFocusWithoutCapturing() {
        let saved = CalendarAvailability.testOverride
        CalendarAvailability.testOverride = false
        defer { CalendarAvailability.testOverride = saved }
        bridge.setMoreToolsExpanded(true)
        let items = IslandHoverToolMenu.items(for: .init(pin: .calendar), slots: layout.slots)
        XCTAssertEqual(items.map(\.isEnabled), [false, true])
        XCTAssertFalse(bridge.editHotkey(for: .calendar, in: .moreTools))
        XCTAssertTrue(focusRequests.isEmpty)
        bridge.requestHotkeyFocus = { _ in false }
        XCTAssertFalse(bridge.editHotkey(for: .quit, in: .moreTools))
        XCTAssertTrue(bridge.hotkeyNotice?.contains("Bind Hotkey") == true)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
    }

    func testEveryCancellationDropsTheDraftAndReleasesFocus() throws {
        preferences.assignToolShortcut(.combo(.optionD), to: .screenshot)
        for end in 0...4 {
            bridge.setEnabled(true)
            bridge.setSurface(.tile)
            let editor = try start()
            option(kVK_ANSI_S)
            switch end {
            case 0: feed(.keyDown, kVK_Escape)
            case 1: editor.perform(.cancel)
            case 2: bridge.dismissAfterEdit()
            case 3: bridge.setSurface(.result)
            default: bridge.setEnabled(false)
            }
            XCTAssertNil(bridge.hotkeyEditor)
            XCTAssertFalse(HotkeyRecordingCapture.isActive)
            XCTAssertFalse(editor.canConfirm)
            XCTAssertEqual(preferences.toolShortcuts[.screenshot], .combo(.optionD))
        }
        XCTAssertEqual(focusRequests, Array(repeating: [true, false], count: 5).flatMap { $0 })
    }

    func testDraftRefreshPreservesOtherEditsAndReducedMotionDisablesTheTransition() {
        let old = preferences.configuration
        var draft = old
        draft.toolShortcuts[.notes] = .combo(.optionD)
        let updated = old.settingToolShortcut(.combo(.optionSpace), for: .screenshot)
        let refreshed = HotkeysSettingsView.reconciledDraft(draft, old: old, new: updated)
        XCTAssertEqual(refreshed.toolShortcuts[.notes], .combo(.optionD))
        XCTAssertEqual(refreshed.toolShortcuts[.screenshot], .combo(.optionSpace))
        XCTAssertNil(IslandHoverHotkeyCell.transitionAnimation(reduceMotion: true))
        XCTAssertNotNil(IslandHoverHotkeyCell.transitionAnimation(reduceMotion: false))
    }

    func testNoFocusNoCaptureAndNoStaleSave() throws {
        let focus = bridge.requestHotkeyFocus
        bridge.requestHotkeyFocus = { _ in false }
        XCTAssertFalse(bridge.editHotkey(for: .screenshot))
        XCTAssertNotNil(bridge.hotkeyNotice)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        bridge.requestHotkeyFocus = focus
        let editor = try start()
        option(kVK_ANSI_D)
        preferences.assignToolShortcut(.combo(.optionD), to: .notes)
        editor.perform(.confirm)
        XCTAssertFalse(editor.canConfirm)
        XCTAssertNil(preferences.toolShortcuts[.screenshot])
        option(kVK_ANSI_S)
        preferences.assignToolShortcut(.combo(.optionSpace), to: .screenshot)
        editor.perform(.confirm)
        XCTAssertTrue(editor.warning?.contains("elsewhere") == true)
        XCTAssertEqual(preferences.toolShortcuts[.screenshot], .combo(.optionSpace))
        option(kVK_ANSI_S)
        feed(.flagsChanged, kVK_Shift, .shift)
        XCTAssertFalse(editor.canConfirm)
        feed(.flagsChanged, kVK_Shift)
        XCTAssertFalse(editor.canConfirm)
        XCTAssertNotNil(editor.warning)
    }
}
