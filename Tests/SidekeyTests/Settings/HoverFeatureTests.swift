import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Sidekey

/// Settings -> Features -> Hover, as a person uses it: open the list in the
/// island's order, switch off a tool they don't need and back on, move one
/// without a mouse, and keep its shortcut. Every change lands in the one
/// layout the island observes, and survives a restart. Dragging tools happens
/// in the Edge fan (`EdgeToolInteractionTests`).
@MainActor
final class HoverFeatureTests: XCTestCase {
    private func fixture(_ state: FeaturesFixture.State = .usual) async throws -> FeaturesFixture {
        let fixture = try await FeaturesFixture(state)
        addTeardownBlock { await MainActor.run { fixture.cleanUp() } }
        return fixture
    }

    /// What the island will show after a restart: a new store on the same defaults.
    private func restored(_ fixture: FeaturesFixture) -> [HoverTool] {
        HoverLayoutStore(defaults: fixture.defaults).edgeTools
    }

    // MARK: - Opening

    func testHoverRowOpensItsOwnScreenAndIsReadyOnAFreshMac() async throws {
        let fixture = try await fixture(.freshInstall)
        let selection = SettingsWindowSelection(selectedTab: .toolbox)
        selection.open(.hover)
        XCTAssertEqual(selection.selectedTab, .features)
        XCTAssertEqual(selection.shownFeature, .hover)
        XCTAssertEqual(FeatureCatalog.status(for: .hover, snapshot: fixture.snapshot), .ready(note: nil),
                       "Hover needs no key, model or permission")
    }

    func testListShowsTheIslandOrderThenEveryOtherTool() async throws {
        let fixture = try await fixture()
        let layout = HoverToolLayout(slots: fixture.hoverStore.edgeTools)
        XCTAssertEqual(layout.inIsland, [.inputLang, .notes, .meetingRecord, .hotkeys, .monitor, .settings])
        XCTAssertEqual(Set(layout.inIsland + layout.offIsland), Set(HoverTool.allCases),
                       "Every tool is on the screen exactly once")
        XCTAssertEqual(layout.offIsland, HoverTool.allCases.filter { !fixture.hoverStore.edgeTools.contains($0) },
                       "Tools that are off keep the catalog order")
    }

    // MARK: - Toggle

    func testSwitchingAToolOnAppendsItAsInEdge() async throws {
        let fixture = try await fixture()
        let store = fixture.hoverStore
        var layout = HoverToolLayout(slots: store.edgeTools)
        layout.set(.notes, on: false, in: store)
        XCTAssertFalse(store.edgeTools.contains(.notes))
        XCTAssertEqual(restored(fixture), store.edgeTools, "The island reads the same layout after a restart")

        layout = HoverToolLayout(slots: store.edgeTools)
        XCTAssertTrue(layout.offIsland.contains(.notes))
        layout.set(.notes, on: true, in: store)
        XCTAssertEqual(store.edgeTools.suffix(2), [.settings, .notes], "A tool switched on joins the end of the saved list")
        XCTAssertEqual(restored(fixture), store.edgeTools)
    }

    func testEveryToolCanBeSwitchedOffIncludingSettings() async throws {
        let fixture = try await fixture()
        let store = fixture.hoverStore
        for tool in HoverToolLayout(slots: store.edgeTools).inIsland {
            HoverToolLayout(slots: store.edgeTools).set(tool, on: false, in: store)
        }
        XCTAssertEqual(store.edgeTools, [])
        XCTAssertTrue(HoverToolLayout(slots: store.edgeTools).inIsland.isEmpty)
        XCTAssertEqual(restored(fixture), [])
    }

    func testAToolKeepsItsShortcutWhenItIsSwitchedOff() async throws {
        let fixture = try await fixture()
        let shortcut = HotkeyShortcut.combo(HotkeyTapCombo(keyCode: 0x2D, modifiers: CarbonHotkeyMonitor.optionModifier,
                                                           keyTitle: "N"))
        XCTAssertEqual(fixture.hotkeys.assignToolShortcut(shortcut, to: .notes), .saved)
        HoverToolLayout(slots: fixture.hoverStore.edgeTools).set(.notes, on: false, in: fixture.hoverStore)
        XCTAssertEqual(fixture.hotkeys.toolShortcuts[.notes], shortcut,
                       "Search and the shortcut still reach a tool that is not in the island")
    }

