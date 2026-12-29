import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class ConfirmationPanelTests: XCTestCase {
    private func press(_ key: Int, in panel: NSPanel, repeating: Bool = false) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: UInt16(key)))
        XCTAssertTrue(panel.performKeyEquivalent(with: event))
    }

    func testReturnAndEscapeCancelAndTheDestructiveChoiceIsExplicit() async throws {
        for key in [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape, nil] {
            let alert = NSAlert()
            alert.messageText = "Delete this note?"
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Delete").hasDestructiveAction = true
            let panel = ConfirmationPanel(alert, symbol: "trash")
            defer { panel.close() }
            XCTAssertFalse(panel.isVisible)
            try press(kVK_Return, in: panel, repeating: true)
            XCTAssertNil(panel.response)
            if let key {
                try press(key, in: panel)
                panel.choose(1)
                XCTAssertEqual(panel.response, .alertFirstButtonReturn)
            } else {
                panel.choose(1)
                try press(kVK_Escape, in: panel)
                XCTAssertEqual(panel.response, .alertSecondButtonReturn)
            }
        }
    }

    func testDelayedAssignmentCannotBeChosenWhileDisabled() async throws {
        let alert = NSAlert()
        alert.messageText = "Assign this shortcut?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Assign").isEnabled = false
        let panel = ConfirmationPanel(alert, symbol: "keyboard")
        defer { panel.close() }
        panel.choose(1)
        XCTAssertNil(panel.response)
        panel.enableButton(at: 1)
        panel.choose(1)
        XCTAssertEqual(panel.response, .alertSecondButtonReturn)
    }

    func testTheOriginalSecureFieldIsEditableAndEscapeDoesNotRetry() async throws {
        let alert = NSAlert()
        alert.messageText = "Restore needs attention"
        let code = NSSecureTextField(frame: CGRect(x: 0, y: 0, width: 360, height: 24))
        code.placeholderString = "Recovery code"
        alert.accessoryView = code
        for title in ["Retry", "Quit", "Show Recovery Files", "Cancel Restore"] {
            alert.addButton(withTitle: title)
        }
        let panel = ConfirmationPanel(alert, symbol: "lock", cancelIndex: 1)
        defer { panel.close() }
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(70))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(code.window === panel)
        XCTAssertGreaterThanOrEqual(code.frame.height, 22)
        XCTAssertGreaterThanOrEqual(code.frame.width, 265)
        XCTAssertTrue(host.bounds.contains(code.convert(code.bounds, to: host)))
        XCTAssertTrue(panel.makeFirstResponder(code))
        let editor = try XCTUnwrap(code.currentEditor())
        editor.string = "test value"
        panel.makeFirstResponder(nil)
        XCTAssertEqual(code.stringValue, "test value")
        try press(kVK_Escape, in: panel)
        XCTAssertEqual(panel.response, .alertSecondButtonReturn)
    }

    func testLongNamesScrollWithinTheMessageLeavingTheChoicesInReach() async throws {
        let alert = NSAlert()
        alert.messageText = String(repeating: "Очень длинное название задачи. ", count: 80)
        alert.informativeText = "This can’t be undone."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        let panel = ConfirmationPanel(alert)
        defer { panel.close() }
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.frame.width, 368, accuracy: 1)
        XCTAssertLessThanOrEqual(host.frame.height, 321)
        func scroller(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.compactMap(scroller).first
        }
        let scroll = try XCTUnwrap(scroller(host))
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.documentVisibleRect.height)
        XCTAssertLessThanOrEqual(scroll.frame.height, host.frame.height - 41)
    }
}
