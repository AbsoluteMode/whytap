import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AgentActionDetailViewTests: XCTestCase {
    private let examples = [
        AgentActionDetail(tool: .vocab, line: "Vocab + lumi", label: "+ lumi"),
        AgentActionDetail(tool: .filler, line: "Filler − значит", label: "− значит"),
        AgentActionDetail(tool: .tasks, line: "To Do + Заказать билеты", label: "+ Заказать билеты")
    ]

    func testSavedValueFitsOneLineBesideTheCheckOrOnItsOwn() throws {
        XCTAssertNil(EdgeFeedback().size)
        let title = String(repeating: "Ж", count: 80)
        let long = AgentActionDetail(tool: .tasks, line: "To Do + " + title, label: "+ " + title)
        XCTAssertEqual(EdgeFeedback(actionDetail: long).size, CGSize(width: 7 + 15 + 6 + 170 + 7, height: 32))
        for detail in examples + [long] {
            let separate = try XCTUnwrap(EdgeFeedback(actionDetail: detail).size)
            let inline = try XCTUnwrap(EdgeFeedback(actionDetail: detail, actionCompleted: true).size)
            XCTAssertEqual(inline.width, separate.width + 24 + 8)
            XCTAssertEqual(inline.height, 32)
            let rendered = try XCTUnwrap(ImageRenderer(content: AgentActionDetailView(detail: detail)).cgImage)
            XCTAssertEqual(CGFloat(rendered.width), separate.width - 14)
            XCTAssertLessThanOrEqual(rendered.height, 32)
        }
    }

    private func frames(_ feedback: EdgeFeedback, at edge: EdgeAnchor, in area: CGRect) throws -> (CGRect, CGRect) {
        var layout = EdgePopupLayout(anchor: edge)
        var wing = CGRect.null
        if !feedback.actionCompleted {
            let indicator = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, indicatorOnly: true)
            let presentation = EdgePresentation(fan: nil, showsIsland: true, wide: false, leading: false,
                                                indicator: indicator, markOnly: true)
            wing = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                                     presentation: presentation, bandHeight: 0, wingWidth: 0, answerSize: .zero).row
            layout.occupied.append(wing)
            layout.actionCheck = wing
        }
        let placement = EdgeReadoutPlacement(feedback, layout: layout, area: area)
        let status = try XCTUnwrap(placement.status(in: area, avoiding: nil))
        XCTAssertTrue(area.contains(status))
        XCTAssertFalse(status.intersects(wing))
        XCTAssertFalse(status.intersects(layout.boundary(in: area, hitZone: false)))
        return (wing, status)
    }

    func testReadoutClearsTheCheckAtEveryScreenEdge() throws {
        let area = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            for fraction: CGFloat in [0, 0.5, 1] {
                let (check, status) = try frames(EdgeFeedback(actionDetail: examples[2]), at: .init(side: side, fraction: fraction), in: area)
                if fraction == 0.5, side == .left || side == .right {
                    XCTAssertEqual(status.midY, check.midY)
                    XCTAssertEqual(side == .left ? status.minX - check.maxX : check.minX - status.maxX, EdgeInputLayout.gap)
                }
            }
        }
    }

    func testRenderActionDetails() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_AGENT_FEEDBACK_PREVIEWS"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let area = CGRect(x: 0, y: 0, width: 400, height: 180)
        for detail in examples {
            for inline in [false, true] {
                let feedback = EdgeFeedback(actionDetail: detail, actionCompleted: inline)
                let (wing, status) = try frames(feedback, at: EdgeAnchor(side: .left, fraction: 0.5), in: area)
                let bounds = status.union(wing).insetBy(dx: -14, dy: -14)
                let view = ZStack(alignment: .topLeading) {
                    if !wing.isNull {
                        IslandAgentWingView(wing: .actionCompleted, faceWidth: wing.width,
                                            activityLabel: "", height: wing.height, onComposingFocusChange: { _ in })
                            .background { ConfirmationSurface(radius: wing.height / 2) }
                            .position(x: wing.midX - bounds.minX, y: bounds.maxY - wing.midY)
                    }
                    EdgeFeedbackView(feedback: feedback)
                        .frame(width: status.width, height: status.height)
                        .position(x: status.midX - bounds.minX, y: bounds.maxY - status.midY)
                }
                .frame(width: bounds.width, height: bounds.height)
                .background(Color(red: 0.16, green: 0.24, blue: 0.37))
                let file = detail.tool.rawValue + (inline ? "-inline.png" : "-wing.png")
                try FeaturesFixture.render(view, size: bounds.size, dark: true, to: directory.appendingPathComponent(file))
            }
        }
    }
}
