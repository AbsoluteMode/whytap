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
    func testAgentComposerKeepsTheOriginalTextFieldWithoutModeButtons() throws {
        let panel = IslandAgentComposerPanel()
        defer { panel.close() }
        panel.layoutForTesting(width: IslandAgentWingView.composingFaceWidth(text: ""), height: 34)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.composerTextViewForTesting.isDescendant(of: root))
        XCTAssertTrue(root.subviews.compactMap { $0 as? NSTextField }.contains { !$0.isHidden })
        XCTAssertFalse(root.subviews.contains { $0 is NSButton || String(describing: type(of: $0)).contains("Live") })
        XCTAssertFalse(panel.isVisible)
    }
    #endif

    func testOnlyComputerControlTurnsTheAgentRingBlue() async throws {
        let display = LocalLiveDisplay()
        let screen = display.screen()
        defer { screen.stop() }
        func tint(_ mode: VoiceOrbMode = .agentProcessing) -> Color? {
            VoiceOrbView.controlTint(for: mode, screen: screen)
        }
        XCTAssertNil(tint())
        screen.toggle()
        XCTAssertTrue(screen.state.engaged)
        XCTAssertNil(tint())
        screen.stop()
        display.controlGranted = false
        screen.toggle(usingMac: true)
        XCTAssertNil(tint())
        display.controlGranted = true
        screen.toggle(usingMac: true)
        let blue = try XCTUnwrap(tint())
        XCTAssertEqual(blue, Color(.sRGB, red: 0.15, green: 0.88, blue: 1.45, opacity: 1))
        XCTAssertEqual(tint(.agentVoice), blue)
        XCTAssertEqual(tint(.idle), blue, "Computer Use can wait for a follow-up")
        for mode in [VoiceOrbMode.dropVoice, .dropProcessing, .googleVoice,
                     .googleTextInputActive, .agentTextInputActive] {
            XCTAssertNil(tint(mode))
        }
        for _ in 0..<200 where display.sink == nil { await Task.yield() }
        await display.send(try display.frame(0.55))
        for _ in 0..<200 where screen.state != .sharing { await Task.yield() }
        XCTAssertEqual(screen.state, .sharing)
        XCTAssertEqual(tint(), blue)
        display.controlGranted = false
        screen.recheck()
        XCTAssertEqual(screen.state, .accessibility)
        XCTAssertNil(tint())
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
