import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

// WHY: docs/decisions/2026-12-29-settings-icons.md
@MainActor
final class FeatureIconTests: XCTestCase {
    func testSettingsArtworkCoversTheCatalogAndSidebar() {
        let overview = OverviewSection.pages.compactMap(\.settingsIcon)
        let tabs = SettingsWindowTab.sidebarCases.compactMap(\.sidebarIcon)
        XCTAssertEqual(overview, [.dictate, .translate, .ask, .search,
                                  .meetingNotes, .subtitles, .calendar, .todo,
                                  .typing, .history, .screenshot, .brightness,
                                  .caseVault, .notifications, .dashboards, .edgeTools])
        XCTAssertEqual(tabs, [.overview, .shortcuts, .general, .models, .permissions])
        let icons = overview + tabs + [.whytap, .github, .help]
        XCTAssertEqual(icons.count, 24)
        XCTAssertEqual(Set(icons), Set(SettingsIcon.allCases))
    }

    func testEverySettingsIconLoadsBothAppearancesAndCachesThemSeparately() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Resources/SettingsIcons", isDirectory: true).standardizedFileURL
        for icon in SettingsIcon.allCases {
            let light = try XCTUnwrap(icon.image(for: .light, in: directory), "\(icon) light")
            let dark = try XCTUnwrap(icon.image(for: .dark, in: directory), "\(icon) dark")
            XCTAssertFalse(light === dark, "\(icon)")
            XCTAssertTrue(icon.image(for: .light, in: directory) === light, "\(icon)")
            XCTAssertTrue(icon.image(for: .dark, in: directory) === dark, "\(icon)")
            for image in [light, dark] {
                XCTAssertTrue(image.isValid, "\(icon)")
                XCTAssertEqual(image.size, NSSize(width: 24, height: 24), "\(icon)")
                XCTAssertFalse(image.isTemplate, "\(icon)")
            }
        }
        XCTAssertNil(SettingsIcon.ask.image(for: .light, in: nil))
    }

    func testToolShortcutsUseTheMatchingFeatureArtwork() {
        for feature in AppFeature.allCases {
            guard let tool = feature.islandTool else { continue }
            XCTAssertEqual(tool.settingsIcon, feature.settingsIcon)
        }
        XCTAssertEqual(HoverTool.meetingRecord.settingsIcon, AppFeature.meetings.settingsIcon)
        XCTAssertEqual(HoverTool.layoutSwitch.settingsIcon, AppFeature.layoutSwitch.settingsIcon)
        XCTAssertEqual(HoverTool.subtitles.settingsIcon, .subtitles)
        XCTAssertNil(HoverTool.quit.settingsIcon)
    }

    func testIslandFeaturesKeepTheirToolsFallbackSymbol() {
        let expected: [AppFeature: HoverTool] = [
            .translateSubtitles: .translate, .screenshots: .screenshot, .todo: .tasks,
            .caseVault: .caseVault, .notify: .notifs, .monitor: .monitor,
        ]
        for (feature, tool) in expected {
            XCTAssertEqual(feature.islandTool, tool)
            XCTAssertEqual(feature.symbol, HoverToolRegistry.info(for: tool).sfSymbol, "\(feature)")
        }
        XCTAssertEqual(AppFeature.screenshots.symbol, "viewfinder", "Screenshots = Shot's icon")
    }

    func testFallbackSymbolsForFeaturesWithoutIslandTools() {
        XCTAssertEqual(AppFeature.drop.symbol, "mic")
        XCTAssertEqual(AppFeature.agent.symbol, "waveform.circle")
        XCTAssertEqual(AppFeature.meetings.symbol, "record.circle")
        XCTAssertEqual(AppFeature.googleSearch.symbol, "magnifyingglass")
        XCTAssertEqual(AppFeature.hover.symbol, "square.grid.2x2")
    }

    func testEveryFallbackIsARealSymbolAndNoTwoFeaturesShareOne() {
        for feature in AppFeature.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: feature.symbol, accessibilityDescription: nil),
                            "\(feature): \(feature.symbol) exists on macOS 14")
            XCTAssertNotEqual(feature.symbol, "questionmark")
        }
        XCTAssertEqual(Set(AppFeature.allCases.map(\.symbol)).count, AppFeature.allCases.count)
    }

    func testRenderTheListAndAHeaderWithIcons() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let directory = FeaturesFixture.renderDirectory
        for dark in [false, true] {
            let list = SettingsWindowSelection(selectedTab: .features)
            try FeaturesFixture.render(fixture.shell(selection: list), size: NSSize(width: 960, height: 900), dark: dark,
                                       to: directory?.appendingPathComponent("icons-list-\(dark ? "dark" : "light").png"))
            let screen = SettingsWindowSelection(selectedTab: .features)
            screen.open(.screenshots)
            try FeaturesFixture.render(fixture.shell(selection: screen), size: NSSize(width: 960, height: 560), dark: dark,
                                       to: directory?.appendingPathComponent("icons-header-\(dark ? "dark" : "light").png"))
        }
    }
}
