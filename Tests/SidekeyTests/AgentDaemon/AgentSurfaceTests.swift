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
        XCTAssertEqual(button.frame.width, LiveComposerButton.width)
        for x in [button.frame.minX + 27, button.frame.maxX - 39] {
            let tap = try XCTUnwrap(root.hitTest(.init(x: x, y: button.frame.midY)))
            XCTAssertTrue(tap === button || tap.isDescendant(of: button))
        }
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
        let display = LocalLiveDisplay()
        let live = fixture.session(screen: display.screen())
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
        try pointer(.leftMouseDown, x: AgentLivePanel.contentSize.width - 44)
        try pointer(.leftMouseDragged, x: 140)
        try pointer(.leftMouseUp, x: 140)
        XCTAssertTrue(live.active)
        try pointer(.leftMouseDown, x: 31)
        try pointer(.leftMouseUp, x: 31)
        XCTAssertTrue(live.muted)
        XCTAssertNil(fixture.output)
        try pointer(.leftMouseDown, x: 332)
        try pointer(.leftMouseUp, x: 332)
        for _ in 0..<100 where display.sink == nil { await Task.yield() }
        await display.send(try display.frame(0.6))
        for _ in 0..<100 where live.screen.state != .sharing { await Task.yield() }
        XCTAssertEqual(live.screen.state, .sharing)
        XCTAssertEqual(display.starts, 1)
        XCTAssertTrue(live.muted)
        root.layoutSubtreeIfNeeded()
        try pointer(.leftMouseDown, x: 332)
        try pointer(.leftMouseUp, x: 332)
        XCTAssertEqual(live.screen.state, .off)
        XCTAssertEqual(display.stops, 1)
        try pointer(.leftMouseDown, x: AgentLivePanel.contentSize.width - 44)
        try pointer(.leftMouseUp, x: AgentLivePanel.contentSize.width - 44)
        XCTAssertFalse(live.active)
        XCTAssertEqual(fixture.activity, [true, false])
    }

    func testLiveControlFullHitAreaFeedbackAndContrast() throws {
        func luminance(_ image: NSBitmapImageRep, _ x: Int) throws -> CGFloat {
            let c = try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            func linear(_ a: CGFloat) -> CGFloat { a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4) }
            return linear(c.redComponent) * 0.2126 + linear(c.greenComponent) * 0.7152 + linear(c.blueComponent) * 0.0722
        }
        for tint in [Color.white, .mint, .red] {
            func render(enabled: Bool = true, hot: Bool = false, down: Bool = false, focused: Bool = false) throws -> NSBitmapImageRep {
                let glyph = tint == .mint ? Color.mint : .white
                let view = glyph.frame(width: 6, height: 6).frame(width: 116, height: 36)
                    .modifier(LiveControlFeedback(tint: tint, enabled: enabled, focused: focused, hovered: hot, pressed: down))
                    .background(Color(white: 0.09).opacity(0.97)).background(Color.white).colorScheme(.dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            }
            let base = try render(), hover = try render(hot: true)
            let pressed = try render(hot: true, down: true), focus = try render(focused: true)
            let disabled = try render(enabled: false)
            let inactive = try render(enabled: false, hot: true, down: true, focused: true)
            for x in [16, 80, 156, 212] {
                XCTAssertNotEqual(try luminance(base, x), try luminance(hover, x))
                XCTAssertNotEqual(try luminance(hover, x), try luminance(pressed, x))
                XCTAssertEqual(try luminance(disabled, x), try luminance(inactive, x))
            }
            XCTAssertGreaterThan(try luminance(focus, 1), try luminance(base, 1))
            for image in [base, hover, pressed, focus] {
                let label = try luminance(image, 116) + 0.05
                let bg = try luminance(image, 42) + 0.05
                XCTAssertGreaterThanOrEqual(label / bg, 4.5, "Live \(tint) control label")
            }
        }
    }

    func testLiveConversationSurfacesAndSelectedDisplayPlacement() async throws {
        let screen = CGRect(x: -1512, y: 72, width: 1512, height: 880)
        let frame = AgentLivePanel.placement(in: screen)
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertTrue(screen.contains(frame))
        let states: [AgentLiveSession.Phase] = [.listening, .hearing, .review, .muted, .problem(LiveFailure.recognition.message),
                                                     .typing, .listening, .listening, .muted, .listening]
        let sharing: [LiveScreen.State] = [.off, .sharing, .starting, .off, .off, .sharing, .permission, .secure, .changed, .unavailable]
        for (i, state) in states.enumerated() {
            let partial = i == 1 ? "Нет, выдели последнюю фразу на первом снимке" : ""
            let body = LiveStrip(phase: state, partial: partial, level: i == 1 ? 0.9 : 0, muted: state == .muted,
                                 screen: sharing[i], destination: "OpenAI", onKeyboard: {}, onScreen: {},
                                 onMute: {}, onStop: {}, onRetry: {})
            try render(body, "live-\(i)", width: frame.width, height: frame.height)
        }
        for (i, state) in [AgentLiveSession.Phase.listening, .hearing, .typing, .working].enumerated() {
            let strip = LiveStrip(phase: state, partial: i == 1 ? "Сумму возьми из последней строки" : "",
                                  level: i == 1 ? 0.7 : 0, muted: false, screen: .sharing,
                                  destination: "OpenAI", onKeyboard: {}, onScreen: {}, onMute: {},
                                  onStop: {}, onRetry: {}, usingMac: true, workingWhileListening: i == 1)
            try render(strip, "mac-\(i)", width: frame.width, height: frame.height)
        }
        for (index, step) in ["Opening Example Browser…", "Clicked · 720, 225 pt", "Checking result…", "No accessible window"].enumerated() {
            let strip = LiveStrip(phase: .working, partial: "", level: 0.12, muted: false,
                                  screen: .sharing, destination: "OpenAI", onKeyboard: {}, onScreen: {},
                                  onMute: {}, onStop: {}, onRetry: {}, usingMac: true, macStep: step)
            try render(strip, "mac-step-\(index)", width: frame.width, height: frame.height)
        }
        let onRelease = LiveStrip(phase: .working, partial: "", level: 0, muted: true,
                                  screen: .sharing, destination: "OpenAI", onKeyboard: {}, onScreen: {},
                                  onMute: {}, onStop: {}, onRetry: {}, usingMac: true, macStep: "Clicked · 720, 225 pt")
        try render(onRelease, "mac-hold", width: frame.width, height: frame.height)
        try render(LiveComposerButton(action: {}).background(Color.black), "mac-trigger",
                   width: LiveComposerButton.width, height: 22)
    }

    func testComputerUseSettingWithActionsAvailableOrDisabled() throws {
        let name = "LiveComputerUseRow-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AgentSettingsStore(defaults: defaults, codexConfig: .init())
        let provider = AgentProviderStore(defaults: defaults)
        provider.markConnected(.native)
        for (state, actions, enabled) in [("off", true, false), ("on", true, true), ("disabled", false, false)] {
            settings.allowActions = actions
            settings.computerUse = enabled
            let row = MacCard {
                AgentComputerUseRow(settings: settings, provider: provider)
            }
            .frame(width: 442, height: 132)
            .environment(\.colorScheme, .dark)
            try render(row, "mac-setting-" + state, width: 442, height: 132)
        }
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
