import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The eye ("Hide Hover") hides the drawer appearing under the
/// mouse, not panels the user explicitly asks for: Settings -> Features
/// Open/Edit, a tool's hotkey (Option N), a whytap link or a brightness key.
/// WHY: .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md
/// WHY: .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md
@MainActor
final class IslandEyeExplicitPanelTests: XCTestCase {
    private typealias Gate = IslandView

    func testTheGate() {
        func shown(eye: Bool, explicit: Bool = false, programmatic: Bool = false, pointer: Bool = false,
                   policy: Bool = true) -> Bool {
            Gate.hoverDrawerShown(eyeHidesHover: eye, explicitlyOpened: explicit, programmaticExpansion: programmatic,
                                  pointerOrFocusHolds: pointer, policyAllows: policy)
        }
        XCTAssertFalse(shown(eye: true, pointer: true), "Eye on: plain mouse hover shows nothing")
        XCTAssertFalse(shown(eye: true, programmatic: true), "Eye on: expansion nobody asked for shows nothing")
        XCTAssertTrue(shown(eye: true, explicit: true, programmatic: true), "Eye on: an explicit request opens it")
        XCTAssertTrue(shown(eye: true, explicit: true, pointer: true), "The pointer keeps an explicitly opened drawer")
        XCTAssertFalse(shown(eye: true, explicit: true), "Nothing holds it any more: it closes")
        XCTAssertFalse(shown(eye: true, explicit: true, programmatic: true, policy: false), "Meeting suggestion / agent still win")
        XCTAssertTrue(shown(eye: false, pointer: true), "Eye off: hover as before")
        XCTAssertTrue(shown(eye: false, programmatic: true), "Eye off: Option N as before")
    }

    private var suite = ""
    private var window: NSWindow!
    private var hosting: NSHostingView<AnyView>!
    private var state: AppState!
    private var bridge: IslandHoverHitBridge!
    private var prefs: DisplayPreferences!
    private var expansions: [Bool] = []
    private var keyboardFocus: [Bool] = []

    override func setUp() async throws {
        suite = "IslandEyeExplicitPanelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        prefs = DisplayPreferences(defaults: defaults)
        prefs.hideIslandHoverWidgets = true
        state = AppState()
        bridge = IslandHoverHitBridge()
        bridge.dragEffects = .silent
        let store = HoverLayoutStore(defaults: defaults)
        let size = CGSize(width: 700, height: 520)
        var actions = IslandActions.noOp
        actions.currentDropMode = { .smart }
        let view = IslandView(appState: state, onHoverChange: { [unowned self] in expansions.append($0) },
                              onKeyboardFocusRequest: { [unowned self] in keyboardFocus.append($0) },
                              hoverHitBridge: bridge, actions: actions, displayPreferences: prefs, hoverLayout: store)
            .frame(width: size.width, height: size.height, alignment: .top)
        hosting = NSHostingView(rootView: AnyView(view))
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        settle(0.5)
    }

    override func tearDown() async throws {
        window.contentView = nil
        window.close()
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func settle(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            hosting.layoutSubtreeIfNeeded()
        }
    }

    private func request(_ panel: HoverInlinePanel, token: Int, glance: Bool = false, hotkey: Bool = false) {
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(
            panel: panel, token: token, isGlance: glance, togglesIfOpen: hotkey
        )
    }

    func testHistoryHotkeyClosesAndReopensWithoutChangingTheEye() {
        for hidden in [true, false] {
            prefs.hideIslandHoverWidgets = hidden
            settle(0.1)
            for token in 1...4 {
                request(.history, token: token, hotkey: true)
                settle(0.3)
                let open = token % 2 == 1
                XCTAssertEqual(expansions.last, open)
                XCTAssertEqual(keyboardFocus.last, open)
                XCTAssertEqual(bridge.dispatchEnabled, open)
                XCTAssertEqual(prefs.hideIslandHoverWidgets, hidden)
                if !open { XCTAssertFalse(state.programmaticHoverExpansion) }
            }
        }
    }

    func testDifferentToolSwitchesAndOnlyTheActiveToolShortcutDismisses() {
        request(.history, token: 1, hotkey: true)
        settle(0.3)
        request(.brightness, token: 2, hotkey: true)
        settle(0.3)
        XCTAssertNotNil(bridge.targetFrame(.init(display: .hold), in: window))
        request(.brightness, token: 3) // Settings or a link.
        settle(0.3)
        XCTAssertTrue(bridge.dispatchEnabled)
        request(.brightness, token: 4, hotkey: true)
        settle(0.3)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertEqual(keyboardFocus.last, false)
    }

