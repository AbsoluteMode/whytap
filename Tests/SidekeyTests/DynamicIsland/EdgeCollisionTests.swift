import AppKit
import XCTest
@testable import Sidekey

/// Exercise the coordinator with real, unshown panels. Only the screen and
/// window dimensions are synthetic. In particular, never use the live hub.
@MainActor
final class EdgeCollisionTests: XCTestCase {
    private typealias Mode = TranslationWindowController.Mode

    private func coordinator(_ edge: EdgeAnchor, _ area: CGRect) -> EdgePopupCoordinator {
        var display = IslandScreenDescriptor(uuid: "test", frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                            auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        display.edge = edge
        return EdgePopupCoordinator(screen: { display }, publish: { _, _ in })
    }

    private func panel(_ frame: CGRect) -> NSPanel {
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private func present(_ window: NSPanel, mode: Mode, frame: CGRect, in area: CGRect,
                         edge: EdgeAnchor, coordinator: EdgePopupCoordinator) -> EdgeTranslationPanels {
        let panels = EdgeTranslationPanels(ring: EdgeTranslationRing(), popups: coordinator)
        panels.anchorOverride = { edge }
        window.minSize = mode == .text ? CGSize(width: 360, height: 84) : SubtitleOverlayFrame.minimumSize
        let actual = panels.frame(for: mode, proposed: frame, opening: true, screen: area, other: nil, restored: true)
        window.setFrame(actual, display: false)
        panels.willShow(window, mode: mode, opening: true)
        return panels
    }

    func testCloseTargetAndTranslationInBothOrdersOnEverySide() throws {
        let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let size = CGSize(width: EdgeAnchor.answerWidth, height: 180)
            let card = edge.answerFrame(size, in: area, expanded: false, voice: false)
            // A full text editor cannot fit between a left Edge and its
            // answer. Also exercise an obstacle touching just that close.
            if side == .left {
                let obstacle = CGRect(x: card.minX - 28, y: card.maxY - 24, width: 20, height: 20)
                XCTAssertTrue(area.contains(obstacle))
                XCTAssertFalse(card.intersects(obstacle))
                XCTAssertTrue(edge.answerFootprint(card).intersects(obstacle))
                let moved = edge.answerFrame(size, in: area, expanded: false, voice: false, occupied: [obstacle])
                XCTAssertFalse(edge.answerFootprint(moved).intersects(obstacle))
            }
            let frame = CGRect(x: max(area.minX + 68, card.minX - 472),
                               y: min(card.maxY - 76, area.maxY - 84), width: 460, height: 84)
            XCTAssertTrue(area.contains(frame))
            if side != .left { XCTAssertFalse(card.intersects(frame)) }
            XCTAssertTrue(edge.answerFootprint(card).intersects(frame))
            for first in [true, false] {
                let popups = coordinator(edge, area)
                let window = panel(frame)
                defer { window.close() }
                var panels: EdgeTranslationPanels?
                func show() {
                    panels = present(window, mode: .text, frame: frame, in: area, edge: edge, coordinator: popups)
                }
                if first { show() }
                let answer = edge.answerFrame(size, in: area, expanded: false, voice: false,
                                              occupied: popups.hostObstacles)
                let footprint = edge.answerFootprint(answer)
                popups.follow(EdgePopupLayout(anchor: edge, answerClose: true, occupied: [footprint]))
                if !first { show() }
                XCTAssertTrue(area.contains(footprint))
                XCTAssertFalse(footprint.intersects(try XCTUnwrap(popups.translationFrames.first)))
                panels?.hidden(window, mode: .text)
            }
        }
    }

    func testNarrowHistoryAndLongAnswerReflowTheEditorInBothOrders() throws {
        let area = CGRect(x: -30000, y: -30000, width: 1024, height: 768)
        let edge = EdgeAnchor(side: .left, fraction: 0.5)
        let frame = CGRect(x: area.minX + 68, y: area.minY + 342, width: 460, height: 84)
        for first in [true, false] {
            let popups = coordinator(edge, area)
            let window = panel(frame)
            defer { window.close() }
            var panels: EdgeTranslationPanels?
            func show() {
                panels = present(window, mode: .text, frame: frame, in: area, edge: edge, coordinator: popups)
            }
            if first { show() }
            let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                    drawerOpen: true, command: .clipboard)
            let command = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                presentation: EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: true),
                bandHeight: 312, wingWidth: 0, answerSize: CGSize(width: 292, height: 456),
                occupied: popups.hostObstacles)
            let occupied = [command.drawer, edge.answerFootprint(command.answer)]
            XCTAssertFalse(occupied[0].intersects(occupied[1]))
            let layout = EdgePopupLayout(anchor: edge, answerRing: true, occupied: occupied)
            popups.follow(layout)
            if !first { show() }
            let moved = try XCTUnwrap(popups.translationFrames.first)
            XCTAssertTrue(area.contains(moved))
            for rect in occupied {
                XCTAssertTrue(area.contains(rect))
                XCTAssertFalse(rect.intersects(moved))
            }
            popups.follow(layout)
            XCTAssertEqual(window.frame, moved)
            popups.follow(nil)
            XCTAssertEqual(window.frame, frame)
            panels?.hidden(window, mode: .text)
        }
    }

    func testTallApprovalReflowsResizedCaptionsAndRestoresWithoutDrift() throws {
        let area = CGRect(x: -30000, y: -30000, width: 1280, height: 720)
        let edge = EdgeAnchor(side: .left, fraction: 0.5)
        let frame = CGRect(x: area.minX + 260, y: area.minY + 265, width: 760, height: 190)
        for first in [true, false] {
            let popups = coordinator(edge, area)
            let captions = panel(frame)
            let approval = panel(.zero)
            defer { captions.close(); approval.close() }
            popups.follow(EdgePopupLayout(anchor: edge, answerRing: true))
            var panels: EdgeTranslationPanels?
            func show() {
                panels = present(captions, mode: .subtitles, frame: frame, in: area, edge: edge, coordinator: popups)
            }
            if first { show() }
            popups.position(approval, for: .approval, size: CGSize(width: 310, height: 360))
            if !first { show() }
            let placed = try XCTUnwrap(popups.translationFrames.first)
            XCTAssertFalse(approval.frame.intersects(placed))
            XCTAssertTrue(area.contains(approval.frame))
            XCTAssertTrue(area.contains(placed))
            popups.remove(approval, for: .approval)
            XCTAssertEqual(captions.frame, frame)
            panels?.hidden(captions, mode: .subtitles)
            XCTAssertTrue(popups.translationFrames.isEmpty)
        }
    }

    func testTightFitAndNoSlotAreDistinguished() {
        let area = CGRect(x: 0, y: 0, width: 300, height: 100)
        let left = CGRect(x: 0, y: 0, width: 100, height: 100)
        let target = left.offsetBy(dx: 100, dy: 0)
        let right = left.offsetBy(dx: 200, dy: 0)
        XCTAssertEqual(EdgePopupLayout.freeFrame(near: left, in: area, avoiding: [left, right]), target)
        XCTAssertNil(EdgePopupLayout.freeFrame(near: target, in: area, avoiding: [area]))
    }
}

