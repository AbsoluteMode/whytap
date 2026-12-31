import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeModeReadoutTests: XCTestCase {
    func testModeReadoutComesFromTheChosenEdgeAndFitsNextToRecording() throws {
        let work = CGRect(x: -1480, y: -430, width: 1440, height: 812)
        let size = try XCTUnwrap(EdgeFeedback(mode: .smart).size)
        XCTAssertEqual(size, EdgeFeedback(mode: .fast).size)
        for side in [IslandPosition.left, .right, .bottom, .top] {
            let start = EdgeStatusSlide(side: side, progress: 0).offset
            XCTAssertEqual(EdgeStatusSlide(side: side, progress: 1).offset, .zero)
            XCTAssertEqual(side.horizontal ? start.width : start.height, 0)
            XCTAssertEqual(side.horizontal ? start.height : start.width, side == .top || side == .left ? -12 : 12)
            for fraction: CGFloat in [0, 0.1, 0.47, 0.5, 0.95, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let input = edge.inputLayout(in: work)
                for voice in [false, true] {
                    let layout = EdgePopupLayout(anchor: edge, voice: voice)
                    let frame = layout.place(size, in: work, kind: .status)
                    XCTAssertTrue(work.contains(frame))
                    let host = EdgeStatusSlide.panelFrame(for: frame, from: side)
                    XCTAssertTrue(host.contains(frame))
                    XCTAssertTrue(host.contains(frame.offsetBy(dx: start.width, dy: -start.height)))
                    if !voice {
                        let path = EdgeFeedbackPanel.travelFrame(for: frame, from: side)
                        XCTAssertFalse(path.intersects(layout.boundary(in: work, hitZone: false)))
                    }
                    XCTAssertEqual(host.midX, frame.midX)
                    XCTAssertEqual(host.midY, frame.midY)
                    if voice {
                        XCTAssertFalse(frame.intersects(input.ring))
                        XCTAssertFalse(frame.intersects(input.strip(width: input.maximumWidth)))
                    }
                }
            }
        }
    }

    func testARepeatReversesDismissalWithoutStealingFocusOrMovingThePanel() async throws {
        let panel = EdgeFeedbackPanel(protected: true)
        defer { panel.dismiss(animated: false); panel.close() }
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: try XCTUnwrap(EdgeFeedback(mode: .fast).size))
        panel.present(.init(mode: .fast), at: target, from: .right, reduced: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain)
        for mode in [TranscriptionMode.smart, .fast, .smart] {
            try await Task.sleep(for: .milliseconds(50))
            panel.present(.init(mode: mode), at: target, from: .right, reduced: false)
            XCTAssertEqual(panel.current.mode, mode)
            XCTAssertEqual(panel.frame, EdgeStatusSlide.panelFrame(for: target, from: .right))
            XCTAssertTrue(panel.isVisible)
        }
        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(30))
        panel.present(.init(mode: .fast), at: target, from: .right, reduced: false)
        try await Task.sleep(for: .milliseconds(205))
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.hiding)
        XCTAssertEqual(panel.current.mode, .fast)
        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(205))
        XCTAssertFalse(panel.isVisible)
        panel.present(.init(mode: .smart), at: target, from: .top, reduced: true)
        XCTAssertEqual(panel.current.mode, .smart)
        panel.dismiss(animated: false)
        XCTAssertFalse(panel.isVisible)
    }

    func testRenderModeReadout() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let work = CGRect(x: 0, y: 0, width: 370, height: 132)
        for (index, side) in [IslandPosition.left, .right, .bottom, .top].enumerated() {
            let anchor = EdgeAnchor(side: side, fraction: 0.5)
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: anchor, slots: [], in: work)
            let feedback = EdgeFeedback(mode: index.isMultiple(of: 2) ? .fast : .smart,
                                        elapsed: index == 2 ? "12:04" : nil)
            let frame = EdgePopupLayout(anchor: anchor).place(try XCTUnwrap(feedback.size), in: work, kind: .status)
            let view = ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.13, green: 0.21, blue: 0.36),
                                         Color(red: 0.36, green: 0.51, blue: 0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                EdgeFanView(model: model, flow: flow, meeting: state)
                EdgeFeedbackView(feedback: feedback)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: work.height - frame.midY)
            }
            try FeaturesFixture.render(view, size: work.size, dark: true,
                                       to: folder.appendingPathComponent("mode-\(side.rawValue).png"))
        }
    }
}
