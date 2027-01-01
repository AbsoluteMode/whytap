import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class InlineSettingsTests: XCTestCase {
    func testLastModelLinkScrollsDirectlyToItsControlWithoutChangingRoutes() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let before = fixture.routing.state
        for dark in [false, true] {
            let selection = SettingsWindowSelection()
            selection.focus(.translation)
            try await capture(fixture, selection, dark, "model-link", scroll: false) { scroll in
                XCTAssertNil(selection.focusedFeature)
                XCTAssertEqual(selection.selectedTab, .apiAndModels)
                XCTAssertGreaterThan(scroll.contentView.bounds.minY, 100)
            }
        }
        XCTAssertEqual(fixture.routing.state, before)
    }

    func testMaximumReplacementsStayReachableAfterBothWordEditors() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let store = fixture.environment.replacements
        for i in 1...DropReplacementStore.maxCount {
            XCTAssertEqual(store.add(.init(heard: "spoken name \(i)", wanted: "Name \(i)")), .added)
        }
        let selection = SettingsWindowSelection()
        selection.visit(.words)
        try await capture(fixture, selection, false, "replacements-end", scroll: true) { scroll in
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, 5_000)
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertEqual(scroll.contentView.bounds.maxY, document.bounds.height, accuracy: 1)
        }
        XCTAssertEqual(store.replacements().count, DropReplacementStore.maxCount)
    }

    func testInlineCardsAtMinimumWindowSize() async throws {
        guard FeaturesFixture.renderDirectory != nil else { return }
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let pages: [(String, SettingsPage)] = [
            ("agent", .feature(.agent)), ("meetings", .feature(.meetings)),
            ("notify", .feature(.notify)), ("dash", .feature(.monitor)),
            ("shot", .feature(.screenshots)), ("translate", .feature(.translateSubtitles)),
            ("subtitles", .subtitles), ("words", .words)
        ]
        let store = fixture.environment.replacements
        XCTAssertEqual(store.add(.init(heard: "why tap", wanted: "Whytap")), .added)
        for (name, page) in pages {
            for dark in [false, true] {
                let selection = SettingsWindowSelection()
                selection.visit(page)
                try await capture(fixture, selection, dark, "inline-" + name, scroll: true) { _ in
                    XCTAssertEqual(selection.page, page)
                }
            }
        }
    }

    private func capture(_ fixture: FeaturesFixture, _ selection: SettingsWindowSelection, _ dark: Bool,
                         _ name: String, scroll: Bool, verify: (NSScrollView) throws -> Void) async throws {
        let host = NSHostingView(rootView: fixture.shell(selection: selection)
            .environment(\.colorScheme, dark ? .dark : .light))
        let size = NSSize(width: 960, height: 560)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let pane = try XCTUnwrap(findPane(host))
        if scroll {
            let document = try XCTUnwrap(pane.documentView)
            let end = max(0, document.bounds.height - pane.contentView.bounds.height)
            pane.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? end : 0))
            pane.reflectScrolledClipView(pane.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        try verify(pane)
        XCTAssertEqual(host.bounds.size, size)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        if let directory = FeaturesFixture.renderDirectory {
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let path = directory.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: path)
        }
    }

    private func findPane(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.bounds.width > 500 { return scroll }
        for child in view.subviews {
            if let match = findPane(child) { return match }
        }
        return nil
    }
}