    // MARK: - Keyboard and VoiceOver

    func testMoveUpDownAndToTopWithoutAMouse() async throws {
        let fixture = try await fixture()
        let store = fixture.hoverStore
        var layout = HoverToolLayout(slots: store.edgeTools)
        XCTAssertFalse(layout.canMoveUp(.inputLang))
        XCTAssertTrue(layout.canMoveDown(.monitor))
        XCTAssertFalse(layout.canMoveDown(.settings))
        XCTAssertFalse(layout.canMoveUp(.vocab), "A tool that is off has no place to move")

        layout.move(.monitor, by: -1, in: store)
        XCTAssertEqual(store.edgeTools, [.inputLang, .notes, .meetingRecord, .monitor, .hotkeys, .settings])
        layout = HoverToolLayout(slots: store.edgeTools)
        layout.move(.notes, by: 1, in: store)
        XCTAssertEqual(store.edgeTools, [.inputLang, .meetingRecord, .notes, .monitor, .hotkeys, .settings])
        layout = HoverToolLayout(slots: store.edgeTools)
        layout.move(.hotkeys, by: .min, in: store)
        XCTAssertEqual(store.edgeTools.first, .hotkeys)

        let before = store.edgeTools
        layout = HoverToolLayout(slots: store.edgeTools)
        layout.move(.monitor, by: 5, in: store)
        layout.move(.hotkeys, by: -1, in: store)
        XCTAssertEqual(store.edgeTools, before, "Past either end nothing moves")
    }

    func testEdgeSelectionWinsWithoutChangingLegacyLayout() async throws {
        let fixture = try await fixture()
        let store = fixture.hoverStore
        let old: [HoverTool] = [.hotkeys, .monitor, .settings]
        let selection: [HoverTool] = [.notes, .settings, .screenshot]
        fixture.defaults.set(old.map(\.rawValue), forKey: HoverLayoutStore.defaultsKey)
        fixture.defaults.set(selection.map(\.rawValue), forKey: HoverLayoutStore.edgeKey)
        store.reloadFromDefaults()
        let layout = HoverToolLayout(slots: store.edgeTools)
        XCTAssertEqual(layout.inIsland, selection)
        layout.move(.settings, by: -1, in: store)
        XCTAssertEqual(restored(fixture), [.settings, .notes, .screenshot])
        layout.move(.screenshot, by: -1, in: store)
        XCTAssertEqual(restored(fixture), [.settings, .notes, .screenshot], "Stale menus cannot overwrite a newer list")
        let current = HoverToolLayout(slots: store.edgeTools)
        current.set(.settings, on: false, in: store)
        current.set(.settings, on: false, in: store)
        XCTAssertEqual(restored(fixture), [.notes, .screenshot])
        XCTAssertEqual(fixture.defaults.stringArray(forKey: HoverLayoutStore.defaultsKey), old.map(\.rawValue))
    }

    // MARK: - Looks

    func testScreenRendersInBothAppearancesWithoutGrowing() async throws {
        let fixture = try await fixture()
        let selection = SettingsWindowSelection(selectedTab: .toolbox)
        XCTAssertEqual(selection.shownFeature, .hover)
        let before = fixture.hoverStore.edgeTools
        for dark in [false, true] {
            for width in [960.0, 1280.0] {
                try FeaturesFixture.render(
                    fixture.shell(selection: selection), size: NSSize(width: width, height: 720), dark: dark,
                    to: FeaturesFixture.renderDirectory?.appendingPathComponent(
                        "hover-\(dark ? "dark" : "light")-\(Int(width)).png"))
            }
        }
        XCTAssertEqual(restored(fixture), before, "Opening Hover must not save a new layout")
        // Every tool in the island, nothing left in More tools.
        fixture.hoverStore.replaceEditableSlots(with: HoverTool.allCases)
        try FeaturesFixture.render(
            HoverFeatureView(selection: selection, environment: fixture.environment)
                .background(MacSettingsTheme.bgContent),
            size: NSSize(width: 760, height: 1400), dark: false,
            to: FeaturesFixture.renderDirectory?.appendingPathComponent("hover-all-on-light.png"))
    }
}
