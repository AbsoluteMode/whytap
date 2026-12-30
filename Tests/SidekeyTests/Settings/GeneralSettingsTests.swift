import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Settings once Other is taken apart: the sidebar says General, the old
/// links still land, and the start list holds every feature.
@MainActor
final class GeneralSettingsTests: XCTestCase {
    func testOldOtherLinkOpensGeneral() throws {
        let url = try XCTUnwrap(URL(string: "whytap://settings/other"))
        XCTAssertEqual(WhytapLink.request(for: url), .show(.settings(.tab(.other))))
        let selection = SettingsWindowSelection(selectedTab: .other)
        XCTAssertEqual(selection.selectedTab, .other)
        XCTAssertEqual(selection.selectedTab.title, "General")
    }

    /// The sidebar of the approved mockup; every other tab keeps its link and
    /// opens from where it belongs, with that row selected.
    func testSidebarIsTheMockupsAndEveryOtherTabHasAHome() {
        XCTAssertEqual(SettingsWindowTab.sidebarCases.map(\.title),
                       ["Overview", "Shortcuts", "General", "Integrations", "Models & keys", "Permissions"])
        XCTAssertEqual(SettingsWindowTab.sidebarCases.map(\.rawValue),
                       ["features", "hotkeys", "other", "integrations", "apiAndModels", "permissions"])
        for tab in SettingsWindowTab.allCases {
            XCTAssertTrue(tab.sidebarHome.isInSidebar, "\(tab) has a sidebar row to stay on")
            XCTAssertEqual(tab.isInSidebar, tab.sidebarHome == tab)
        }
        XCTAssertEqual(SettingsWindowTab.notes.sidebarHome, .features)
        XCTAssertEqual(SettingsWindowTab.toolbox.sidebarHome, .features)
        XCTAssertEqual(SettingsWindowTab.notifications.sidebarHome, .features)
        XCTAssertEqual(SettingsWindowTab.integrations.sidebarHome, .integrations)
        XCTAssertEqual(SettingsWindowTab.backup.sidebarHome, .other)
    }

    func testTabsThatLeftTheSidebarStillOpenFromLinks() throws {
        for tab in ["notes", "integrations", "backup"] {
            let url = try XCTUnwrap(URL(string: "whytap://settings/\(tab)"))
            XCTAssertEqual(WhytapLink.request(for: url), .show(.settings(.tab(try XCTUnwrap(SettingsWindowTab(rawValue: tab))))))
            let selection = SettingsWindowSelection()
            selection.select(try XCTUnwrap(SettingsWindowTab(rawValue: tab)))
            XCTAssertEqual(selection.selectedTab.rawValue, tab, "\(tab) is shown, not swapped for Features")
        }
    }

    /// Notifications left General: every notification setting is on Notify.
    func testGeneralLeadsToBackupAndIntegrationsAndBack() {
        XCTAssertEqual(SettingsOtherView.moreRows.map(\.tab), [.backup, .integrations])
        XCTAssertFalse(SettingsOtherView.moreRows.map(\.title).contains("Notifications"))
        let selection = SettingsWindowSelection(selectedTab: .other)
        for row in SettingsOtherView.moreRows {
            selection.follow(.tab(row.tab))
            XCTAssertEqual(selection.selectedTab, row.tab)
            XCTAssertEqual(selection.backLink?.title, "General")
            selection.goBack()
            XCTAssertEqual(selection.selectedTab, .other)
            XCTAssertNil(selection.backLink)
        }
    }

    func testNotesLeadBackToMeetingsAndTheFormerToolboxOpensHoverDirectly() {
        let selection = SettingsWindowSelection()
        selection.open(.meetings)
        selection.select(.notes)
        XCTAssertEqual(selection.backLink?.title, "Meeting Notes")
        selection.goBack()
        XCTAssertEqual(selection.selectedTab, .features)
        XCTAssertEqual(selection.shownFeature, .meetings)

        selection.select(.toolbox)
        XCTAssertNil(selection.backLink)
        XCTAssertEqual(selection.selectedTab, .features)
        XCTAssertEqual(selection.shownFeature, .hover)
        for tab in SettingsWindowTab.sidebarCases {
            selection.select(tab)
            XCTAssertNil(selection.backLink, "\(tab) is in the sidebar: no back line")
        }
    }

    func testRenderTabsOutsideTheSidebarWithTheirBackLine() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let directory = FeaturesFixture.renderDirectory
        for tab in [SettingsWindowTab.backup, .integrations] {
            let selection = SettingsWindowSelection(selectedTab: .other)
            selection.follow(.tab(tab))
            try FeaturesFixture.render(fixture.shell(selection: selection),
                                       size: NSSize(width: 960, height: 560), dark: false,
                                       to: directory?.appendingPathComponent("\(tab.rawValue)-from-general.png"))
        }
    }

    func testRenderGeneralAndTheFeaturesList() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let directory = FeaturesFixture.renderDirectory
        for dark in [false, true] {
            for tab in [SettingsWindowTab.other, .features] {
                let selection = SettingsWindowSelection(selectedTab: tab)
                try FeaturesFixture.render(fixture.shell(selection: selection),
                                           size: NSSize(width: 960, height: 560), dark: dark,
                                           to: directory?.appendingPathComponent(
                                               "\(tab == .other ? "general" : "features-list")-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
