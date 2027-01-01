import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeCaseDecisionTests: XCTestCase {
    func testBothDecisionsUseOneSlotByTheLightOnEveryEdgeAndYieldToRecording() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let frame = CGRect(x: IslandHoverPanelHitZone.leftHostReservation(compactWidth: 310), y: 0, width: 310, height: 38)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let state = AppState()
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
            var current: EdgePresentation?
            let view = IslandView(
                compactHeight: 38, edge: edge,
                onEdgeChange: { current = $0 }, appState: state,
                hoverHitBridge: IslandHoverHitBridge(), actions: .noOp, agentFlow: flow,
                displayPreferences: DisplayPreferences(defaults: defaults),
                hoverLayout: HoverLayoutStore(defaults: defaults)
            )
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(260))
                host.layoutSubtreeIfNeeded()
            }

            for allow in [true, false] {
                var decision = ApprovalFeedback(allow: allow)
                decision.phase = .holding
                state.caseDecision = decision
                try await settle()
                XCTAssertEqual(current?.showsRow, true)
                XCTAssertEqual(current?.boundaryInset, EdgeFanLayout.passiveInset)
                let row = try XCTUnwrap(current?.row(in: frame))
                XCTAssertEqual(row, CGRect(x: edge.opensRight ? frame.minX : frame.maxX - 70, y: 0, width: 70, height: 38))
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: row))
                host.cacheDisplay(in: row, to: image)
                let scale = CGFloat(image.pixelsWide) / row.width
                var mark = CGRect.null
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.6 else { continue }
                        let saturation = allow
                            ? color.greenComponent - max(color.redComponent, color.blueComponent)
                            : color.redComponent - max(color.greenComponent, color.blueComponent)
                        if saturation > 0.15 {
                            mark = mark.union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                }
                XCTAssertEqual(mark.midX / scale, row.width / 2, accuracy: 1)
                XCTAssertEqual(mark.midY / scale, row.height / 2, accuracy: 1)
                // The plain check spans 13 pt. The red ring spans 21 pt.
                XCTAssertEqual(mark.width / scale, allow ? 13 : 21, accuracy: 1)

                state.phase = .recording
                flow.dropPhaseChanged(.recording)
                try await settle()
                XCTAssertEqual(current?.fan?.voice, .dropVoice)
                XCTAssertEqual(current?.showsRow, false)
                state.phase = .idle
                flow.dropPhaseChanged(.idle)
                state.updateMeetingRecordingState(audioLevel: 0.2, duration: 123, paused: false)
                try await settle()
                XCTAssertEqual(current?.fan?.recording, true)
                XCTAssertEqual(current?.feedback.elapsed, "02:03")
                XCTAssertEqual(current?.showsRow, false)
                state.clearMeetingRecordingState()
            }
        }
    }
}
