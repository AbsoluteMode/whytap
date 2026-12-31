import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class FeatureEdgeAccessTests: XCTestCase {
    func testTurningOffLearningKeepsAcceptedReplacementsUntilRemoved() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let environment = fixture.environment
        let rule = DropReplacement(heard: "why tap", wanted: "Whytap")
        XCTAssertEqual(environment.replacements.add(rule), .added)
        let view = VStack(spacing: 12) {
            AdaptiveWordsSettings(environment: environment)
            SavedReplacements(store: environment.replacements)
        }
        .frame(width: 640, height: 168, alignment: .top)
        let panel = try IsolatedSettingsPanel(view)
        defer { panel.close() }

        XCTAssertTrue(environment.adaptive.isEnabled)
        try panel.click(x: 610, fromTop: 34)
        XCTAssertFalse(environment.adaptive.isEnabled)
        XCTAssertEqual(environment.replacements.replacements(), [rule])
        try panel.capture("saved-replacements")
        try panel.click(x: 592, fromTop: 132)
        XCTAssertEqual(environment.replacements.replacements(), [])
        XCTAssertFalse(environment.adaptive.isEnabled)
    }

    func testConfirmationRowsRecordAndSaveTogetherAndRejectTheSameChord() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = HotkeyPreferences(defaults: defaults)
        let size = NSSize(width: 675, height: 685)
        let view = HotkeysSettingsView(preferences: preferences).frame(width: size.width, height: size.height)
        let panel = try IsolatedSettingsPanel(view, size: size)
        defer { panel.close() }
        func record(row: CGFloat, code: Int) throws {
            try panel.click(x: 618, fromTop: row)
            XCTAssertTrue(HotkeyRecordingCapture.isActive)
            for down in [true, false] {
                XCTAssertTrue(HotkeyRecordingCapture.redirect(code: UInt32(code), modifiers: UInt32(controlKey), down: down))
            }
            let release = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: UInt16(kVK_Control)))
            NSApp.sendEvent(release)
            panel.settle()
        }
        try record(row: 382, code: kVK_ANSI_J)
        try record(row: 434, code: kVK_ANSI_J)
        try panel.click(x: 620, fromTop: 658)
        XCTAssertEqual(preferences.confirmations, .defaults, "Conflicting keys must disable Save")
        try record(row: 434, code: kVK_ANSI_K)
        try record(row: 485, code: kVK_ANSI_L)
        XCTAssertEqual(preferences.confirmations, .defaults)
        try panel.click(x: 620, fromTop: 658)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        let saved = HotkeyPreferences(defaults: defaults).confirmations
        XCTAssertEqual(saved.accept.keyCode, UInt32(kVK_ANSI_J))
        XCTAssertEqual(saved.decline.keyCode, UInt32(kVK_ANSI_K))
        XCTAssertEqual(saved.timed.keyCode, UInt32(kVK_ANSI_L))
        XCTAssertEqual(saved, preferences.confirmations)
        XCTAssertTrue(ConfirmationAction.allCases.allSatisfy { saved[$0].modifiers == UInt32(controlKey) })
        try panel.click(x: 83, fromTop: 658)
        try panel.click(x: 620, fromTop: 658)
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).confirmations, .defaults)
    }

    /// Real SwiftUI hit zones, an isolated layout and a local Carbon callback.
    /// No synthetic event is posted to the system or the running app.
    func testCheckboxAndRecorderAreIndependentAndSaveBackToEdge() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let selection = SettingsWindowSelection()
        selection.visit(.feature(.history))
        let store = fixture.hoverStore
        let keys = fixture.hotkeys
        let context = FeatureScreenContext(snapshot: fixture.snapshot, selection: selection, models: fixture.models,
                                           permissions: fixture.permissions, environment: fixture.environment)
        let tool = HoverTool.clipboard
        if store.edgeTools.contains(tool) { store.toggleEdgeTool(tool) }
        _ = keys.assignToolShortcut(nil, to: tool)
        let remaining = store.edgeTools
        let row = FeatureEdgeAccess(.feature(.history), context: context)
            .frame(width: 640, height: 168, alignment: .top)
        let panel = try IsolatedSettingsPanel(row.disabled(false))
        defer { panel.close() }
        try panel.click(x: 24)
        XCTAssertEqual(store.edgeTools, remaining + [tool])
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        try panel.click(x: 611)
        XCTAssertTrue(HotkeyRecordingCapture.isActive)
        let option = CarbonHotkeyMonitor.optionModifier
        for down in [true, false] {
            XCTAssertTrue(HotkeyRecordingCapture.redirect(code: 0x26, modifiers: option, down: down))
        }
        let released = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
        NSApp.sendEvent(released)
        panel.settle()
        XCTAssertNil(keys.toolShortcuts[tool], "The recording is still a draft")
        try panel.capture("shortcut-draft")
        let shortcut = HotkeyShortcut.combo(.init(keyCode: 0x26, modifiers: option, keyTitle: "J"))
        try panel.click(x: 595, fromTop: 60)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertEqual(keys.configuration.edgeBindings()[tool], shortcut)
        XCTAssertEqual(store.edgeTools, remaining + [tool])
        try panel.click(x: 220)
        XCTAssertEqual(store.edgeTools, remaining)
        XCTAssertEqual(keys.configuration.edgeBindings()[tool], shortcut)
        store.toggleEdgeTool(tool)
        panel.settle()
        try panel.click(x: 24)
        XCTAssertEqual(store.edgeTools, remaining, "The row must track an external change from the Edge picker")
        try panel.click(x: 610)
        XCTAssertTrue(HotkeyRecordingCapture.isActive)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel.window)
        panel.settle()
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertEqual(keys.toolShortcuts[tool], shortcut)
        panel.host.rootView = row.disabled(true)
        panel.settle()
        try panel.click(x: 24)
        try panel.click(x: 611)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertEqual(store.edgeTools, remaining)
    }
}

@MainActor
private final class IsolatedSettingsPanel<Content: View> {
    let host: NSHostingView<Content>
    let window: NSWindow

    init(_ content: Content, size: NSSize = NSSize(width: 640, height: 168)) throws {
        host = NSHostingView(rootView: content)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                          styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else {
            close()
            throw PanelError.windowUnavailable
        }
        settle()
    }

    func close() {
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) })
        window.contentView = nil
        window.close()
    }

    func settle() {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.09))
    }

    func click(x: CGFloat, fromTop: CGFloat = 23) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: host.bounds.height - fromTop), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            settle()
        }
    }

    func capture(_ name: String) throws {
        guard let dir = FeaturesFixture.renderDirectory else { return }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: dir.appendingPathComponent("\(name).png"))
    }

    private enum PanelError: Error { case windowUnavailable }
}