    func testBrightnessGlanceBecomesInteractiveBeforeTheShortcutClosesIt() {
        request(.brightness, token: 1, glance: true)
        settle(0.3)
        XCTAssertNotEqual(keyboardFocus.last, true)
        request(.brightness, token: 2, hotkey: true)
        settle(0.3)
        XCTAssertEqual(keyboardFocus.last, true)
        XCTAssertTrue(bridge.dispatchEnabled)
        request(.brightness, token: 3, hotkey: true)
        settle(0.3)
        XCTAssertFalse(bridge.dispatchEnabled)
    }

    func testRepeatShortcutRespectsScreenshotPreparation() {
        request(.history, token: 1)
        settle(0.3)
        state.screenshotPreparing = true
        request(.history, token: 2, hotkey: true)
        settle(0.3)
        XCTAssertTrue(bridge.dispatchEnabled)
        state.screenshotPreparing = false
        request(.history, token: 3, hotkey: true)
        settle(0.3)
        XCTAssertFalse(bridge.dispatchEnabled)
    }

    func testEveryExplicitRequestOpensItsPanelWithTheEyeOnAndClosesNormally() throws {
        // Case is left out: opening it starts its own system interaction
        // (unlock), which no offscreen test should touch; it uses the same
        // request path.
        let panels: [HoverInlinePanel] = [.history, .vocabularyEditor, .fillerEditor, .tasks,
                                          .brightness, .notifications, .monitor,
                                          .inputLanguagePicker, .outputLanguagePicker]
        for (index, panel) in panels.enumerated() {
            expansions.removeAll()
            request(panel, token: index + 1)
            settle(0.4)
            XCTAssertEqual(expansions.last, true, "\(panel) opens with the eye on")
            XCTAssertTrue(bridge.dispatchEnabled, "\(panel) takes clicks")
            XCTAssertNotNil(bridge.drawerFrame(in: window), "\(panel) is on screen")
            XCTAssertTrue(prefs.hideIslandHoverWidgets, "the eye is unchanged")
            // Closing as it normally does: Escape or a click outside reach
            // the island's dismissal (`dismissHoverMenu`).
            bridge.dismissals.send()
            settle(0.4)
            XCTAssertEqual(expansions.last, false, "\(panel) closes")
            XCTAssertFalse(bridge.dispatchEnabled)
        }
    }

    /// The owner's report: with the eye on, Brightness did nothing. Its hotkey
    /// (or Settings -> Features -> Display -> Open Display, or a whytap link)
    /// opens the strip with its controls live and the keyboard on the slider.
    func testTheBrightnessHotkeyOpensALiveStripWithTheEyeOnAndClosesNormally() throws {
        request(.brightness, token: 50)
        settle(0.4)
        XCTAssertEqual(expansions.last, true, "the strip opens with the eye on")
        XCTAssertTrue(bridge.dispatchEnabled, "the strip takes clicks")
        let drawer = try XCTUnwrap(bridge.drawerFrame(in: window), "the strip is on screen")
        let hold = try XCTUnwrap(bridge.targetFrame(.init(display: .hold), in: window),
                                 "the strip's own controls are hit targets")
        XCTAssertTrue(drawer.intersects(hold), "its controls are inside the open drawer")
        XCTAssertEqual(keyboardFocus.last, true, "the keyboard reaches the slider")
        // Past the 4 s programmatic window it stays: the strip holds the menu.
        settle(4.5)
        XCTAssertEqual(expansions.last, true, "an opened strip does not close under the user")
        XCTAssertTrue(prefs.hideIslandHoverWidgets, "the eye is unchanged")
        bridge.dismissals.send()
        settle(0.4)
        XCTAssertEqual(expansions.last, false, "Escape or an outside click closes it")
        XCTAssertEqual(keyboardFocus.last, false, "the keyboard goes back to the user's app")
        XCTAssertFalse(bridge.dispatchEnabled)
    }

    /// A brightness key is an explicit request too: its strip shows as a
    /// glance with the eye on, without keyboard focus, and closes on its own.
    func testABrightnessKeyGlanceShowsWithTheEyeOnAndExpires() throws {
        request(.brightness, token: 100, glance: true)
        settle(0.4)
        XCTAssertEqual(expansions.last, true, "a brightness key shows the strip with the eye on")
        XCTAssertNotNil(bridge.drawerFrame(in: window))
        XCTAssertTrue(bridge.dispatchEnabled, "the pointer can still reach it")
        XCTAssertNil(bridge.targetFrame(.init(back: "brightness"), in: window))
        XCTAssertNotEqual(keyboardFocus.last, true, "a glance leaves the keyboard with the user's app")
        settle(IslandView.programmaticCollapseDelay(glance: true) + 0.6)
        XCTAssertEqual(expansions.last, false, "the glance closes on its own")
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertTrue(prefs.hideIslandHoverWidgets, "the eye is unchanged")
    }

