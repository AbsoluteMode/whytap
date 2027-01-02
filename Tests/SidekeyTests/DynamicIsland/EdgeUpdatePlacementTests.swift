import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeUpdatePlacementTests: XCTestCase {
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]
    private let area = CGRect(x: -1728, y: -240, width: 1728, height: 1084)

    private func place(_ anchor: EdgeAnchor, in screen: CGRect,
                       stage: IslandUpdateAvailablePillStage = .available,
                       occupied: [CGRect] = [], voice: Bool = false) -> (face: CGRect, footprint: CGRect) {
        let update = IslandUpdateGeometry(stage: stage, edge: anchor.side)
        let indicator = EdgeFanStatus(permitsHover: false, recording: true, dimmed: false,
                                      voice: voice ? .dropVoice : nil, indicatorOnly: true)
        let presentation = EdgePresentation(fan: nil, showsIsland: true, wide: false,
            leading: anchor.opensRight, indicator: indicator, update: update)
        let layout = EdgeCommandLayout(anchor: anchor, in: screen, compact: anchor.compactFrame(in: screen),
            presentation: presentation, bandHeight: 0, wingWidth: 0, answerSize: .zero, occupied: occupied)
        XCTAssertEqual(presentation.row(in: layout.compact), layout.row)
        return (layout.row, update.footprint(in: layout.row))
    }

    func testDownloadTracksTheVisibleLightAndFlipsAtTheTopCorner() {
        for side in sides {
            for fraction: CGFloat in [0, 0.5, 0.927, 0.9653626614391144, 1] {
                let anchor = EdgeAnchor(side: side, fraction: fraction)
                let fan = EdgeFanLayout(anchor: anchor, slots: [], in: area)
                let light = fan.rect(.orb, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                let face = place(anchor, in: area).face
                XCTAssertEqual(face.size, CGSize(width: 32, height: 32))
                if side.horizontal {
                    XCTAssertEqual(face.midX, max(area.minX + 45, light.midX))
                    XCTAssertEqual(side == .top ? light.minY - face.maxY : face.minY - light.maxY, 12)
                } else {
                    XCTAssertEqual(side == .left ? face.minX : face.maxX, side == .left ? light.minX : light.maxX)
                    XCTAssertEqual(fraction > 0.95 ? light.minY - face.maxY : face.minY - light.maxY, 6)
                    let update = IslandUpdateGeometry(stage: .available, edge: side)
                    let close = update.close(in: face)
                    XCTAssertEqual(side == .left ? close.minX - face.maxX : face.minX - close.maxX, 5)
                    let center = CGPoint(x: close.midX, y: close.midY)
                    XCTAssertNil(update.hover(at: center, in: face, revealed: false))
                    XCTAssertEqual(update.hover(at: center, in: face, revealed: true), .button(.skip))
                }
            }
        }
    }

    func testFlipAtLastPointOfSpaceAndWhenAPanelBlocksTheUpperEnd() {
        for side in [IslandPosition.left, .right] {
            // 2 pt screen inset + 32 pt button + 6 pt gap + half the light.
            let exact = EdgeAnchor(side: side, fraction: (area.height - 55) / area.height)
            let upper = place(exact, in: area)
            XCTAssertEqual(upper.face.maxY, area.maxY - 2)
            let tighter = EdgeAnchor(side: side, fraction: (area.height - 54) / area.height)
            let lower = place(tighter, in: area)
            XCTAssertEqual(lower.face.maxY, tighter.orbCenter(in: area).y - 21)
            XCTAssertEqual(upper.face.minX, lower.face.minX)
            let occupied = place(exact, in: area, occupied: [upper.footprint])
            XCTAssertEqual(occupied.face.maxY, exact.orbCenter(in: area).y - 21)
            XCTAssertEqual(occupied.face.minX, upper.face.minX)
        }
    }

    func testHoverAndDownloadReserveTheSameSpaceClearOfStopAndActiveRing() throws {
        let small = CGRect(x: -320, y: 40, width: 320, height: 300)
        for side in sides {
            for fraction: CGFloat in [0, 0.1, 0.5, 0.9, 1] {
                let anchor = EdgeAnchor(side: side, fraction: fraction)
                let icon = place(anchor, in: small)
                let spinner = place(anchor, in: small, stage: .downloading)
                XCTAssertEqual(icon.face, spinner.face)
                XCTAssertEqual(icon.footprint, spinner.footprint)
                let close = IslandUpdateGeometry(stage: .available, edge: side).close(in: icon.face)
                XCTAssertTrue(icon.footprint.contains(close))
                XCTAssertTrue(small.contains(icon.footprint))
                let stack = EdgePopupLayout(anchor: anchor, occupied: [icon.footprint])
                let timer = try XCTUnwrap(EdgeReadoutPlacement(.init(elapsed: "12:48"), layout: stack, area: small).meeting)
                XCTAssertTrue(small.contains(timer))
                XCTAssertFalse(timer.intersects(icon.footprint))
                let busy = place(anchor, in: small, voice: true)
                XCTAssertFalse(busy.footprint.intersects(anchor.inputLayout(in: small).ring))
            }
        }
    }

    func testDetachedPanelCannotDisplaceIconOntoEdgeTrigger() {
        for side in sides {
            let anchor = EdgeAnchor(side: side, fraction: 0.5)
            let occupied = place(anchor, in: area).footprint
            let displaced = place(anchor, in: area, occupied: [occupied]).footprint
            let orb = anchor.orbCenter(in: area)
            let trigger = CGRect(origin: orb, size: .zero).insetBy(dx: -17, dy: -17)
            XCTAssertTrue(area.contains(displaced))
            XCTAssertFalse(displaced.intersects(occupied))
            XCTAssertFalse(displaced.intersects(trigger))
        }
    }
}
