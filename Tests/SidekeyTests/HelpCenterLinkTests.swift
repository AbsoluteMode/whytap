import XCTest
@testable import Sidekey

/// The same Help Center URL is used by Settings, Edge and ⌥H. WHY: .project-docs/decisions/2026-11-26-help-center-link.md
@MainActor
final class HelpCenterLinkTests: XCTestCase {
    func testHelpCenterIsTheAskPageOnTheWebsite() {
        XCTAssertEqual(BuildConfig.helpCenterURL.absoluteString, "https://whytap.ai/help/")
        XCTAssertEqual(BuildConfig.helpCenterURL.host, BuildConfig.websiteURL.host)
        XCTAssertEqual(BuildConfig.websiteURL.absoluteString, "https://whytap.ai")
    }

    func testHelpToolRoutesToTheHelpCenterAndNeedsNoDrawer() {
        XCTAssertEqual(HoverSlotRouter.effect(for: .help), .openHelpCenter)
        XCTAssertFalse(HoverSlotRouter.effect(for: .help).requiresExpansion)
        var opened = 0
        var actions = IslandActions.noOp
        actions.openHelpCenter = { opened += 1 }
        HoverSlotRouter.effect(for: .help).invoke(on: actions)
        XCTAssertEqual(opened, 1)
    }

    func testToolSearchFindsHelpByTitleAndByAskingAQuestion() {
        XCTAssertEqual(IslandHoverToolSearch.results(for: "help").first, .help)
        XCTAssertTrue(IslandHoverToolSearch.results(for: "ask question").contains(.help))
        XCTAssertTrue(IslandHoverToolSearch.results(for: "помощь").contains(.help))
    }

    func testHelpToolHasAnSFSymbolAndIsAnAction() {
        let info = HoverToolRegistry.info(for: .help)
        XCTAssertEqual(info.title, "Help")
        XCTAssertEqual(info.sfSymbol, "questionmark.circle")
        XCTAssertEqual(info.kind, .action)
    }

    func testHelpIsNotPinnedForExistingUsers() {
        XCTAssertFalse(HoverLayoutStore.defaultSlots.contains(.help))
    }
}
