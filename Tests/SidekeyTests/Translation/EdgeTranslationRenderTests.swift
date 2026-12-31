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
        let text = TextTranslationModel(makeService: { Reply(answer: "How about half past ten?") })
        text.restore(languages: ["en", "ru"], chosen: "en")
        let speech = FakeSpeechTranslation()
        let subtitles = LiveSubtitleModel(flushInterval: .milliseconds(10), systemAudioHeard: { true },
                                          makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in speech })
        subtitles.sourceCode = "en"
        subtitles.targetCode = "ru"
        defer { if subtitles.phase.isActive { subtitles.cancel() } }

        try await desktop(.right, text, subtitles, "translate", directory, light: true, editorOnly: true)
        let short = TextTranslationModel(makeService: { Reply(answer: "Hi, how are you?") })
        short.input = "привет как у тебя дела?"
        await short.translate()?.value
        try await desktop(.right, short, subtitles, "answer-light", directory, light: true, editorOnly: true)
        try await desktop(.right, short, subtitles, "answer-dark", directory, editorOnly: true)
        try await desktop(.right, text, subtitles, "right-idle", directory)
        try await desktop(.right, text, subtitles, "right-idle-light", directory, light: true)
        try await detail(.subtitles, text, subtitles, "subtitles-setup", directory)
        text.restore(languages: ["en", "ru", "pt", "mk", "az", "id"], chosen: "az")
        subtitles.sourceCode = "mk"
        subtitles.targetCode = "be"
        try await desktop(.top, text, subtitles, "top-long-labels", directory, light: true, fraction: 0.9)
        text.restore(languages: ["en", "ru"], chosen: "en")
        subtitles.sourceCode = "en"
        subtitles.targetCode = "ru"
        text.input = "Давай в половине одиннадцатого?"
        try await detail(.text, text, subtitles, "text-input", directory)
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
        try await desktop(.right, text, subtitles, "right-live", directory)
        try await desktop(.right, text, subtitles, "right-live-light", directory, light: true)
        try await desktop(.bottom, text, subtitles, "bottom-live", directory)
        try await desktop(.bottom, text, subtitles, "bottom-reduced", directory, reduced: true)
        try await detail(.text, text, subtitles, "text-result", directory)
        try await detail(.text, text, subtitles, "text-minimum", directory, size: EdgeTranslationLayout.editorSize)
        try await detail(.subtitles, text, subtitles, "subtitles-live", directory)

        let answer = "В четверг в десять мне удобно.\nМожешь заранее прислать обновлённые слайды и ссылку на встречу?"
        let draft = TextTranslationModel(makeService: { Reply(answer: answer) })
        draft.restore(languages: ["en", "ru"], chosen: "ru")
        draft.input = "Thursday at ten works for me.\nCould you send the revised slides and the meeting link in advance?"
        try await desktop(.left, draft, subtitles, "left-draft", directory, light: true, fraction: 0.15)
        await draft.translate()?.value
        XCTAssertEqual(draft.result, answer)
        try await desktop(.left, draft, subtitles, "left-result", directory, light: true, fraction: 0.15)
        try await desktop(.top, draft, subtitles, "top-result", directory)
        try await detail(.text, draft, subtitles, "text-multiline", directory)
        await subtitles.cancel().value

        let failed = TextTranslationModel(makeService: { throw OpenRouterLLMError.notConfigured })
        failed.input = "В четверг?"
        await failed.translate()?.value
        let missing = LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in
            throw SubtitleAudioTranslate.Unavailable.missingKey
        })
        await missing.start()?.value
        XCTAssertNotNil(failed.issue)
        XCTAssertNotNil(missing.issue)
        try await desktop(.bottom, failed, missing, "bottom-errors", directory, light: true)
        try await detail(.text, failed, missing, "text-error", directory,
                   size: try await editorSize(failed, missing, width: TranslationWindowController.minimumWidth))
        try await detail(.subtitles, failed, missing, "subtitles-error", directory, size: SubtitleOverlayFrame.minimumSize)
    }

    private struct Reply: TextTranslating {
        let answer: String
        func translate(_ text: String, target: TranslationTarget) async throws -> String { answer }
    }

    private typealias Mode = TranslationWindowController.Mode

    private func panel(_ mode: Mode, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                       edge: EdgeAnchor, size: CGSize, fit: @escaping (CGFloat) -> Void = { _ in }) -> some View {
        let presentation = TranslationWindowController.Presentation(mode: mode)
        presentation.edge = edge
        return TranslationView(text: text, subtitles: subtitles, presentation: presentation,
                               openSettings: { _ in }, fitPalette: fit)
            .frame(width: size.width, height: size.height)
    }

    private func desktop(_ side: IslandPosition, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                         _ name: String, _ directory: URL, reduced: Bool = false, light: Bool = false,
                         fraction: CGFloat = 0.5, editorOnly: Bool = false) async throws {
        let small = side == .left || side == .top
        let area = editorOnly ? CGRect(x: 0, y: 0, width: 600, height: 320)
            : CGRect(x: 0, y: 0, width: small ? 800 : 1024, height: small ? 560 : 640)
        let edge = EdgeAnchor(side: side, fraction: fraction)
        let captions = EdgeTranslationLayout.frame(for: .subtitles,
            proposed: CGRect(origin: .zero, size: captionSize(subtitles)),
            in: area, anchor: edge, other: nil)
        let paletteSize = try await editorSize(text, subtitles)
        let palette = EdgeTranslationLayout.frame(for: .text,
            proposed: CGRect(origin: .zero, size: paletteSize), in: area, anchor: edge, other: editorOnly ? nil : captions)
        let fan = EdgeFanModel()
        fan.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, command: .translate)
        fan.layout = EdgeFanLayout(anchor: edge, slots: [.translate, .subtitles], in: area)
        let fanFrame = edge.fanFrame(in: area, size: fan.layout.size)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        XCTAssertTrue(area.contains(captions) && area.contains(palette))
        if !editorOnly { XCTAssertFalse(captions.intersects(palette)) }
        let ring = edge.renderedCommandRing(in: area)
        XCTAssertFalse(ring.intersects(captions) || ring.intersects(palette))
        let scene = ZStack(alignment: .topLeading) {
            wallpaper(light: light)
            if !editorOnly {
                panel(.subtitles, text, subtitles, edge: edge, size: captions.size)
                    .position(x: captions.midX, y: area.maxY - captions.midY)
            }
            panel(.text, text, subtitles, edge: edge, size: palette.size)
                .position(x: palette.midX, y: area.maxY - palette.midY)
            EdgeFanView(model: fan, flow: flow, meeting: AppState())
                .position(x: fanFrame.midX, y: area.maxY - fanFrame.midY)
            if reduced { MotionProbe() }
        }
        .frame(width: area.width, height: area.height)
        .environment(\._accessibilityReduceMotion, reduced)
        try await render(scene, size: area.size, to: directory.appendingPathComponent(name + ".png"))
    }

    private struct MotionProbe: View {
        @Environment(\.accessibilityReduceMotion) var reduced
        var body: some View { Color.clear.onAppear { XCTAssertTrue(reduced) } }
    }

    /// Ask the actual editor and result for their wrapped heights before placing either panel.
    private func editorSize(_ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                            width: CGFloat = EdgeTranslationLayout.editorSize.width) async throws -> CGSize {
        let initial = CGSize(width: width, height: EdgeTranslationLayout.editorSize.height)
        var height: CGFloat?
        let view = panel(.text, text, subtitles, edge: EdgeAnchor(side: .right, fraction: 0.5),
                         size: initial, fit: { height = $0 })
        // TextKit measures wrapped lines on the next main queue turn.
        try await render(view, size: initial)
        let measured = try XCTUnwrap(height)
        if text.input.contains("\n") {
            XCTAssertGreaterThan(measured, EdgeTranslationLayout.editorSize.height + 16)
        }
        return CGSize(width: width, height: measured)
    }

    private func captionSize(_ subtitles: LiveSubtitleModel) -> CGSize {
        EdgeTranslationLayout.captionSize(setup: subtitles.phase == .idle && subtitles.lines.isEmpty && subtitles.issue == nil)
    }

    private func detail(_ mode: Mode, _ text: TextTranslationModel, _ subtitles: LiveSubtitleModel,
                        _ name: String, _ directory: URL, size: CGSize? = nil) async throws {
        let extent: CGSize
        if let size { extent = size }
        else if mode == .text { extent = try await editorSize(text, subtitles) }
        else { extent = captionSize(subtitles) }
        let card = panel(mode, text, subtitles, edge: EdgeAnchor(side: .right, fraction: 0.5), size: extent)
            .padding(24)
            .background(wallpaper(light: false))
        let canvas = CGSize(width: extent.width + 48, height: extent.height + 48)
        try await render(card, size: canvas, to: directory.appendingPathComponent(name + ".png"))
    }

    private func render(_ view: some View, size: CGSize, to url: URL? = nil) async throws {
        let window = TranslationPanel(size: size)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(url == nil ? 120 : 360))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.size, size)
        guard let url else { return }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    /// Like the floating panels, keep dark Aqua on both desktop backgrounds.
    private func wallpaper(light: Bool) -> some View {
        let colors = light
            ? [Color(red: 0.80, green: 0.87, blue: 0.94), .white, Color(red: 0.96, green: 0.91, blue: 0.87)]
            : [Color(red: 0.09, green: 0.13, blue: 0.20), Color(red: 0.24, green: 0.32, blue: 0.39),
               Color(red: 0.13, green: 0.15, blue: 0.22)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension EdgeTranslationRenderTests {
    func testOffscreenTranslateWithDrop() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_TRANSLATE_DROP_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = TextTranslationModel(makeService: { Reply(answer: "Shall we meet tomorrow?") })
        text.restore(languages: ["en", "ru"], chosen: "en")
        text.input = "Давай встретимся"
        let speech = FakeSpeechTranslation()
        let subtitles = LiveSubtitleModel(flushInterval: .milliseconds(10), systemAudioHeard: { true },
                                          makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in speech })
        subtitles.sourceCode = "en"
        subtitles.targetCode = "ru"
        subtitles.start()
        defer { subtitles.cancel() }
        speech.pair.continuation.yield(.update([
            .source("I can meet you tomorrow.", elapsedMs: 2_000),
            .translation("Я могу встретиться завтра.", elapsedMs: 2_600),
            .source(" Would ten work for you?", elapsedMs: 4_000),
            .translation(" Тебе удобно в десять?", elapsedMs: 4_600)
        ]))
        let paletteSize = try await editorSize(text, subtitles)
        let samples: [(String, IslandPosition, AppPhase, Bool, Bool)] = [
            ("right", .right, .recording, false, false),
            ("left", .left, .recording, false, false),
            ("top", .top, .recording, false, false),
            ("bottom", .bottom, .recording, false, false),
            ("narrow", .top, .recording, true, false),
            ("subtitles", .right, .recording, true, false),
            ("reverse", .right, .recording, true, true),
            ("processing", .right, .verifying, false, false),
            ("idle", .right, .idle, false, false)
        ]
        for (name, side, phase, both, reverse) in samples {
            let narrow = name == "narrow"
            let area = CGRect(x: 0, y: 0, width: narrow ? 540 : 1280, height: narrow ? 600 : 800)
            let edge = EdgeAnchor(side: side, fraction: 0.47)
            let input = edge.inputLayout(in: area)
            let occupied = reverse ? [input.strip(width: input.maximumWidth)] : []
            let palette = EdgeTranslationLayout.frame(for: .text, proposed: CGRect(origin: .zero, size: paletteSize),
                in: area, anchor: edge, other: nil, occupied: occupied)
            let captions = EdgeTranslationLayout.frame(for: .subtitles,
                proposed: CGRect(origin: .zero, size: captionSize(subtitles)),
                in: area, anchor: edge, other: palette, occupied: occupied)
            let fan = EdgeFanModel()
            fan.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                voice: phase == .idle ? nil : (phase == .recording ? .dropVoice : .dropProcessing),
                command: phase == .idle ? .translate : nil)
            let margin = SubtitleOverlayFrame.margin
            let panels = [palette] + (both ? [captions.insetBy(dx: margin, dy: margin)] : [])
            fan.layout = EdgeFanLayout(anchor: edge, slots: [.translate, .subtitles], in: area,
                                       dropAvoiding: fan.status.showsDropStrip ? panels : [])
            let fanFrame = fan.layout.frame
            if fan.status.showsDropStrip {
                let strip = fan.layout.input.strip(width: EdgeInputLayout.limit)
                    .offsetBy(dx: fanFrame.minX, dy: fanFrame.minY)
                XCTAssertFalse(panels.contains(where: strip.intersects), name)
                XCTAssertTrue(fanFrame.contains(strip), name)
            }
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                            dropCleanupBrand: { nil }, agentProviderBrand: { nil })
            try await Task.sleep(for: .milliseconds(50))
            flow.dropPhaseChanged(phase)
            if phase == .recording { flow.dropTranscriptUpdated("завтра в десять у входа в парк") }
            let scene = ZStack(alignment: .topLeading) {
                wallpaper(light: true)
                if both {
                    panel(.subtitles, text, subtitles, edge: edge, size: captions.size)
                        .position(x: captions.midX, y: area.maxY - captions.midY)
                }
                panel(.text, text, subtitles, edge: edge, size: palette.size)
                    .position(x: palette.midX, y: area.maxY - palette.midY)
                EdgeFanView(model: fan, flow: flow, meeting: AppState())
                    .position(x: fanFrame.midX, y: area.maxY - fanFrame.midY)
            }.frame(width: area.width, height: area.height)
            try await render(scene.environment(\._accessibilityReduceMotion, true), size: area.size,
                             to: directory.appendingPathComponent(name + ".png"))
        }
    }
}
