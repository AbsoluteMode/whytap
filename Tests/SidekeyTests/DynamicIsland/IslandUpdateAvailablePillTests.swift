import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class IslandUpdateAvailablePillTests: XCTestCase {
    typealias Action = IslandHoverHitTargetID.UpdateAction

    func testCornerOnlyOwnsDiscAndVisibleFaceOwnsRest() {
        for mirrored in [false, true] {
            for stage in [IslandUpdateAvailablePillStage.available, .readyToInstall, .downloading] {
                let layout = IslandUpdateGeometry(stage: stage, mirrored: mirrored)
                let face = CGRect(x: 50, y: 5, width: layout.width, height: layout.height)
                let primary: Action? = stage == .available ? .download : stage == .readyToInstall ? .install : nil
                XCTAssertEqual(layout.action(at: CGPoint(x: face.midX, y: face.midY), in: face), primary)
                XCTAssertNil(layout.action(at: face.origin, in: face))
                let disc = layout.close(in: face)
                if stage == .downloading {
                    XCTAssertTrue(disc.isNull)
                    continue
                }
                if stage == .available {
                    XCTAssertEqual(disc.midX - face.midX, mirrored ? 32 : -32)
                    XCTAssertEqual(disc.midY, face.midY)
                    XCTAssertEqual(disc.width, 22)
                    XCTAssertFalse(face.intersects(disc))
                    let center = CGPoint(x: disc.midX, y: disc.midY)
                    let gap = CGPoint(x: (face.midX + disc.midX) / 2 + (mirrored ? 2 : -2), y: face.midY)
                    XCTAssertNil(layout.hover(at: center, in: face, revealed: false))
                    XCTAssertNil(layout.hover(at: gap, in: face, revealed: false))
                    XCTAssertEqual(layout.hover(at: gap, in: face, revealed: true), .gap)
                    XCTAssertNil(layout.action(at: gap, in: face))
                    XCTAssertEqual(layout.hover(at: center, in: face, revealed: true), .button(.skip))
                    XCTAssertNil(layout.hover(at: .zero, in: face, revealed: true))
                    continue
                }
                XCTAssertEqual(disc.midX - face.midX, mirrored ? -39 : 39)
                XCTAssertEqual(disc.midY - face.midY, 13)
                XCTAssertEqual(disc.width, 22)
                let labelWidth = (stage.primaryLabel as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold)
                ]).width
                XCTAssertLessThan(labelWidth / 2, abs(disc.midX - face.midX) - disc.width / 2)
                let overlap = CGPoint(x: disc.midX + (mirrored ? 5 : -5), y: disc.midY - 3)
                XCTAssertTrue(IslandUpdateGeometry.contains(overlap, in: face))
                XCTAssertEqual(layout.action(at: overlap, in: face), .later)
                XCTAssertNil(layout.action(at: .init(x: disc.midX, y: disc.maxY + 1), in: face))
            }
        }
    }

    func testCloseAndStopFitTogetherAtEveryEdge() throws {
        for width in [320, 640, 1024, 1280, 1440] {
            let area = CGRect(x: -width, y: 40, width: width, height: width > 700 ? 640 : 300)
            for side in [IslandPosition.left, .right, .top, .bottom] {
                for fraction in [0.02, 0.2, 0.5, 0.85, 0.98] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    let update = IslandUpdateGeometry(stage: .readyToInstall, mirrored: side == .left)
                    let light = EdgeFanStatus(permitsHover: false, recording: true, dimmed: false, indicatorOnly: true)
                    let presentation = EdgePresentation(fan: nil, showsIsland: true, wide: false,
                        leading: anchor.opensRight, indicator: light, update: update)
                    let placement = EdgeCommandLayout(anchor: anchor, in: area, compact: anchor.compactFrame(in: area),
                        presentation: presentation, bandHeight: 0, wingWidth: 0, answerSize: .zero)
                    let face = placement.row
                    let close = update.close(in: face)
                    var stack = EdgePopupLayout(anchor: anchor)
                    stack.occupied = [face, close]
                    let timer = try XCTUnwrap(EdgeReadoutPlacement(.init(elapsed: "12:48"), layout: stack, area: area).meeting)
                    XCTAssertEqual(presentation.row(in: placement.compact), face)
                    XCTAssertTrue(area.contains(face.union(close)) && area.contains(timer))
                    XCTAssertFalse(face.intersects(timer) || close.intersects(timer))
                }
            }
        }
    }

    func testStageAndActivityChangesCancelHeldPressAndKeepLater() throws {
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(false)
        bridge.setContext("fixture")
        var calls = [Action]()
        func content(_ stage: IslandUpdateAvailablePillStage, blocked: Bool = false) -> some View {
            IslandUpdateAvailablePill(displayVersion: "3.0.0", geometry: .init(stage: stage, mirrored: false),
                onDownload: { calls.append(.download) }, onSkip: { calls.append(.skip) },
                onInstall: { calls.append(.install) }, onLater: { calls.append(.later) },
                restartDeferralReason: blocked ? "Finish recording." : nil, hitBridge: bridge)
                .frame(width: 88, height: 38, alignment: .top)
                .frame(width: 154, height: 80, alignment: .top)
        }
        let host = NSHostingView(rootView: content(.available))
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 154, height: 80),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host.sizingOptions = []
        window.contentView = host
        defer { window.close() }
        host.frame = NSRect(x: 0, y: 0, width: 154, height: 80)
        func settle() {
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
        func down(_ p: CGPoint) -> Bool { bridge.mouseDown(at: p, in: window, allowed: false, compact: .update) }
        func up(_ p: CGPoint) { bridge.mouseUp(at: p, in: window, allowed: false, compact: .update) }
        settle()
        let face = CGPoint(x: 77, y: 56)
        let corner = CGPoint(x: 112, y: 66)
        XCTAssertTrue(down(face))
        host.rootView = content(.readyToInstall)
        settle()
        up(face)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(down(face))
        host.rootView = content(.readyToInstall, blocked: true)
        settle()
        up(face)
        XCTAssertFalse(down(face))
        XCTAssertTrue(down(corner))
        up(corner)
        XCTAssertEqual(calls, [.later])
        host.rootView = content(.readyToInstall)
        settle()
        XCTAssertTrue(down(face))
        up(face)
        XCTAssertEqual(calls, [.later, .install])

        XCTAssertTrue(down(face))
        host.rootView = content(.readyToInstall, blocked: true)
        settle()
        host.rootView = content(.readyToInstall)
        settle()
        up(face)
        XCTAssertEqual(calls, [.later, .install], "A brief deferral must cancel a held Restart")

        XCTAssertTrue(down(corner))
        host.rootView = content(.readyToInstall, blocked: true)
        settle()
        up(corner)
        XCTAssertEqual(calls, [.later, .install, .later], "The separate Later action stays available")

        host.rootView = content(.downloading)
        settle()
        XCTAssertFalse(down(face))
        XCTAssertFalse(down(corner))
    }
}
