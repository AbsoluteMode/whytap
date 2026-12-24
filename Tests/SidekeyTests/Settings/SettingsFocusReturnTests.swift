import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class SettingsFocusReturnTests: XCTestCase {
    private func canReturn(_ windows: [NSWindow], frontmost: Bool = true, modal: Bool = false) -> Bool {
        SettingsWindowController.shouldReturnFocus(isFrontmost: frontmost, hasModalWindow: modal, windows: windows)
    }

    func testClosingSettingsLeavesOnlyAPassiveIsland() {
        let settings = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        let island = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        defer { island.orderOut(nil) }
        island.orderFront(nil)
        settings.orderFront(nil)
        XCTAssertFalse(canReturn([settings, island]))
        settings.close()
        XCTAssertTrue(canReturn([settings, island]))
    }

    func testAnotherAppOrDialogKeepsFocus() {
        XCTAssertFalse(canReturn([], frontmost: false))
        XCTAssertFalse(canReturn([], modal: true))
    }

    func testAnotherWhytapWindowKeepsFocus() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        XCTAssertFalse(canReturn([window]))
    }

    func testAnActiveNonactivatingPanelKeepsTheKeyboard() {
        let panel = EditingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        defer { panel.orderOut(nil) }
        panel.orderFront(nil)
        panel.editing = true
        XCTAssertFalse(canReturn([panel]))
    }

    func testFloatingPanelWithoutKeyboardFocusAllowsReturn() {
        let panel = EditingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        defer { panel.orderOut(nil) }
        panel.orderFront(nil)
        XCTAssertTrue(canReturn([panel]))
    }

    private final class EditingPanel: NSPanel {
        var editing = false
        override var isKeyWindow: Bool { editing }
        override var canBecomeKey: Bool { true }
    }
}