extension EdgeCollisionTests {
    func testBothOpeningOrdersAcrossThePerimeter() throws {
        let window = panel(.zero)
        defer { window.close() }
        for (width, height) in [(1440, 900), (1280, 720), (1024, 600), (800, 560), (800, 1200)] {
            let area = CGRect(x: -30000, y: -30000, width: width, height: height)
            for side in [IslandPosition.left, .right, .top, .bottom] {
                for fraction: CGFloat in [0, 0.05, 0.25, 0.47, 0.5, 0.75, 0.84, 0.95, 1] {
                    let edge = EdgeAnchor(side: side, fraction: fraction)
                    let input = edge.inputLayout(in: area)
                    let field = AgentAttachmentStrip.adjustedField(input.composer, in: area)
                    let image = AgentAttachmentStrip.placement(width: 66, field: field, ring: input.ring, in: area)
                    let fan = EdgeFanLayout(anchor: edge, slots: HoverLayoutStore.defaultSlots, in: area,
                                            search: EdgeFanSearch(savedOffset: 0))
                    let menu = fan.menuBounds.offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                    let hosts = [
                        EdgePopupLayout(anchor: edge, voice: true),
                        EdgePopupLayout(anchor: edge, voice: true, occupied: [field, image]),
                        EdgePopupLayout(anchor: edge, expanded: true, expandedBounds: menu)
                    ]
                    for mode in [Mode.text, .subtitles] {
                        let size = mode == .text ? EdgeTranslationLayout.editorSize
                            : EdgeTranslationLayout.captionSize(setup: false)
                        let original = EdgeTranslationLayout.frame(for: mode, proposed: CGRect(origin: .zero, size: size),
                                                                   in: area, anchor: edge, other: nil)
                        let popups = coordinator(edge, area)
                        for host in hosts {
                            for first in [true, false] {
                                if !first { popups.follow(host) }
                                let panels = present(window, mode: mode, frame: original, in: area,
                                                     edge: edge, coordinator: popups)
                                if first { popups.follow(host) }
                                let frames = popups.translationFrames
                                let obstacles = host.obstacles(in: area)
                                let context = "\(mode) \(side) \(fraction) \(area.size) translation first \(first)"
                                for rect in frames {
                                    XCTAssertTrue(area.contains(rect), context)
                                    XCTAssertFalse(obstacles.contains(where: rect.intersects), context)
                                }
                                if frames.isEmpty {
                                    let minimum = CGRect(origin: original.origin, size: window.minSize)
                                    XCTAssertNil(EdgePopupLayout.freeFrame(near: minimum, in: area, avoiding: obstacles), context)
                                }
                                popups.follow(nil)
                                XCTAssertEqual(window.frame, original, context)
                                XCTAssertEqual(window.alphaValue, 1, context)
                                panels.hidden(window, mode: mode)
                            }
                        }
                    }
                }
            }
        }
    }
}

