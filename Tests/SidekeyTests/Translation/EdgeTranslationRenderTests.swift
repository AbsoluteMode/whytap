import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Native views and the production screen layout, with synthetic speech and no visible windows.
@MainActor
final class EdgeTranslationRenderTests: XCTestCase {
    func testOffscreenEdgeTranslation() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTap_EDGE_TRANSLATION_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = TextTranslationModel(makeService: { Reply() })
        text.restore(languages: ["en", "ru"], chosen: "en")
        let speech = FakeSpeechTranslation()
        let subtitles = LiveSubtitleModel(flushInterval: .milliseconds(10), systemAudioHeard: { true },
                                          makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in speech })
        subtitles.sourceCode = "en"
        subtitles.targetCode = "ru"
        defer { if subtitles.phase.isActive { subtitles.cancel() } }

        try desktop(.right, text, subtitles, "right-idle", directory)
        text.input = "Давай в половине одиннадцатого?"
        try detail(.text, text, subtitles, "text-input", directory)
        subtitles.start()
        speech.pair.continuation.yield(.update([
            .source("I moved the demo to Thursday.", elapsedMs: 2_000),
            .translation("Я перенёс показ на четверг.", elapsedMs: 2_600),
            .source(" Does ten still work for you?", elapsedMs: 4_000),
            .translation(" Тебе всё ещё удобно в десять?", elapsedMs: 4_600),
            .source(" We can start a little later.", elapsedMs: 6_000),
            .translation(" Можем начать чуть позже.", elapsedMs: 6_600)
        ]))
        await text.translate()?.value
        let deadline = Date().addingTimeInterval(5)
        while subtitles.lines.count < 3 && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(subtitles.lines.count, 3)
        XCTAssertEqual(subtitles.phase, .listening)
        XCTAssertEqual(text.result, "How about half past ten?")
        try desktop(.right, text, subtitles, "right-live", directory)
        try desktop(.bottom, text, subtitles, "bottom-live", directory)
        try desktop(.bottom, text, subtitles, "bottom-reduced", directory, reduced: true)
        try detail(.text, text, subtitles, "text-result", directory)
        try detail(.subtitles, text, subtitles, "subtitles-live", directory)
        await subtitles.cancel().value

        let failed = TextTranslationModel(makeService: { throw OpenRouterLLMError.notConfigured })
        failed.input = "В четверг?"
        await failed.translate()?.value
        let missing = LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in
            throw SubtitleAudioTranslate.Unavailable.missingKey
        })
        await missing.start()?.value
        try detail(.text, failed, missing, "text-error", directory, size: CGSize(width: 360, height: 160))
        try detail(.subtitles, failed, missing, "subtitles-error", directory, size: SubtitleOverlayFrame.minimumSize)
    }

    private struct Reply: TextTranslating {
        func translate(_ text: String, target: TranslationTarget) async throws -> String { "How about half past ten?" }
    }

    private typealias Mode = TranslationWindowController.Mode

    private func panel(_ mode: Mode, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                       edge: EdgeAnchor, size: CGSize) -> some View {
        let presentation = TranslationWindowController.Presentation(mode: mode)
        presentation.edge = edge
        return TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in })
            .frame(width: size.width, height: size.height)
            .environment(\.islandEdgeStyle, true)
    }

    private func desktop(_ side: IslandPosition, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                         _ name: String, _ directory: URL, reduced: Bool = false) throws {
        let area = CGRect(x: 0, y: 0, width: side.horizontal ? 1024 : 1440, height: side.horizontal ? 640 : 900)
        let edge = EdgeAnchor(side: side, fraction: 0.5)
        let captions = EdgeTranslationLayout.frame(for: .subtitles,
            proposed: CGRect(origin: .zero, size: EdgeTranslationLayout.captionSize(setup: subtitles.phase == .idle)),
            in: area, anchor: edge, other: nil)
        let palette = EdgeTranslationLayout.frame(for: .text,
            proposed: CGRect(origin: .zero, size: paletteSize), in: area, anchor: edge, other: captions)
        let fan = EdgeFanModel()
        fan.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, command: .translate)
        fan.layout = EdgeFanLayout(anchor: edge, slots: [.translate, .subtitles], in: area)
        let fanFrame = edge.fanFrame(in: area, size: fan.layout.size)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        XCTAssertTrue(area.contains(captions) && area.contains(palette))
        XCTAssertFalse(captions.intersects(palette))
        let scene = ZStack(alignment: .topLeading) {
            wallpaper
            panel(.subtitles, text, subtitles, edge: edge, size: captions.size)
                .position(x: captions.midX, y: area.maxY - captions.midY)
            panel(.text, text, subtitles, edge: edge, size: palette.size)
                .position(x: palette.midX, y: area.maxY - palette.midY)
            EdgeFanView(model: fan, flow: flow, meeting: AppState())
                .position(x: fanFrame.midX, y: area.maxY - fanFrame.midY)
            if reduced { MotionProbe() }
        }
        .frame(width: area.width, height: area.height)
        .environment(\._accessibilityReduceMotion, reduced)
        try FeaturesFixture.render(scene, size: area.size, dark: true,
                                   to: directory.appendingPathComponent(name + ".png"), settle: 0.45)
    }

    private struct MotionProbe: View {
        @Environment(\.accessibilityReduceMotion) var reduced
        var body: some View { Color.clear.onAppear { XCTAssertTrue(reduced) } }
    }

    private var paletteSize: CGSize {
        CGSize(width: TranslationWindowController.defaultTextWidth, height: TranslationPaletteLayout.compactHeight)
    }

    private func detail(_ mode: Mode, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                        _ name: String, _ directory: URL, size: CGSize? = nil) throws {
        let extent = size ?? (mode == .text ? paletteSize : EdgeTranslationLayout.captionSize(setup: false))
        let card = panel(mode, text, subtitles, edge: EdgeAnchor(side: .right, fraction: 0.5), size: extent)
            .padding(24)
            .background(wallpaper)
        let canvas = CGSize(width: extent.width + 48, height: extent.height + 48)
        try FeaturesFixture.render(card, size: canvas, dark: true,
                                   to: directory.appendingPathComponent(name + ".png"), settle: 0.4)
    }

    private var wallpaper: some View {
        LinearGradient(colors: [Color(red: 0.19, green: 0.26, blue: 0.36),
                                Color(red: 0.44, green: 0.53, blue: 0.60),
                                Color(red: 0.26, green: 0.31, blue: 0.42)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
