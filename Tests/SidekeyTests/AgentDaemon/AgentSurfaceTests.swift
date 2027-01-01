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
