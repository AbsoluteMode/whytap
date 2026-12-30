import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeTranslationCollisionTests: XCTestCase {
    private let area = CGRect(x: -20000, y: -20000, width: 1440, height: 900)

    private func withWindows(_ side: IslandPosition,
                             _ run: (TranslationWindowController, EdgePopupCoordinator, EdgeAnchor, UserDefaults) throws -> Void) throws {
        let name = "edge-translation-collision-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = NSPasteboard(name: .init(name))
        defer { defaults.removePersistentDomain(forName: name); board.releaseGlobally() }
        let edge = EdgeAnchor(side: side, fraction: 0.5)
        let area = self.area
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                            auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = edge
        let popups = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
        let controller = TranslationWindowController(defaults: defaults, pasteboard: board, popups: popups,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        controller.edgePanels.anchorOverride = { edge }
        controller.displays = { [.init(id: "display", frame: area)] }
        controller.islandScreen = { area }
        controller.monitorGlobalMouse = { _, _ in nil }
        defer { controller.dismiss(.text); controller.dismiss(.subtitles) }
        try run(controller, popups, edge, defaults)
    }

    func testLateVoiceComposerAndMenuReflowBothPanelsAndRestoreTheirPositions() async throws {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            try withWindows(side) { controller, popups, edge, defaults in
                controller.show(.text)
                controller.show(.subtitles)
                let original = popups.translationFrames
                let editor = try XCTUnwrap(controller.presentation.inputEditor)
                let input = edge.inputLayout(in: area)
                let voice = EdgePopupLayout(anchor: edge, voice: true)
                let field = EdgePopupLayout(anchor: edge, occupied: [input.composer])
                let menu = EdgePopupLayout(anchor: edge, expanded: true, expandedBounds: edge.fanFrame(in: area))
                for host in [voice, field, menu] {
                    popups.follow(host)
                    let frames = popups.translationFrames
                    XCTAssertEqual(frames.count, 2)
                    XCTAssertFalse(controller.textPanel.frame.intersects(controller.subtitlePanel.frame))
                    for frame in frames {
                        XCTAssertTrue(area.contains(frame))
                        XCTAssertFalse(popups.commandFrames.contains(where: frame.intersects))
                        XCTAssertFalse(frame.intersects(input.ring))
                    }
                    popups.follow(host)
                    XCTAssertEqual(popups.translationFrames, frames)
                    popups.follow(nil)
                    XCTAssertEqual(popups.translationFrames, original)
                    XCTAssertTrue(controller.textPanel.firstResponder === editor)
                    XCTAssertNil(SubtitleOverlayFrame.load(from: defaults))
                    XCTAssertNil(defaults.object(forKey: TranslationWindowController.edgeWidthKey))
                }
            }
        }
    }

    func testAttachmentAddedAfterCaptionSetupLeavesBothControlsUsable() async throws {
        try withWindows(.bottom) { controller, popups, edge, _ in
            let input = edge.inputLayout(in: area)
            let field = input.composer
            let tile = AgentAttachmentStrip.placement(width: 66, field: field, ring: input.ring, in: area)
            let host = EdgePopupLayout(anchor: edge, occupied: [field])
            popups.follow(host)
            controller.show(.subtitles)
            let setup = controller.subtitlePanel.frame
            XCTAssertTrue(setup.insetBy(dx: 10, dy: 10).intersects(tile))
            popups.follow(EdgePopupLayout(anchor: edge, occupied: [field, tile]))
            let glass = try XCTUnwrap(popups.translationFrames.first)
            XCTAssertFalse(glass.intersects(field) || glass.intersects(tile))
            XCTAssertEqual(controller.subtitlePanel.frame.size, setup.size)
            popups.follow(host)
            XCTAssertEqual(controller.subtitlePanel.frame, setup)
        }
    }

    func testSavedCaptionOnDisconnectedDisplayYieldsTemporarilyAndReturnsWhenReconnected() async throws {
        try withWindows(.bottom) { controller, popups, edge, defaults in
            let other = area.offsetBy(dx: area.width, dy: 0)
            let saved = CGRect(x: other.minX + 250, y: other.minY + 400, width: 560, height: 176)
            let external = SubtitleOverlayFrame.Display(id: "external", frame: other)
            SubtitleOverlayFrame.save(saved, among: [external], to: defaults)
            let original = SubtitleOverlayFrame.load(from: defaults)
            let field = edge.inputLayout(in: area).composer
            popups.follow(EdgePopupLayout(anchor: edge, occupied: [field]))
            controller.show(.subtitles)
            let glass = try XCTUnwrap(popups.translationFrames.first)
            XCTAssertTrue(area.contains(glass))
            XCTAssertFalse(field.intersects(glass))
            let fallback = SubtitleOverlayFrame.defaultFrame(size: saved.size, on: area)
            popups.follow(nil)
            XCTAssertEqual(controller.subtitlePanel.frame, fallback)
            let host = SubtitleOverlayFrame.Display(id: "display", frame: area)
            controller.displays = { [host, external] }
            controller.refreshEdgeLayout()
            popups.follow(EdgePopupLayout(anchor: edge, occupied: [area]))
            XCTAssertEqual(controller.subtitlePanel.frame, saved)
            XCTAssertEqual(controller.subtitlePanel.alphaValue, 1)
            XCTAssertEqual(SubtitleOverlayFrame.load(from: defaults), original)
        }
    }

    func testNoRoomDefersWithoutCancellingAndRestoresWhenHostDisappears() async throws {
        try withWindows(.left) { controller, popups, edge, _ in
            controller.text.input = "Draft"
            controller.show(.text)
            controller.show(.subtitles)
            let original = popups.translationFrames
            popups.follow(EdgePopupLayout(anchor: edge, occupied: [area]))
            XCTAssertTrue(popups.translationFrames.isEmpty)
            for panel in [controller.textPanel, controller.subtitlePanel] {
                XCTAssertEqual(panel.alphaValue, 0)
                XCTAssertTrue(panel.ignoresMouseEvents)
                XCTAssertFalse(panel.isKeyWindow)
                XCTAssertFalse(panel.canBecomeKey)
            }
            popups.follow(nil)
            XCTAssertEqual(popups.translationFrames, original)
            XCTAssertEqual(controller.text.input, "Draft")
            XCTAssertEqual(controller.subtitlePanel.frame.size, EdgeTranslationLayout.captionSize(setup: true))
            XCTAssertFalse(controller.textPanel.ignoresMouseEvents || controller.subtitlePanel.ignoresMouseEvents)
        }
    }

    func testLateTimerMovesTheReturnArrowInsideAndClosingRemovesItsReservation() async throws {
        try withWindows(.right) { controller, popups, edge, defaults in
            let saved = CGRect(x: area.minX + 808, y: area.minY + 410, width: 480, height: 176)
            SubtitleOverlayFrame.save(saved, among: controller.displays(), to: defaults)
            popups.follow(EdgePopupLayout(anchor: edge))
            controller.show(.subtitles)
            let scroll = controller.scroll
            scroll.setViewport(CGSize(width: 460, height: 120))
            scroll.geometry.record(.init(rows: [.init(id: UUID(), top: -100, bottom: 120)], height: 120))
            scroll.scroll(by: 50)
            let button = try XCTUnwrap(controller.returnPanel)
            let outside = button.frame
            XCTAssertTrue(popups.previewObstacles.contains(outside))
            let timer = CGRect(x: area.minX + 1290, y: area.minY + 434, width: 90, height: 32)
            XCTAssertTrue(timer.intersects(outside))
            popups.reserveFeedback([timer])
            XCTAssertTrue(controller.subtitlePresentation.subtitleReturnInside)
            XCTAssertFalse(button.isVisible)
            XCTAssertFalse(popups.previewObstacles.contains(outside))
            popups.reserveFeedback([])
            XCTAssertTrue(button.isVisible)
            XCTAssertTrue(popups.previewObstacles.contains(outside))
            controller.dismiss(.subtitles)
            XCTAssertFalse(popups.previewObstacles.contains(outside))
        }
    }
}
