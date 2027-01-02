import AVFoundation
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class OnboardingAccessActionTests: XCTestCase {
    private typealias Action = OnboardingAccessAction

    func testMicrophoneOffersOneActionFromLiveAuthorization() {
        let initial = Action.microphone(.notDetermined, state: .rest)
        let pending = Action.microphone(.notDetermined, state: .waiting)
        XCTAssertEqual(initial, .microphonePending)
        XCTAssertEqual(pending, .microphonePending)
        XCTAssertTrue(initial.title.contains("macOS"))
        XCTAssertEqual(pending.title, initial.title)
        // A refusal can reach the snapshot before the app becomes active again.
        for state in [OnboardingAccessState.rest, .waiting, .notOn] {
            XCTAssertEqual(Action.microphone(.denied, state: state), .openMicrophoneSettings)
            XCTAssertEqual(Action.microphone(.restricted, state: state), .restricted)
        }
        XCTAssertEqual(Action.openMicrophoneSettings.title, "Open System Settings")
        XCTAssertEqual(Action.microphone(.authorized, state: .granted), .next)
        for action in [initial, pending, .openMicrophoneSettings, .restricted, .next] {
            XCTAssertNil(action.instruction)
        }
    }

    func testKeyboardUsesOnlyTheCurrentGrant() {
        typealias Setup = PermissionsSettingsViewModel.KeyboardSetup
        let actions: [(Setup, Action)] = [(.addWhytap, .addWhytap), (.chooseAppsOnly, .overrideProtection),
                                          (.inputMonitoring, .inputMonitoring), (.restart, .restart), (.ready, .next)]
        for (setup, expected) in actions {
            let action = Action.keyboard(settingsOnly: true, setup: setup, state: .waiting, opensSettings: true)
            XCTAssertEqual(action, expected)
            XCTAssertEqual(action.instruction?.contains("Input Monitoring") ?? false, setup == .inputMonitoring)
        }
        for action in [Action.addWhytap, .overrideProtection] {
            XCTAssertTrue(action.instruction?.contains("any app") == true)
            XCTAssertTrue(action.instruction?.contains("Override System Protections") == true)
            XCTAssertFalse(action.instruction?.contains("OK") == true)
        }
        XCTAssertEqual(Action.inputMonitoring.title, "Open Input Monitoring")
        XCTAssertEqual(Action.restart.title, "Restart Whytap")
    }

    func testKeyboardHintsFitTheCompactRowWhileMacOSHandlesAllow() {
        _ = NSApplication.shared
        let hints: [(Action, String)] = [(.addWhytap, "Override System Protections"),
                                         (.overrideProtection, "Override System Protections"),
                                         (.accessibility, "Accessibility"),
                                         (.inputMonitoring, "Input Monitoring")]
        for (action, setting) in hints {
            let hint = OnboardingPermissionsStage.keyboardHint(for: action)
            XCTAssertTrue(hint.contains(setting))
            if action == .addWhytap {
                XCTAssertTrue(hint.contains("+"))
                XCTAssertTrue(hint.contains("Whytap"))
            }
            // Leave room for the figure and the trailing control in the 432 pt row.
            let label = NSHostingView(rootView: Text(hint).font(OnboardingTheme.sans(12.5))
                .fixedSize(horizontal: false, vertical: true).frame(width: 260))
            XCTAssertLessThanOrEqual(label.fittingSize.height, 32, hint)
        }
    }

    func testCallAccessExplainsTheAgentShortcutAndPastingOnBothKeyboardPanes() throws {
        for action in [Action.allowKeyboard, .accessibility, .addWhytap, .overrideProtection, .inputMonitoring] {
            let copy = try XCTUnwrap(action.instruction(for: .call))
            XCTAssertFalse(copy.contains("Drop"))
            XCTAssertTrue(copy.contains(action == .inputMonitoring ? "shortcut" : "paste answers in any app"))
            XCTAssertEqual(copy.contains("Override System Protections"),
                           action == .addWhytap || action == .overrideProtection)
            XCTAssertEqual(action.instruction(for: .dictate), action.instruction)
        }
        XCTAssertEqual(Action.restart.instruction(for: .call), Action.restart.instruction)
        XCTAssertNil(Action.next.instruction(for: .call))
    }

    func testOlderKeyboardRequestsAccessibilityThenReopensThePane() {
        XCTAssertEqual(Action.keyboard(settingsOnly: false, setup: .addWhytap, state: .rest,
                                       opensSettings: false), .allowKeyboard)
        XCTAssertEqual(Action.keyboard(settingsOnly: false, setup: .inputMonitoring, state: .waiting,
                                       opensSettings: true), .accessibility)
        XCTAssertTrue(Action.accessibility.instruction?.contains("Accessibility") == true)
        XCTAssertEqual(Action.keyboard(settingsOnly: false, setup: .ready, state: .granted,
                                       opensSettings: true), .next)
    }
}
