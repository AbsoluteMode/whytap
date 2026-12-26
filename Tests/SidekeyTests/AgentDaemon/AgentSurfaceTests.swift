import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AgentSurfaceTests: XCTestCase {
    private func render<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let result = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(result.width, Int(width * 2), accuracy: 2)
        XCTAssertEqual(result.height, Int(height * 2), accuracy: 2)
        guard let directory = ProcessInfo.processInfo.environment["WHYTAP_AGENT_FIXTURES"] else { return }
        let bytes = try XCTUnwrap(NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]))
        try bytes.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }

    #if DEBUG
    func testLiveLaunchIsReachableInEmptyAgentOnly() async throws {
        let panel = IslandAgentComposerPanel()
        defer { panel.close() }
        let width = IslandAgentWingView.composingFaceWidth(text: "")
        panel.layoutForTesting(width: width, height: 34)
        let prompt = IslandAgentWingView.composerPlaceholder
        panel.configureLiveButton(placeholder: prompt, available: true)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(root.subviews.compactMap { $0 as? FirstClickHostingView<LiveComposerButton> }.first)
        let label = try XCTUnwrap(root.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(root.bounds.contains(button.frame))
        XCTAssertLessThanOrEqual(label.frame.minX + label.intrinsicContentSize.width + 3, button.frame.minX)
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        let target = try XCTUnwrap(root.hitTest(center))
        XCTAssertTrue(target === button || target.isDescendant(of: button))
        let text = panel.composerTextViewForTesting
        text.string = "Query"
        text.didChangeText()
        XCTAssertTrue(button.isHidden)
        text.string = ""
        text.didChangeText()
        XCTAssertFalse(button.isHidden)
        panel.configureLiveButton(placeholder: IslandAgentWingView.googleComposerPlaceholder, available: true)
        XCTAssertTrue(button.isHidden)
        panel.configureLiveButton(placeholder: prompt, available: false)
        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(panel.isVisible)
    }
    #endif

    func testLiveStripHandlesFirstClickAndRejectsDragOffWhileInactive() async throws {
        let fixture = LiveFixtures()
        let live = fixture.session()
        let panel = AgentLivePanel(session: live)
        defer { live.stop(); panel.orderOut(nil) }
        live.start()
        for _ in 0..<100 where live.phase != .listening { await Task.yield() }
        XCTAssertEqual(live.phase, .listening)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        func pointer(_ type: NSEvent.EventType, x: CGFloat) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 31),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        try pointer(.leftMouseDown, x: 320)
        try pointer(.leftMouseDragged, x: 140)
        try pointer(.leftMouseUp, x: 140)
        XCTAssertTrue(live.active)
        try pointer(.leftMouseDown, x: 31)
        try pointer(.leftMouseUp, x: 31)
        XCTAssertTrue(live.muted)
        XCTAssertNil(fixture.output)
        try pointer(.leftMouseDown, x: 320)
        try pointer(.leftMouseUp, x: 320)
        XCTAssertFalse(live.active)
        XCTAssertEqual(fixture.activity, [true, false])
    }

    func testLiveConversationSurfacesAndSelectedDisplayPlacement() async throws {
        let screen = CGRect(x: -1512, y: 72, width: 1512, height: 880)
        let frame = AgentLivePanel.placement(in: screen)
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertTrue(screen.contains(frame))
        let states: [AgentLiveSession.Phase] = [.listening, .hearing, .review, .muted, .problem(LiveFailure.recognition.message)]
        for (i, state) in states.enumerated() {
            let partial = i == 1 ? "Нет, выдели последнюю фразу на первом снимке" : ""
            let body = LiveStrip(phase: state, partial: partial, level: i == 1 ? 0.9 : 0, muted: state == .muted,
                                 onMute: {}, onStop: {}, onRetry: {})
            try render(body, "live-\(i)", width: frame.width, height: frame.height)
        }
        try render(LiveComposerButton(action: {}).background(Color.black), "live-trigger", width: 54, height: 22)
    }

    func testInteractiveShotPreviewFitsNarrowAnswer() async throws {
        let source = try AgentFixture.screen()
        let workspace = AgentWorkspace(ports: .init(capture: { _ in source }))
        let turn = try AgentFixture.begin(workspace)
        _ = try await turn.shot(.shotCapture, [:])
        let preview = try XCTUnwrap(workspace.preview)
        XCTAssertEqual(preview.turn, turn.turnID)
        for width in [225, 320] {
            let view = AgentShotCard(workspace: workspace, turn: preview.turn, width: CGFloat(width), maxHeight: 180)
            try render(view, "card-\(width)", width: CGFloat(width), height: 178)
        }
    }
}
