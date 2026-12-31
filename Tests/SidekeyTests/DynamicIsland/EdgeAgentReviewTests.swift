import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeAgentReviewTests: XCTestCase {
    func testCloseControlIsAboveTheLeftSideOfTheSpokenQuestion() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (side, fraction) in [(IslandPosition.left, 0.93), (.right, 0.1), (.top, 0.2), (.bottom, 0.8)] {
            let edge = EdgeAnchor(side: side, fraction: fraction)
            let response = AskResponseStore()
            let flow = IslandAgentFlowStore(responseStore: response, agentProviderBrand: { nil })
            let state = AppState()
            var current: EdgePresentation?
            let view = IslandView(
                compactHeight: 38, edge: edge, onEdgeChange: { current = $0 },
                appState: state, hoverHitBridge: IslandHoverHitBridge(), actions: .noOp, agentFlow: flow,
                displayPreferences: DisplayPreferences(defaults: defaults),
                hoverLayout: HoverLayoutStore(defaults: defaults)
            )
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }

            flow.agentPhaseChanged(.executing)
            await response.consume(AsyncStream { stream in
                stream.yield(.permissionRequest(id: "form", toolName: "mcp__whytap__" + AgentWorkCommand.macAction.name,
                    summary: "", inputJSON: #"{"Application":"Dia","Confirmation":"Send","action":"click","Control":"Submit","Question":"Отправить анкету?"}"#))
                stream.finish()
            })
            let prompt = try XCTUnwrap(response.actionablePermission)
            response.approvalKeys.present(prompt, flags: { [] }) { _ in XCTFail("Rendering is not a decision") }
            response.approvalKeys.spokenRequestID = prompt.id
            response.approvalKeys.voiceRequestID = prompt.id
            defer { response.approvalKeys.dismiss() }
            flow.refreshFromResponseStore()
            host.layoutSubtreeIfNeeded()
            for _ in 0..<60 where !response.approvalKeys.armed {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(response.approvalKeys.armed)
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            let presentation = try XCTUnwrap(current)
            XCTAssertTrue(presentation.showsRow)
            XCTAssertEqual(flow.visibleWing, .answerControls)
            let frame = NSRect(x: IslandHoverPanelHitZone.leftHostReservation(compactWidth: 310), y: host.isFlipped ? 0 : host.bounds.maxY - 38, width: 310, height: 38)
            let zones = IslandAgentHitZones(
                boundsSize: host.bounds.size, compactSize: frame.size,
                rightAgentZoneWidth: IslandFrameLayout.rightAgentZoneWidth,
                wingWidth: IslandFrameLayout.agentWingExtension(faceWidth: flow.visibleWingWidth),
                wingGap: IslandFrameLayout.agentWingGap,
                answerSize: CGSize(width: EdgeAnchor.answerWidth, height: 100),
                rowOffset: presentation.rowOffset
            )
            let row = presentation.row(in: frame)
            XCTAssertEqual(zones.answerRect.maxX, frame.maxX)
            XCTAssertEqual(row.minX, zones.answerRect.minX)
            XCTAssertEqual(row.maxX, zones.wingRect.minX)
            XCTAssertEqual(presentation.answerFootprint(zones.answerRect, at: edge), zones.answerRect)
            let hotspot = zones.answerCloseHotspot
            XCTAssertFalse(hotspot.intersects(zones.answerRect))
            XCTAssertFalse(hotspot.contains(CGPoint(x: frame.maxX - 30, y: hotspot.midY)))
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: frame))
            host.cacheDisplay(in: frame, to: image)
            var glyphs = CGRect.null
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.alphaComponent > 0.5, color.greenComponent > 0.6 else { continue }
                    glyphs = glyphs.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            XCTAssertFalse(glyphs.isNull)
            XCTAssertLessThan(glyphs.midX, CGFloat(image.pixelsWide) / 2, side.rawValue)
            let scale = CGFloat(image.pixelsWide) / frame.width
            XCTAssertTrue(hotspot.contains(CGPoint(x: frame.minX + glyphs.midX / scale, y: hotspot.midY)))
            if let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] {
                let rect = NSRect(x: 275, y: host.isFlipped ? 0 : host.bounds.maxY - 220, width: 360, height: 220)
                let capture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: capture)
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try XCTUnwrap(capture.representation(using: .png, properties: [:]))
                    .write(to: folder.appendingPathComponent("agent-review-\(side.rawValue).png"))
            }
        }
    }
}