extension EdgeCollisionTests {
    func testFullScreenRestoresTheLaterRequestWithoutTakingClicksOrSwappingPriority() {
        let area = CGRect(x: -24000, y: -24000, width: 800, height: 560)
        let edge = EdgeAnchor(side: .left, fraction: 0.5)
        let popups = coordinator(edge, area)
        let size = CGSize(width: 380, height: 260)
        let first = panel(CGRect(origin: area.origin, size: size))
        let second = panel(first.frame)
        defer { first.close(); second.close() }
        let covered = CGRect(x: area.minX + 400, y: area.minY, width: 400, height: 560)
        let lower = CGRect(x: area.minX, y: area.minY, width: 400, height: 300)
        for firstArrivesLast in [false, true] {
            popups.follow(EdgePopupLayout(anchor: edge, occupied: [covered, lower]))
            if firstArrivesLast { popups.position(second, for: .copied, size: size) }
            popups.position(first, for: .approval, size: size)
            if !firstArrivesLast { popups.position(second, for: .copied, size: size) }
            XCTAssertEqual(first.contentView?.isHidden, false)
            XCTAssertEqual(second.contentView?.isHidden, true)
            XCTAssertTrue(second.ignoresMouseEvents)
            popups.follow(EdgePopupLayout(anchor: edge))
            XCTAssertFalse(first.frame.intersects(second.frame))
            XCTAssertEqual(second.contentView?.isHidden, false)
            XCTAssertFalse(second.ignoresMouseEvents)
            popups.remove(first, for: .approval)
            popups.remove(second, for: .copied)
        }
    }
}
