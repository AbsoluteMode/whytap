import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeCaseDenialTests: XCTestCase {
    func testDeclineUsesOneSlotOnEitherEdgeAndYieldsToRecording() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let frame = CGRect(x: 300, y: 0, width: 310, height: 38)
        for side in [IslandPosition.left, .right] {
            let state = AppState()
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
            var current: EdgePresentation?
            let view = IslandView(
                compactHeight: 38, edge: EdgeAnchor(side: side, fraction: 0.5),
                onEdgeChange: { current = $0 }, appState: state,
                hoverHitBridge: IslandHoverHitBridge(), actions: .noOp, agentFlow: flow,
                displayPreferences: DisplayPreferences(defaults: defaults),
                hoverLayout: HoverLayoutStore(defaults: defaults)
            )
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 910, height: 671),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(260))
                host.layoutSubtreeIfNeeded()
            }

            state.caseDecision = ApprovalFeedback(allow: true)
            try await settle()
            XCTAssertEqual(current?.row(in: frame).width, 140)
            state.caseDecision = ApprovalFeedback(allow: false)
            try await settle()
            XCTAssertEqual(current?.showsRow, true)
            XCTAssertEqual(current?.row(in: frame),
                           CGRect(x: side == .left ? 300 : 540, y: 0, width: 70, height: 38))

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
        }
    }
}
