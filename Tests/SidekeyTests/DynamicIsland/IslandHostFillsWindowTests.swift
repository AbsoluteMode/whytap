import AppKit
import XCTest
@testable import Sidekey

/// Fractional screen metrics must not separate the Edge surface from its host.
/// WHY: .project-docs/decisions/2026-11-26-island-host-fills-window-height.md
@MainActor
final class IslandHostFillsWindowTests: XCTestCase {

    /// Mac17,8 built-in display, numbers verbatim from the user's probe.
    private static let fractionalBand = IslandScreenDescriptor(
        uuid: nil,
        frame: NSRect(x: 0, y: 0, width: 1496, height: 967),
        visibleFrame: NSRect(x: 0, y: 85, width: 1496, height: 854),
        safeAreaTopInset: 27.5,
        auxiliaryTopLeftArea: NSRect(x: 0, y: 939.5, width: 668, height: 27.5),
        auxiliaryTopRightArea: NSRect(x: 828, y: 939.5, width: 668, height: 27.5)
    )

    /// Mac16,7 16" (default scaling): whole-point band, already flush.
    private static let wholeBand = IslandScreenDescriptor(
        uuid: nil,
        frame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1084),
        safeAreaTopInset: 32,
        auxiliaryTopLeftArea: NSRect(x: 0, y: 1085, width: 771.5, height: 32),
        auxiliaryTopRightArea: NSRect(x: 956.5, y: 1085, width: 771.5, height: 32)
    )

    /// A scaled mode with a 37.5 pt band.
    private static let scaledHalfBand = IslandScreenDescriptor(
        uuid: nil,
        frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: NSRect(x: 0, y: 76, width: 1512, height: 868),
        safeAreaTopInset: 37.5,
        auxiliaryTopLeftArea: NSRect(x: 0, y: 944.5, width: 670, height: 37.5),
        auxiliaryTopRightArea: NSRect(x: 842, y: 944.5, width: 670, height: 37.5)
    )

    /// Same composition as `IslandPanel.Layout.windowFrame`: the permanently
    /// agent-sized host, the left notification reservation and the hover
    /// preview reservation.
    private func requestedWindowFrame(on screen: IslandScreenDescriptor) -> NSRect {
        let compact = IslandFrameLayout.islandFrame(on: screen)
        let base = IslandPanelFramePolicy.windowFrame(
            compactFrame: compact,
            expandedFrame: IslandFrameLayout.hostPanelFrame(on: screen, expanded: true, agentActive: true),
            acceptsExpandedHitTesting: false
        )
        return IslandPanelFramePolicy.reservingHoverPreview(
            in: base.union(IslandFrameLayout.leftNotificationFrame(on: screen, expanded: true)),
            compactFrame: compact
        )
    }

    /// The frame AppKit really gives a borderless panel for `requested`. The
    /// panel is never ordered in, so nothing appears on screen.
    private func actualWindowFrame(for requested: NSRect) -> NSRect {
        let panel = NSPanel(
            contentRect: requested,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isReleasedWhenClosed = false
        panel.setFrame(requested, display: false)
        defer { panel.close() }
        return panel.frame
    }

    /// Screen y of the plate's top edge: the host's top inside the window
    /// (the island content is pinned to the host's top-leading corner).
    private func plateTop(host: NSRect, window: NSRect) -> CGFloat {
        window.minY + host.maxY
    }

    func testHostKeepsEdgeControlsAlignedAtDifferentDisplayScales() {
        for var screen in [Self.fractionalBand, Self.wholeBand, Self.scaledHalfBand] {
            for side in [IslandPosition.left, .top, .right, .bottom] {
                screen.edge = EdgeAnchor(side: side, fraction: 0.47)
                let compact = IslandFrameLayout.islandFrame(on: screen)
                XCTAssertEqual(compact.height, 38)
                XCTAssertLessThan(compact.maxY, screen.visibleFrame.maxY)
                let requested = requestedWindowFrame(on: screen)
                XCTAssertEqual(requested.maxY, compact.maxY, accuracy: 0.001)
                let actual = actualWindowFrame(for: requested)
                let host = IslandPanelFramePolicy.hostFrame(
                    requestedWindowFrame: requested, actualWindowFrame: actual
                )
                XCTAssertEqual(plateTop(host: host, window: actual), actual.maxY, accuracy: 0.001)
                XCTAssertEqual(host.width, requested.width, accuracy: 0.001)
            }
        }
    }

    func testRoundedWindowCoversFractionalRequestedHeight() {
        let requested = NSRect(x: 10, y: 20.5, width: 300, height: 660.5)
        let actual = NSRect(x: 10, y: 20, width: 300, height: 661)
        let host = IslandPanelFramePolicy.hostFrame(requestedWindowFrame: requested, actualWindowFrame: actual)
        XCTAssertEqual(plateTop(host: host, window: actual), requested.maxY, accuracy: 0.001)
        XCTAssertEqual(host.width, requested.width)
    }

    func test_hostNeverShrinksBelowTheRequestedHeight() {
        let requested = NSRect(x: 10, y: 20.5, width: 300.5, height: 660.5)
        let host = IslandPanelFramePolicy.hostFrame(
            requestedWindowFrame: requested,
            actualWindowFrame: NSRect(x: 10, y: 20, width: 300, height: 660)
        )
        XCTAssertEqual(host, NSRect(x: 0, y: 0, width: 300.5, height: 660.5))
    }
}
