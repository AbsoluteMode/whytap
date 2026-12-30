import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgePreviewCollisionTests: XCTestCase {
    private func coordinator(in area: CGRect) -> EdgePopupCoordinator {
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                            auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = EdgeAnchor(side: .bottom, fraction: 0.5)
        return EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
    }

    func testHistoryLastRowFollowsTimerAppearingAndLeavingWithoutAHostUpdate() throws {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let compact = CGRect(x: 565, y: 346, width: 310, height: 32)
        let drawer = CGRect(x: 565, y: 56, width: 310, height: 282)
        let timer = CGRect(x: 463, y: 60, width: 90, height: 32)
        let popups = coordinator(in: area)
        popups.follow(EdgePopupLayout(anchor: EdgeAnchor(side: .bottom, fraction: 0.5), occupied: [drawer]))
        let context = EdgePreviewContext(compact: compact, area: area)
        func preview() throws -> CGRect {
            try XCTUnwrap(context.frame(rowTop: compact.maxY - 130, height: 100, opensRight: false,
                                        avoiding: popups.previewObstacles))
        }
        let initial = try preview()
        XCTAssertTrue(initial.intersects(timer))
        popups.reserveFeedback([timer])
        let moved = try preview()
        XCTAssertEqual(moved.minX, initial.minX)
        XCTAssertEqual(moved.minY, timer.maxY + 8)
        XCTAssertEqual(moved.height, initial.height)
        XCTAssertFalse(popups.previewObstacles.contains(where: moved.intersects))
        popups.reserveFeedback([])
        XCTAssertEqual(try preview(), initial)
    }

    func testPreviewCanChangeSidesAndUsesOnlyFreeHeightOnANegativeOriginScreen() throws {
        let area = CGRect(x: -1440, y: -900, width: 1440, height: 900)
        let compact = CGRect(x: -875, y: -250, width: 310, height: 32)
        let context = EdgePreviewContext(compact: compact, area: area)
        let left = CGRect(x: area.minX, y: area.minY, width: 540, height: area.height)
        let right = CGRect(x: -500, y: area.minY, width: 480, height: 480)
        for opensRight in [true, false] {
            let whole = try XCTUnwrap(context.frame(rowTop: 80, height: 240, opensRight: opensRight, avoiding: [left]))
            XCTAssertEqual(whole.minX, compact.maxX + 8)
            XCTAssertEqual(whole.height, 240)
            let clipped = try XCTUnwrap(context.frame(rowTop: 80, height: 240, opensRight: opensRight,
                                                      avoiding: [right, left]))
            XCTAssertEqual(clipped.minY, right.maxY + 8)
            XCTAssertEqual(clipped.maxY, compact.maxY)
            XCTAssertTrue(area.contains(clipped))
            XCTAssertNil(context.frame(rowTop: 80, height: 240, opensRight: opensRight, avoiding: [area]))
        }
    }

    func testKeyboardDetachAndCompactTasksAvoidOtherSurfacesAndPreserveTheSavedFrame() throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        let area = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
        let drawer = CGRect(x: area.minX + 70, y: area.minY + 350, width: 310, height: 290)
        let popups = coordinator(in: area)
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("tasks.json")))
        let tasks = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                           popups: popups, screens: { [area] }, present: { _ in })
        model.begin()
        model.draft = "Preserve draft"
        tasks.detach(from: drawer, moving: false, leaveIsland: { model.end() })
        defer { tasks.dock() }
        let panel = try XCTUnwrap(tasks.panel)
        let initial = panel.frame
        XCTAssertFalse(initial.intersects(drawer))
        XCTAssertTrue(popups.previewObstacles.contains(initial))
        popups.follow(EdgePopupLayout(anchor: EdgeAnchor(side: .bottom, fraction: 0.5), occupied: [initial]))
        XCTAssertFalse(panel.frame.intersects(initial))
        XCTAssertTrue(popups.previewObstacles.contains(panel.frame))
        popups.follow(nil)
        XCTAssertEqual(panel.frame, initial)
        tasks.collapse()
        let strip = panel.frame
        XCTAssertTrue(panel.contentView is TodoCompactBar)
        popups.reserveFeedback([strip])
        XCTAssertFalse(panel.frame.intersects(strip))
        popups.reserveFeedback([])
        XCTAssertEqual(panel.frame, strip)
        tasks.expand(first: nil)
        popups.reserveFeedback([area])
        XCTAssertEqual(panel.alphaValue, 0)
        XCTAssertTrue(panel.ignoresMouseEvents)
        panel.beginTextEntry()
        XCTAssertFalse(panel.canBecomeKey)
        popups.reserveFeedback([])
        XCTAssertEqual(panel.frame, initial)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(model.draft, "Preserve draft")
        popups.reserveFeedback([initial])
        tasks.dock()
        XCTAssertNil(popups.reflowTasks)
        XCTAssertEqual(popups.previewObstacles, [initial])
        let saved = NSRectFromString(try XCTUnwrap(defaults.string(forKey: TodoFloatingController.frameKey)))
        XCTAssertEqual(saved.minX, initial.minX)
        XCTAssertEqual(saved.maxY, initial.maxY)
    }

    func testOversizedDetachedListCanShrinkButKeepsItsControls() throws {
        let screen = CGRect(x: -800, y: 25, width: 800, height: 560)
        let obstacle = CGRect(x: -800, y: 25, width: 420, height: 560)
        let minimum = CGSize(width: 310, height: 140)
        let visible = try XCTUnwrap(TodoPanelGeometry.clearFrame(screen, minimum: minimum, in: screen,
                                                                 avoiding: [obstacle]))
        XCTAssertTrue(screen.contains(visible))
        XCTAssertFalse(obstacle.intersects(visible))
        XCTAssertEqual(visible.width, minimum.width)
        XCTAssertEqual(visible.height, screen.height)
        XCTAssertNil(TodoPanelGeometry.clearFrame(screen, minimum: minimum, in: screen, avoiding: [screen]))
    }
}