    func testBrightnessBackFollowsHowTheStripOpened() throws {
        let back = IslandHoverHitTargetID(back: "brightness")
        let tile = IslandHoverHitTargetID(surface: .tile, tool: .brightness)
        func click(_ id: IslandHoverHitTargetID) throws {
            let frame = try XCTUnwrap(bridge.targetFrame(id, in: window))
            let point = CGPoint(x: frame.midX, y: frame.midY)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
            bridge.mouseUp(at: point, in: window, allowed: true)
            settle(0.4)
        }

        prefs.hideIslandHoverWidgets = false
        request(.brightness, token: 110, glance: true)
        settle(0.4)
        XCTAssertNotNil(bridge.targetFrame(.init(display: .hold), in: window))
        XCTAssertNil(bridge.targetFrame(back, in: window))
        request(.brightness, token: 111, glance: true)
        settle(0.1)
        XCTAssertNil(bridge.targetFrame(back, in: window), "Repeating a key keeps the same layout")

        bridge.dismissals.send()
        settle(0.4)
        bridge.edgeActions.send(.tool(.brightness))
        settle(0.5)
        XCTAssertNotNil(bridge.targetFrame(back, in: window), "Opening from Edge restores Back")
        request(.brightness, token: 112, glance: true)
        settle(0.4)
        XCTAssertEqual(keyboardFocus.last, true, "A brightness key does not replace an explicit command")
        try click(back)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertNil(bridge.targetFrame(tile, in: window), "Closing an Edge command never shows a second launcher")

        request(.brightness, token: 113, glance: true)
        settle(0.4)
        XCTAssertNotEqual(keyboardFocus.last, true)
        XCTAssertNil(bridge.targetFrame(back, in: window), "A key opened a temporary glance")
        request(.brightness, token: 114)
        settle(0.4)
        XCTAssertNotNil(bridge.targetFrame(back, in: window), "Explicitly opening the visible strip restores Back")
    }

    /// Found by the batch review of 2026-11-29: with the eye on and the pointer
    /// resting on the pill (no drawer shown), a brightness key opened the strip
    /// as from its tile: it took the keyboard and did not close after 2 s.
    func testABrightnessKeyOverAHiddenDrawerIsStillAGlance() {
        func glance(key: Bool = true, hovering: Bool, shown: Bool) -> Bool {
            Gate.brightnessKeyShowsGlance(isGlance: key, hovering: hovering, drawerWasShown: shown)
        }
        XCTAssertTrue(glance(hovering: true, shown: false), "eye on, pointer on the pill, nothing shown: a glance")
        XCTAssertTrue(glance(hovering: false, shown: false), "pointer elsewhere: a glance")
        XCTAssertTrue(glance(hovering: false, shown: true), "a drawer the keyboard opened: a glance")
        XCTAssertFalse(glance(hovering: true, shown: true), "a drawer under the pointer: as from its tile")
        XCTAssertFalse(glance(key: false, hovering: true, shown: false), "a hotkey or a link is never a glance")
        XCTAssertFalse(glance(key: false, hovering: false, shown: false))
        // A glance leaves the keyboard with the user's app and closes on its own.
        XCTAssertFalse(Gate.panelWantsKeyboardFocus(.brightness, searchFocused: false,
                                                    glance: glance(hovering: true, shown: false)))
        XCTAssertEqual(Gate.programmaticCollapseDelay(glance: glance(hovering: true, shown: false)),
                       Gate.programmaticCollapseDelay(glance: true))
    }

    /// After a glance expires, nothing explicit is left behind: a later
    /// request without expansion (what a blocked hotkey leaves) shows nothing.
    func testAnExpiredGlanceLeavesNoExplicitStateBehind() {
        request(.brightness, token: 150, glance: true)
        settle(IslandView.programmaticCollapseDelay(glance: true) + 0.6)
        XCTAssertEqual(expansions.last, false)
        expansions.removeAll()
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .history, token: 151)
        settle(0.4)
        XCTAssertNotEqual(expansions.last, true, "no expansion was asked for, so the eye keeps it hidden")
    }

    func testTurningTheEyeOnClosesAnExplicitlyOpenedPanel() {
        prefs.hideIslandHoverWidgets = false
        settle(0.2)
        prefs.hideIslandHoverWidgets = true
        settle(0.2)
        request(.history, token: 200)
        settle(0.4)
        XCTAssertEqual(expansions.last, true)
        prefs.hideIslandHoverWidgets = false
        settle(0.2)
        prefs.hideIslandHoverWidgets = true
        settle(0.4)
        XCTAssertEqual(expansions.last, false, "the eye turned on closes it")
    }
}
