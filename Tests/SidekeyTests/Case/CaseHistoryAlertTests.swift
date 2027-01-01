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
            let desktop = CGRect(origin: OnScreenWindowGuard.beyondEveryDisplay, size: CGSize(width: 1440, height: 900))
            let coordinator = EdgePopupCoordinator(screen: {
                IslandScreenDescriptor(uuid: "external", frame: desktop, visibleFrame: desktop, safeAreaTopInset: 0,
                                       auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            }, publish: { _, _ in })
            let panel = CaseHistoryAlertPanel(coordinator: coordinator) { window in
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
            panel.show(card, matching: island) { XCTFail("Cancelled presentation completed") }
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
            panel.show(card, matching: island) { XCTFail("Cancelled presentation completed") }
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
        let area = CGRect(x: -20000, y: -20000, width: 800, height: 1280)
        var screen = IslandScreenDescriptor(uuid: "fixture", frame: area, visibleFrame: area,
            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
        let panel = CaseHistoryAlertPanel(coordinator: coordinator) { _ in calls += 1 }
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.ignoresMouseEvents)
        panel.show(card, matching: owner) { XCTFail("Cancelled presentation completed") }
        XCTAssertEqual(calls, 1)
        for side in [IslandPosition.left, .top, .right, .bottom] {
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            panel.position()
            let painted = panel.frame.insetBy(dx: 32, dy: 32)
            XCTAssertEqual(painted, EdgePopupLayout(anchor: screen.edge).place(
                CGSize(width: card.width, height: CaseHistoryCard.height), in: area))
            XCTAssertEqual(calls, 1)
        }
        panel.hide()
        let start = ContinuousClock.now
        var elapsed: Duration?
        panel.show(card, matching: owner) { elapsed = .now - start }
        for _ in 0..<90 where elapsed == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(elapsed), .milliseconds(5700))
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
    }
}
