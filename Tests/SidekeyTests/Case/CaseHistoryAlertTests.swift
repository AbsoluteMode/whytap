import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class CaseHistoryAlertTests: XCTestCase {
    private var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Sidekey")
    }

    func testHoverAndToolboxKeepTheSameCasePanelWithoutHistoryControls() throws {
        for file in ["DynamicIsland/IslandView.swift", "Settings/ToolboxSettingsView.swift",
                     "DynamicIsland/IslandCaseVaultPanel.swift"] {
            let code = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(code.contains("IslandCaseVaultPanel"))
            for token in ["IslandCaseHistory", "showingHistory", "AI history", "caseHistoryNotice"] {
                XCTAssertFalse(code.contains(token), file)
            }
        }
    }

    func testActualBrandAssetsAndLongLabelsPreserveSourceAndBothIdentifiers() throws {
        let assets = sources.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/UsefulLinkIcons")
        ProviderBrandIconAsset.setResourceDirectoryForTesting(assets)
        defer { ProviderBrandIconAsset.setResourceDirectoryForTesting(nil) }
        for source in CaseHistorySource.allCases {
            let notice = CaseHistoryNotice(id: UUID(), keyID: UUID(), source: source,
                project: "Shop " + String(repeating: "Demo ", count: 7) + "Prod",
                name: "API_" + String(repeating: "EXAMPLE_", count: 7) + "KEY", timestamp: Date(), read: false)
            let logo = try XCTUnwrap(source.icon)
            let card = CaseHistoryCard(notice: notice, logo: logo, maxWidth: 540)
            XCTAssertLessThanOrEqual(card.width, 540)
            XCTAssertLessThanOrEqual(card.sentence.size().width + 56, card.width)
            let text = card.sentence.string
            XCTAssertTrue(text.hasPrefix("Shop"))
            XCTAssertTrue(text.contains("Prod"))
            XCTAssertTrue(text.contains("API_"))
            XCTAssertTrue(text.hasSuffix("KEY detected in \(source.title) chat"))
            XCTAssertEqual(text.filter { $0 == "…" }.count, 2)
        }
    }

    func testScreenshotProtectionMatchesIslandBeforePresentationWhileVisibleAndOnReuse() throws {
        _ = NSApplication.shared
        let frame = NSRect(origin: OnScreenWindowGuard.beyondEveryDisplay, size: NSSize(width: 310, height: 32))
        let island = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { island.orderOut(nil) }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(island))
        let ink = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ink.identifier = NSUserInterfaceItemIdentifier("DropEditGlow")
        ink.sharingType = .none
        defer { ink.orderOut(nil) }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(ink))
        let inkID = try XCTUnwrap(CGWindowID(exactly: ink.windowNumber))
        XCTAssertNil(ScreenshotEditInk.capture(in: [ink], protected: true))
        let notice = CaseHistoryNotice(id: UUID(), keyID: UUID(), source: .codex,
            project: "Demo Shop", name: "OPENAI_API_KEY", timestamp: Date(), read: false)
        let card = CaseHistoryCard(notice: notice, logo: NSImage(size: .init(width: 19, height: 19)), maxWidth: 540)
        XCTAssertTrue(ScreenshotCaptureConfiguration.protectedCaseWindowIDs(in: []).isEmpty)

        for initial: NSWindow.SharingType in [.readOnly, .none] {
            island.sharingType = initial
            let opposite: NSWindow.SharingType = initial == .none ? .readOnly : .none
            var presentations = 0
            let panel = CaseHistoryAlertPanel { window in
                XCTAssertEqual(window.sharingType, island.sharingType)
                XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
                presentations += 1
            }
            defer { panel.hide() }
            func checkVisiblePanel() throws {
                XCTAssertTrue(panel.isVisible)
                XCTAssertFalse(panel.isKeyWindow)
                XCTAssertEqual(panel.sharingType, island.sharingType)
                let id = try XCTUnwrap(CGWindowID(exactly: panel.windowNumber))
                let excluded = ScreenshotCaptureConfiguration.protectedCaseWindowIDs(in: NSApp.windows)
                XCTAssertEqual(excluded, island.sharingType == .none ? [id] : [])
                XCTAssertEqual(ScreenshotCaptureConfiguration.excludedWindowIDs(in: [island, panel, ink]),
                               excluded.union([inkID]))
            }
            panel.show(card, under: frame, matching: island) { XCTFail("Cancelled presentation completed") }
            try checkVisiblePanel()
            for mode in [opposite, initial] {
                island.sharingType = mode
                panel.matchScreenshotProtection(of: island)
                try checkVisiblePanel()
            }
            XCTAssertEqual(presentations, 1)
            panel.hide()
            XCTAssertTrue(ScreenshotCaptureConfiguration.protectedCaseWindowIDs(in: [island, panel]).isEmpty)
            island.sharingType = opposite
            panel.show(card, under: frame, matching: island) { XCTFail("Cancelled presentation completed") }
            try checkVisiblePanel()
            XCTAssertEqual(presentations, 2)
        }
    }

    func testPassivePanelTimingPlacementAndCancellationWithoutShowingAWindow() async throws {
        _ = NSApplication.shared
        let notice = CaseHistoryNotice(id: UUID(), keyID: UUID(), source: .codex,
            project: "Demo Shop", name: "OPENAI_API_KEY", timestamp: Date(), read: false)
        let card = CaseHistoryCard(notice: notice, logo: NSImage(size: .init(width: 19, height: 19)), maxWidth: 540)
        XCTAssertEqual(card.sentence.string, "Demo Shop  /  OPENAI_API_KEY detected in Codex chat")
        XCTAssertEqual(CaseHistoryCard.progress(at: 0), 0)
        XCTAssertGreaterThan(CaseHistoryCard.progress(at: 0.2), 0)
        XCTAssertEqual(CaseHistoryCard.progress(at: 0.4), 1)
        XCTAssertEqual(CaseHistoryCard.hold, 5)
        XCTAssertEqual(CaseHistoryCard.progress(at: 5.4), 1)
        XCTAssertLessThan(CaseHistoryCard.progress(at: 5.5), 1)
        XCTAssertEqual(CaseHistoryCard.progress(at: 5.7), 0)
        let island = NSRect(x: 125, y: 440, width: 310, height: 32)
        let owner = NSPanel(contentRect: island, styleMask: .borderless, backing: .buffered, defer: false)
        var calls = 0
        let panel = CaseHistoryAlertPanel { _ in calls += 1 }
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.ignoresMouseEvents)
        panel.show(card, under: island, matching: owner) { XCTFail("Cancelled presentation completed") }
        XCTAssertEqual(calls, 1)
        // The same protected panel follows Edge on a fresh installation.
        let fallback = CaseHistoryAlertPanel.panelFrame(under: island, width: card.width)
        XCTAssertEqual(fallback.midX, island.midX, accuracy: 0.5)
        XCTAssertEqual(fallback.maxY - 32, island.minY - 8, accuracy: 0.5)
        let display = IslandScreenResolver.currentDescriptor()
        let expected = display.edge.map { anchor in
            EdgePopupLayout(anchor: anchor).place(fallback.insetBy(dx: 32, dy: 32).size, in: display.visibleFrame)
                .insetBy(dx: -32, dy: -32)
        } ?? fallback
        XCTAssertEqual(panel.frame.midX, expected.midX, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, expected.maxY, accuracy: 0.5)
        panel.hide()
        let start = ContinuousClock.now
        var elapsed: Duration?
        panel.show(card, under: island, matching: owner) { elapsed = .now - start }
        for _ in 0..<90 where elapsed == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(elapsed), .milliseconds(5700))
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
    }
}
