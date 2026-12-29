import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Sidekey

@MainActor
final class ConfirmationShortcutTests: XCTestCase {
    private func combo(_ key: Int, _ modifiers: Int, _ title: String) -> HotkeyTapCombo {
        .init(keyCode: UInt32(key), modifiers: UInt32(modifiers), keyTitle: title)
    }

    private var custom: ConfirmationShortcuts {
        .init(accept: combo(kVK_ANSI_J, controlKey, "о"),
              decline: combo(kVK_ANSI_J, optionKey | shiftKey, "О"),
              timed: combo(kVK_ANSI_L, cmdKey | shiftKey | controlKey, "Д"))
    }

    func testModifiedReturnAndKeypadEnterAreRecordableAndEscapeStaysReserved() async throws {
        for (code, title) in [(kVK_Return, "Return"), (kVK_ANSI_KeypadEnter, "Enter")] {
            var recorder = HotkeyShortcutRecorder()
            recorder.allowsModifiedReturn = true
            XCTAssertNil(recorder.recordKey(code: UInt32(code), modifiers: UInt32(cmdKey), down: true))
            let shortcut = recorder.recordKey(code: UInt32(code), modifiers: 0, down: false)
            let expected = combo(code, cmdKey, title)
            XCTAssertEqual(shortcut, .combo(expected))
            XCTAssertTrue(ConfirmationShortcuts.canUse(expected))
            XCTAssertFalse(ConfirmationShortcuts.canUse(combo(code, 0, title)))
        }
        for code in [kVK_Escape, kVK_CapsLock, kVK_RightOption, kVK_Function, 255] {
            XCTAssertFalse(ConfirmationShortcuts.canUse(combo(code, optionKey, "Reserved")))
        }
    }

    func testSavingReopeningSyncAndResetUseOnePhysicalMapping() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HotkeyPreferences(defaults: defaults)
        XCTAssertEqual(prefs.confirmations, .defaults)
        var draft = prefs.configuration
        draft.confirmations = custom
        XCTAssertEqual(draft.confirmations.accept.contents, [.text(HotkeyGlyph.control), .text("J")])
        try prefs.apply(draft)
        let reader = HotkeyPreferences(defaults: defaults)
        XCTAssertEqual(reader.configuration.confirmations, custom)
        let rows = HotkeyReference.hotkeyRows(for: reader.configuration)
        for name in ["Agent — allow", "Case — allow", "Adaptive Dictation — accept", "Type Helper — stop replacing"] {
            XCTAssertEqual(rows.first { $0.title == name }?.contents, custom.accept.contents, name)
        }
        XCTAssertEqual(rows.first { $0.title == "Case — allow for minutes" }?.contents, custom.timed.contents)
        XCTAssertEqual(rows.first { $0.title == "Connection — allow" }?.contents, [.text("Y")])
        draft.confirmations = .init(accept: custom.decline, decline: custom.accept, timed: custom.timed)
        try prefs.apply(draft)
        reader.reloadFromDefaults()
        XCTAssertEqual(reader.configuration.confirmations, draft.confirmations)
        prefs.resetToDefaults()
        reader.reloadFromDefaults()
        XCTAssertEqual(reader.configuration.confirmations, .defaults)
    }

    func testRejectConflictsUnsafeOrCorruptShortcutsWithoutOverwriting() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HotkeyPreferences(defaults: defaults)
        var draft = prefs.configuration
        draft.confirmations = custom
        try prefs.apply(draft)
        let saved = prefs.configuration
        for invalid in [custom.decline, combo(kVK_ANSI_W, shiftKey, "W"), combo(kVK_ANSI_J, 0, "J"),
                        combo(kVK_Escape, optionKey, "Esc"), .optionM, .optionQ] {
            draft.confirmations.accept = invalid
            XCTAssertThrowsError(try prefs.apply(draft))
            XCTAssertEqual(prefs.configuration, saved)
        }
        draft = saved
        draft.toolShortcuts[.screenshot] = .combo(custom.timed)
        XCTAssertEqual(draft.conflicts.count, 1)
        XCTAssertThrowsError(try prefs.apply(draft))
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).confirmations, custom)
        defaults.set("not-shortcuts", forKey: HotkeyPreferences.confirmationDefaultsKey)
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).confirmations, .defaults)
    }

    func testRebindOnOpenPromptWithTheSameLetterDifferentModifiersAndSpeechOnly() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HotkeyPreferences(defaults: defaults)
        let prompt = PermissionPrompt(id: "example", toolName: "Files", summary: "", inputJSON: "{}")
        let keys = AgentApprovalKeys(preferences: prefs)
        defer { keys.dismiss() }
        var answers: [Bool] = []
        keys.present(prompt) { answers.append($0) }
        var draft = prefs.configuration
        draft.confirmations = custom
        try prefs.apply(draft)
        let code = custom.accept.keyCode
        XCTAssertTrue(keys.handle(keyCode: code, flags: .control, repeating: false))
        XCTAssertTrue(answers.isEmpty)
        XCTAssertFalse(keys.handle(keyCode: HotkeyConfiguration.agentDecline.keyCode, flags: .option, repeating: false))
        try await Task.sleep(for: .milliseconds(570))
        XCTAssertTrue(keys.armed)
        XCTAssertFalse(keys.handle(keyCode: code, flags: .control, repeating: false, caseKeyActive: true))
        XCTAssertTrue(keys.handle(keyCode: code, flags: .control, repeating: true))
        XCTAssertTrue(answers.isEmpty)
        keys.spokenRequestID = prompt.id
        XCTAssertTrue(keys.handle(keyCode: code, flags: .control, repeating: false))
        XCTAssertTrue(answers.isEmpty)
        XCTAssertTrue(keys.handle(keyCode: code, flags: [.option, .shift], repeating: false))
        XCTAssertEqual(answers, [false])
        XCTAssertFalse(keys.handle(keyCode: code, flags: .control, repeating: false))
    }

    func testCaseRebindKeepsHeldReleasesEditingAndConnectionSeparate() async {
        var filter = CaseApprovalKeyFilter()
        filter.shortcuts = custom
        let j = Int64(kVK_ANSI_J)
        func press(_ combo: HotkeyTapCombo, _ mode: CaseApprovalKeyMode = .keys(timed: true),
                   _ armed: Bool = true) -> CaseApprovalKeyFilter.Decision {
            filter.decide(type: .keyDown, keyCode: Int64(combo.keyCode), flags: combo.cgEventFlags,
                          isRepeat: false, armed: armed, mode: mode)
        }
        XCTAssertFalse(press(ConfirmationShortcuts.defaults.accept).swallow)
        XCTAssertFalse(press(custom.accept, .keys(timed: true), false).swallow)
        XCTAssertFalse(press(custom.timed, .keys(timed: false)).swallow)
        XCTAssertFalse(press(custom.timed, .confirmation).swallow)
        XCTAssertFalse(press(custom.accept, .connection).swallow)
        XCTAssertEqual(press(custom.accept).key, .yes)
        filter.shortcuts = .defaults
        XCTAssertTrue(filter.decide(type: .keyUp, keyCode: j, flags: [], isRepeat: false, armed: false,
                                    mode: .connection).swallow)
        filter.shortcuts = custom
        XCTAssertEqual(press(custom.decline, .confirmation).key, .no)
        XCTAssertEqual(press(custom.timed).key, .timed)
        XCTAssertEqual(press(combo(kVK_ANSI_Y, 0, "Y"), .connection).key, .yes)
        XCTAssertNil(custom.action(keyCode: custom.accept.keyCode, flags: [.maskControl, .maskAlternate]))
    }
}
