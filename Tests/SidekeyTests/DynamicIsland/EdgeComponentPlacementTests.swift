import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeComponentPlacementTests: XCTestCase {
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]

    private func gap(from source: CGRect, to face: CGRect, on side: IslandPosition) -> CGFloat {
        switch side {
        case .left: face.minX - source.maxX
        case .right: source.minX - face.maxX
        case .top: source.minY - face.maxY
        case .bottom: face.minY - source.maxY
        }
    }

    func testRequestsUseThePaintedLightOrRingWithoutAnInvisibleVoiceLane() {
        let area = CGRect(x: -1512, y: 80, width: 1512, height: 900)
        let size = CGSize(width: 310, height: 104)
        for side in sides {
            for fraction: CGFloat in [0, 0.47, 0.5, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let fan = EdgeFanLayout(anchor: edge, slots: [], in: area)
                let light = fan.rect(.orb, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                var layout = EdgePopupLayout(anchor: edge)
                for kind in [EdgePopupLayout.Kind.request, .notification, .status] {
                    let frame = layout.place(size, in: area, kind: kind)
                    XCTAssertEqual(gap(from: light, to: frame, on: side), 12)
                    XCTAssertFalse(layout.boundary(in: area).intersects(frame))
                }
                layout.indicatorVoice = true
                let ring = edge.inputLayout(in: area).ring
                XCTAssertEqual(layout.obstacles(in: area), [ring])
                XCTAssertEqual(gap(from: ring, to: layout.place(size, in: area, kind: .request), on: side), 12)
            }
        }
    }

    func testFailureAtEveryEdgeAloneAndAboveAnAnswer() async throws {
        for side in sides {
            try await checkFailure(at: EdgeAnchor(side: side, fraction: 0.47))
        }
    }

    private func checkFailure(at edge: EdgeAnchor) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, dropProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        var current: EdgePresentation?
        var height: CGFloat = 0
        let view = IslandView(compactHeight: 38, edge: edge, onEdgeChange: { current = $0 },
            appState: state, hoverHitBridge: bridge, onAgentAnswerHeightChange: { height = $0; state.agentAnswerCardHeight = ceil($0) },
            actions: .noOp, agentFlow: flow, displayPreferences: DisplayPreferences(defaults: defaults),
            hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000,
            width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        for withAnswer in [false, true] {
            if withAnswer {
                await response.consume(AsyncStream { stream in
                    stream.yield(.finalAnswer(text: "Meeting notes are ready."))
                    stream.yield(.done(sources: []))
                    stream.finish()
                })
                flow.refreshFromResponseStore()
                XCTAssertTrue(flow.answerPanelVisible)
            }
            state.phase = .recording
            flow.dropPhaseChanged(.recording)
            try await Task.sleep(for: .milliseconds(270))
            state.phase = .deliveryFailed
            flow.dropPhaseChanged(.deliveryFailed, failureMessage: "Smart failed")
            try await Task.sleep(for: .milliseconds(560))
            host.layoutSubtreeIfNeeded()
            let presentation = try XCTUnwrap(current)
            let face = try XCTUnwrap(bridge.regionFrame(.deliveryFailure, in: window))
            let close = try XCTUnwrap(bridge.targetFrame(.init(deliveryFailure: .dismiss), in: window))
            let retry = try XCTUnwrap(bridge.targetFrame(.init(deliveryFailure: .retry), in: window))
            XCTAssertLessThan(close.maxX, retry.minX)
            let compact = IslandHoverPanelHitZone.compact(in: host.bounds, size: CGSize(width: 310, height: 38))
            let answer = withAnswer ? CGSize(width: EdgeAnchor.answerWidth, height: ceil(height)) : .zero
            if withAnswer { XCTAssertGreaterThan(height, 0) }
            let wing = IslandFrameLayout.agentWingExtension(faceWidth: flow.visibleWingWidth)
            for fraction: CGFloat in [0, 0.47, 0.5, 1] {
                let anchor = EdgeAnchor(side: edge.side, fraction: fraction)
                let area = CGRect(x: -1520.5, y: -323.5, width: 1440, height: 900)
                let layout = EdgeCommandLayout(anchor: anchor, in: area, compact: anchor.compactFrame(in: area),
                    presentation: presentation, bandHeight: 0, wingWidth: wing, answerSize: answer)
                let visible = face.offsetBy(dx: layout.compact.minX - compact.minX, dy: layout.compact.minY - compact.minY)
                XCTAssertEqual(visible.minX, layout.row.minX, accuracy: 0.5)
                XCTAssertEqual(visible.maxX, layout.row.maxX, accuracy: 0.5)
                XCTAssertEqual(visible.midY, layout.row.midY, accuracy: 0.5)
                let fan = EdgeFanLayout(anchor: anchor, slots: [], in: area)
                let light = fan.rect(.orb, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                let group = visible.union(anchor.answerFootprint(layout.answer))
                XCTAssertTrue(area.contains(group))
                XCTAssertEqual(gap(from: light, to: group, on: edge.side), 12, accuracy: 0.5, "\(anchor)")
                XCTAssertEqual(gap(from: light, to: visible, on: edge.side), 12, accuracy: 0.5, "\(anchor)")
                if withAnswer {
                    let zones = IslandAgentHitZones(boundsSize: host.bounds.size, compactSize: compact.size,
                        rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth, wingWidth: wing,
                        wingGap: IslandFrameLayout.agentWingGap, answerSize: answer, rowOffset: presentation.rowOffset)
                    XCTAssertTrue(zones.wingRect.contains(CGPoint(x: retry.midX, y: retry.midY)))
                    XCTAssertFalse(zones.answerRect.intersects(face))
                    XCTAssertEqual(zones.answerRect.offsetBy(dx: layout.compact.minX - compact.minX,
                        dy: layout.compact.minY - compact.minY), layout.answer)
                }
                if fraction == edge.fraction, let directory = FeaturesFixture.renderDirectory {
                    let model = EdgeFanModel()
                    model.layout = fan
                    model.status = try XCTUnwrap(presentation.displayedFan)
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let image = NSImage(size: host.bounds.size)
                    image.addRepresentation(bitmap)
                    let scene = ZStack(alignment: .topLeading) {
                        Color(white: 0.72)
                        EdgeFanView(model: model, flow: flow, meeting: state)
                            .position(x: fan.frame.midX - area.minX, y: area.maxY - fan.frame.midY)
                        Image(nsImage: image)
                            .position(x: layout.compact.minX - compact.minX + host.bounds.midX - area.minX,
                                      y: area.maxY - layout.compact.maxY + host.bounds.midY)
                    }
                    let name = "smart-\(edge.side.rawValue)" + (withAnswer ? "-answer" : "")
                    try FeaturesFixture.render(scene, size: area.size, dark: true,
                        to: directory.appendingPathComponent(name + ".png"), settle: 0.4)
                }
            }
        }
    }
}
