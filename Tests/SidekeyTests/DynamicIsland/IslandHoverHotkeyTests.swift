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

    private func feed(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: UInt16(code))!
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
