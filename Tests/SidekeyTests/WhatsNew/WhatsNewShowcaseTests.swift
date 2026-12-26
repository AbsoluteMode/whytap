import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class WhatsNewShowcaseTests: XCTestCase {
    private let available = CGSize(width: 1280, height: 610)
    private var items: [WhatsNewItem] {
        zip(["Edge", "Agent", "Edit", "Tasks", "History"],
            ["magnifyingglass", "sparkles", "pencil", "checklist", "clock"]).map {
            WhatsNewItem(title: $0, body: "An example.", symbol: $1)
        }
    }

    private var release: WhatsNewRelease { .init(version: "3.0.0", items: items) }

    func testEveryStoryStopsAndReplaysWithoutAdvancingTheReadingPane() throws {
        let demo = try XCTUnwrap(WhatsNewPlayback(release: release, available: available))
        XCTAssertEqual(demo.stories, WhatsNewStory.allCases)
        XCTAssertEqual(demo.stories.map { $0.steps.count }, [4, 3, 6, 4, 6])
        for (i, story) in demo.stories.enumerated() {
            demo.select(i)
            for position in story.steps.indices {
                XCTAssertEqual(demo.step, position)
                XCTAssertEqual(demo.caption, story.steps[position])
                demo.advance()
            }
            XCTAssertTrue(demo.ended)
            XCTAssertEqual(demo.selection, i)
            demo.toggle(reduced: false)
            XCTAssertEqual(demo.step, 0)
            demo.toggle(reduced: false)
            demo.advance()
            XCTAssertEqual(demo.step, 0, "Paused")
            demo.toggle(reduced: true)
            demo.advance()
            XCTAssertEqual(demo.step, 1, "Only the requested step")
            demo.seek(-1)
            demo.seek(999)
            XCTAssertEqual(demo.step, 1)
        }
    }

    func testArrowsAreLocalAndRespectModifiersAndBoundaries() throws {
        let demo = try XCTUnwrap(WhatsNewPlayback(release: release, available: available))
        XCTAssertTrue(demo.browse(key: 123, modifiers: []))
        XCTAssertEqual(demo.selection, 0)
        XCTAssertFalse(demo.browse(key: 124, modifiers: .command))
        XCTAssertFalse(demo.browse(key: 53, modifiers: []))
        XCTAssertFalse(demo.browse(key: 36, modifiers: []))
        XCTAssertEqual(demo.selection, 0)
        for code: UInt16 in [124, 125, 124, 125, 125] { XCTAssertTrue(demo.browse(key: code, modifiers: [])) }
        XCTAssertEqual(demo.selection, 4)
        demo.seek(5)
        XCTAssertTrue(demo.browse(key: 126, modifiers: []))
        XCTAssertEqual(demo.selection, 3)
        XCTAssertEqual(demo.step, 0)
    }

    func testFallbackPreservesOtherReleasesClipsLinksAndUnknownTopics() {
        XCTAssertNil(WhatsNewStory.match(.init(version: "2.3.6", items: items)))
        let reordered = WhatsNewRelease(version: "3.0.0", items: Array(items.reversed()))
        XCTAssertEqual(WhatsNewStory.match(reordered), Array(WhatsNewStory.allCases.reversed()))
        for count in 0..<5 { XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: Array(items.prefix(count))))) }
        XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: items + items)))
        var replacement = items
        replacement[0].video = "drop"
        XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: replacement)))
        replacement[0] = items[0]
        replacement[0].link = .init(title: "Settings", settings: "other")
        XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: replacement)))
        replacement[0] = items[2]
        XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: replacement)))
        replacement[0] = .init(title: "Unrelated", body: "Other", symbol: "magnifyingglass")
        XCTAssertNil(WhatsNewStory.match(.init(version: "3.0.0", items: replacement)))
    }

    func testBothLaptopSizesFitWithMenuAndDockAndSmallerWindowsUseTheList() throws {
        for (w, h) in [(1366, 768), (1280, 720), (1024, 670)] {
            let visible = CGSize(width: w, height: h - 110)
            let demo = try XCTUnwrap(WhatsNewPlayback(release: release, available: visible))
            XCTAssertLessThanOrEqual(demo.height + 20, visible.height)
            XCTAssertLessThanOrEqual(WhatsNewPlayback.width + 20, visible.width)
        }
        XCTAssertNil(WhatsNewPlayback(release: release, available: CGSize(width: 800, height: 640)))
        XCTAssertNil(WhatsNewPlayback(release: release, available: CGSize(width: 1440, height: 480)))
    }

    func testNativeWindowKeepsEarlierReleasesAndOnlyHandlesItsOwnArrows() throws {
        let earlier = WhatsNewRelease(version: "2.3.5", items: Array(items.prefix(2)))
        let controller = WhatsNewWindowController(request: .init(releases: [release, earlier], since: "2.3.4"),
            onLink: { _ in XCTFail("No settings action should run") }, onClosed: {}, availableSize: available)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window as? WhatsNewWindow)
        let host = try XCTUnwrap(window.contentViewController as? NSHostingController<WhatsNewShowcase>)
        XCTAssertEqual(host.rootView.earlier, [earlier])
        XCTAssertEqual(host.rootView.since, "2.3.4")
        XCTAssertEqual(window.contentView?.bounds.width, WhatsNewPlayback.width)
        let arrow = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{F703}",
            charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124))
        window.sendEvent(arrow)
        XCTAssertEqual(host.rootView.playback.story, .agent)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)

        let legacy = WhatsNewWindowController(request: .init(releases: [earlier], since: nil),
            onLink: { _ in XCTFail() }, onClosed: {}, availableSize: available)
        defer { legacy.close() }
        XCTAssertNil((legacy.window as? WhatsNewWindow)?.playback)
        XCTAssertTrue(legacy.window?.contentViewController is NSHostingController<WhatsNewView>)
        XCTAssertFalse(legacy.window?.isVisible == true)
    }
}
