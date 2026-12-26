import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TranslationRenderTests: XCTestCase {
    func testOffscreenTranslationStates() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_TRANSLATION_RENDER_DIR"] else {
            throw XCTSkip("Set WHYTap translation render directory for offscreen visual checks.")
        }
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = TextTranslationModel(makeService: { TranslationPreviewService() })
        let audio = FixtureSubtitleAudio()
        let upstream = FixtureSubtitleUpstream()
        let subtitles = LiveSubtitleModel(makeAudio: { audio }, openTranslator: { _, _ in upstream })
        let presentation = TranslationWindowController.Presentation()
        let view = TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in })
            .environment(\.colorScheme, .dark)
        let suite = "translation-native-render-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = TranslationWindowController(textModel: text, subtitleModel: subtitles, defaults: defaults,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        controller.edgePanels.anchorOverride = { EdgeAnchor(side: .right, fraction: 0.5) }
        defer { controller.window.close() }
        // Include the real panel's frame view, so an empty native title bar cannot
        // hide outside the SwiftUI-only fixture as it did in the previous review.
        let nativeFrame = try XCTUnwrap(controller.window.contentView?.superview)
        nativeFrame.layoutSubtreeIfNeeded()
        let nativeBitmap = try XCTUnwrap(nativeFrame.bitmapImageRepForCachingDisplay(in: nativeFrame.bounds))
        nativeFrame.cacheDisplay(in: nativeFrame.bounds, to: nativeBitmap)
        try XCTUnwrap(nativeBitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent("text-native-panel-empty.png"))
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertFalse(controller.window.styleMask.contains(.titled))
        try render(view, size: NSSize(width: 560, height: 140), to: directory.appendingPathComponent("text-empty.png"))
        try render(TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 160),
            to: directory.appendingPathComponent("toolbox-text-empty.png"))
        text.target = .language("es")
        text.target = .language("de")
        try render(view, size: NSSize(width: 560, height: 140), to: directory.appendingPathComponent("text-chips.png"))
        try render(view, size: NSSize(width: 360, height: 120), to: directory.appendingPathComponent("text-chips-minimum.png"))
        try render(TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 160),
            to: directory.appendingPathComponent("toolbox-text-chips.png"))
        text.target = .language("en")
        text.input = "что нового?"
        await text.translate()?.value
        try render(view, size: NSSize(width: 560, height: 140), to: directory.appendingPathComponent("text-result.png"))
        try render(view, size: NSSize(width: 360, height: 120), to: directory.appendingPathComponent("text-minimum.png"))
        text.input = String(repeating: "Очень длинная фраза с английскими words и числами 123. ", count: 12)
        await text.translate()?.value
        try render(view, size: NSSize(width: 360, height: 180), to: directory.appendingPathComponent("text-long.png"))
        text.input = "что нового?"
        await text.translate()?.value
        try renderWorkspace(text: text, subtitles: subtitles, presentation: presentation, directory: directory)
        try render(view, size: NSSize(width: 360, height: 150), to: directory.appendingPathComponent("text-narrow.png"))
        try render(TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 160),
            to: directory.appendingPathComponent("toolbox-text-result.png"))
        presentation.mode = .subtitles
        try render(view, size: NSSize(width: 620, height: 400), to: directory.appendingPathComponent("subtitles-empty.png"))
        try render(TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 330),
            to: directory.appendingPathComponent("toolbox-subtitles.png"))
        let task = subtitles.start()
        for _ in 0..<100 where subtitles.phase != .listening { try await Task.sleep(for: .milliseconds(5)) }
        try render(TranslationView(text: text, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 330),
            to: directory.appendingPathComponent("toolbox-subtitles-listening.png"))
        upstream.pair.continuation.yield(.source("Let’s go through the changes together.", elapsedMs: 2_000))
        upstream.pair.continuation.yield(.translation("Давайте вместе пройдёмся по изменениям.", elapsedMs: 2_400))
        upstream.pair.continuation.yield(.source(" Everything is ready for the next release.", elapsedMs: 4_000))
        upstream.pair.continuation.yield(.translation(" Всё готово к следующему релизу.", elapsedMs: 4_400))
        for _ in 0..<100 where subtitles.lines.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        subtitles.stop()
        await task?.value
        try render(view, size: NSSize(width: 620, height: 400), to: directory.appendingPathComponent("subtitles-result.png"))
        try render(view, size: NSSize(width: 480, height: 340), to: directory.appendingPathComponent("subtitles-narrow.png"))
        let failed = TextTranslationModel(makeService: { throw OpenRouterLLMError.notConfigured })
        failed.input = "hello"
        await failed.translate()?.value
        presentation.mode = .text
        try render(TranslationView(text: failed, subtitles: subtitles, presentation: presentation, openSettings: { _ in }, embedded: true)
            .padding(16).background(Color(white: 0.13)), size: NSSize(width: 320, height: 160),
            to: directory.appendingPathComponent("toolbox-text-setup.png"))
        try render(TranslationView(text: failed, subtitles: subtitles, presentation: presentation, openSettings: { _ in })
            .environment(\.colorScheme, .dark), size: NSSize(width: 360, height: 150),
            to: directory.appendingPathComponent("text-setup.png"))
    }

    private func renderWorkspace(text: TextTranslationModel, subtitles: LiveSubtitleModel,
                                 presentation: TranslationWindowController.Presentation, directory: URL) throws {
        let suite = "toolbox-workspace-render-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: HoverTool.allCases.filter { $0 != .settings })
        let workspace = ToolboxWorkspace {
            VStack(alignment: .leading, spacing: 10) {
                Text("YOUR HOVER").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                ToolboxHoverEditor(hoverStore: store, reduceMotion: true) { item in
                    Group {
                        switch item {
                        case .tool(let tool):
                            let info = HoverToolRegistry.info(for: tool)
                            ToolboxTileView(title: info.title, sfSymbol: info.sfSymbol,
                                            isSelected: false, isLocked: tool == .settings,
                                            isAdded: false, onTap: {})
                        case .add: ToolboxAddTile()
                        }
                    }
                }.padding(16).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
                Text("Drag tools to Add, or click Add to choose. Drag saved tools to reorder.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        } catalog: {
            VStack(alignment: .leading, spacing: 10) {
                Text("TOOLBOX").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 70, maximum: 90))], spacing: 12) {
                        ForEach(HoverTool.allCases.filter { $0 != .settings }, id: \.self) { tool in
                            let info = HoverToolRegistry.info(for: tool)
                            ToolboxTileView(title: info.title, sfSymbol: info.sfSymbol,
                                            isSelected: tool == .translate, isLocked: false,
                                            isAdded: true, onTap: {})
                        }
                    }
                }.padding(16).background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 14))
            }
        } tool: {
            VStack(alignment: .leading, spacing: 10) {
                Text("ACTION").font(.caption).foregroundStyle(.secondary)
                ToolboxToolViewport {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Translate", systemImage: "character.bubble").font(.headline)
                        Divider()
                        TranslationView(text: text, subtitles: subtitles, presentation: presentation,
                                        openSettings: { _ in }, embedded: true)
                    }
                }.padding(16).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .background(Color(white: 0.12)).environment(\.colorScheme, .dark)
        try render(workspace, size: NSSize(width: 820, height: 600), to: directory.appendingPathComponent("toolbox-workspace.png"))
        try render(workspace, size: NSSize(width: 740, height: 500), to: directory.appendingPathComponent("toolbox-workspace-minimum.png"))
    }

    private func render<V: View>(_ view: V, size: NSSize, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
    }
}


private struct TranslationPreviewService: TextTranslating {
    func translate(_ text: String, target: TranslationTarget) async throws -> String {
        text == "что нового?" ? "What’s new?" : "Translation: " + text
    }
}

@MainActor
final class SubtitlePairRenderTests: XCTestCase {
    /// Offscreen @2x renders of the subtitle overlay with phrase pairs from
    /// the recorded OpenAI session over a dark video-like frame. Nothing is
    /// put on screen.
    func testOffscreenSubtitlePairs() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_TRANSLATION_RENDER_DIR"] else {
            throw XCTSkip("Set WHYTAP_TRANSLATION_RENDER_DIR for offscreen visual checks.")
        }
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // The last sentence still being heard and translated.
        let early = try await session(until: 9_000, pairs: 1)
        try renderOverlay(early, name: "subtitles-openai-early.png")
        await early.model.cancel().value
        let live = try await session(until: 31_600, pairs: 5)
        try renderOverlay(live, name: "subtitles-openai-live.png")
        try renderToolbox(live, name: "toolbox-subtitles-openai.png")
        await live.model.cancel().value
        // Stopped: the language row and Start return above the newest pairs.
        let all = try await session(until: .max, pairs: 8)
        all.model.stop()
        for _ in 0..<400 where all.model.phase != .idle { try await Task.sleep(for: .milliseconds(5)) }
        try renderOverlay(all, name: "subtitles-pairs-stopped.png")
        await all.model.cancel().value
        // No Soniox or OpenAI key: Start names the fix instead of refusing quietly.
        let noKey = LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() },
                                      openTranslator: { _, _ in throw SubtitleAudioTranslate.Unavailable.missingKey })
        await noKey.start()?.value
        try renderOverlay(Session(model: noKey), name: "subtitles-no-key.png")
        try renderToolbox(Session(model: noKey), name: "toolbox-subtitles-no-key.png")

        // Listening before any audio: the permissions link sits inside the
        // caption, so the box keeps its size when audio starts.
        let silent = try await session(until: 0, pairs: 0)
        try renderOverlay(silent, name: "subtitles-silent-start.png")
        // Stop before the first words: the box keeps its size while finishing.
        let speech = FakeSpeechTranslation()
        speech.closesOnEndInput = false
        let stopping = LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in speech })
        stopping.start()
        for _ in 0..<200 where stopping.phase != .listening { try await Task.sleep(for: .milliseconds(5)) }
        stopping.stop()
        try renderOverlay(Session(model: stopping), name: "subtitles-early-stop.png")
        await stopping.cancel().value
        // An original far longer than the caption, with a short translation.
        let long = try await session(until: 0, pairs: 0)
        long.speech?.pair.continuation.yield(.source(String(repeating: " and the speaker just kept on going", count: 16),
                                                     elapsedMs: 3_000))
        long.speech?.pair.continuation.yield(.translation("И докладчик всё продолжал", elapsedMs: 900))
        for _ in 0..<200 where long.model.liveTranslation.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try renderOverlay(long, name: "subtitles-long-original.png")
        try renderOverlay(silent, name: "subtitles-silent-start-480.png", width: 480)
        await long.model.cancel().value
        await silent.model.cancel().value
        let narrow = try await session(until: 31_600, pairs: 5)
        try renderOverlay(narrow, name: "subtitles-openai-live-480.png", width: 480)
        await narrow.model.cancel().value
        try renderOverlay(Session(model: noKey), name: "subtitles-no-key-480.png", width: 480)
        // The panel's own minimum size, and a box the user made large.
        let minimum = SubtitleOverlayFrame.minimumSize
        let smallest = try await session(until: 31_600, pairs: 5)
        try renderOverlay(smallest, name: "subtitles-openai-live-min.png", width: minimum.width, height: minimum.height)
        try renderOverlay(smallest, name: "subtitles-openai-live-large.png", width: 1_000, height: 420)
        await smallest.model.cancel().value
        let stopped = try await session(until: .max, pairs: 8)
        stopped.model.stop()
        for _ in 0..<400 where stopped.model.phase != .idle { try await Task.sleep(for: .milliseconds(5)) }
        try renderOverlay(stopped, name: "subtitles-pairs-stopped-min.png", width: minimum.width, height: minimum.height)
        // Scrolled back: older pairs, a bottom fade and the return arrow.
        let scroll = SubtitleCaptionScroll()
        try renderOverlay(stopped, name: "subtitles-pairs-following.png", scroll: scroll)
        scroll.scroll(by: 90)
        try renderOverlay(stopped, name: "subtitles-pairs-scrolled-back.png", scroll: scroll)
        await stopped.model.cancel().value

        try renderOverlay(Session(model: noKey), name: "subtitles-no-key-min.png", width: minimum.width, height: minimum.height)
        // Before the first session: the box the user sized, its controls and one hint.
        let idle = LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() }, openTranslator: { _, _ in FakeSpeechTranslation() })
        try renderOverlay(Session(model: idle), name: "subtitles-idle.png")
        try renderOverlay(Session(model: idle), name: "subtitles-idle-min.png", width: minimum.width, height: minimum.height)
    }

    private struct Session {
        let model: LiveSubtitleModel
        var speech: FakeSpeechTranslation?
    }

    private func session(until millis: Int, pairs: Int) async throws -> Session {
        let speech = FakeSpeechTranslation()
        let model = LiveSubtitleModel(flushInterval: .milliseconds(5), makeAudio: { FixtureSubtitleAudio() },
                                      openTranslator: { _, _ in speech })
        model.sourceCode = "en"
        model.targetCode = "ru"
        model.start()
        for _ in 0..<200 where model.phase != .listening { try await Task.sleep(for: .milliseconds(5)) }
        speech.yieldRecorded(until: millis)
        for _ in 0..<200 where model.lines.count < pairs { try await Task.sleep(for: .milliseconds(5)) }
        return Session(model: model, speech: speech)
    }

    private func view(_ session: Session, embedded: Bool, scroll: SubtitleCaptionScroll? = nil) -> TranslationView {
        let presentation = TranslationWindowController.Presentation()
        presentation.mode = .subtitles
        return TranslationView(text: TextTranslationModel(makeService: { FixtureTranslator() }), subtitles: session.model,
                               presentation: presentation, openSettings: { _ in }, embedded: embedded,
                               scroll: scroll ?? SubtitleCaptionScroll())
    }

    /// The overlay panel is 760 x 190 pt; it floats over whatever plays.
    private func renderOverlay(_ session: Session, name: String, width: CGFloat = 760, height: CGFloat = 190,
                               scroll: SubtitleCaptionScroll? = nil) throws {
        let frame = ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.20), Color(red: 0.20, green: 0.16, blue: 0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 0.35, green: 0.42, blue: 0.55).opacity(0.45)).frame(width: 260).blur(radius: 50)
                .offset(x: -220, y: -40)
            Circle().fill(Color(red: 0.55, green: 0.40, blue: 0.32).opacity(0.35)).frame(width: 200).blur(radius: 50)
                .offset(x: 260, y: 20)
            VStack {
                Spacer()
                view(session, embedded: false, scroll: scroll).frame(width: width, height: height)
                    // The panel edge, so anything drawn past it shows.
                    .border(Color.red.opacity(0.5))
            }
        }
        .frame(width: max(860, width + 100), height: max(300, height + 110))
        .environment(\.colorScheme, .dark)
        // An AppKit host draws the box's blur view (ImageRenderer cannot);
        // offscreen it has no window content to blur, so only its tint shows.
        let host = NSHostingView(rootView: frame)
        host.frame = NSRect(x: 0, y: 0, width: max(860, width + 100), height: max(300, height + 110))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directoryURL().appendingPathComponent(name))
    }

    private func renderToolbox(_ session: Session, name: String) throws {
        let pane = view(session, embedded: true)
            .padding(16)
            .frame(width: 360, height: 300, alignment: .topLeading)
            .background(Color(white: 0.13))
            .environment(\.colorScheme, .dark)
        try write(pane, to: directoryURL().appendingPathComponent(name))
    }

    private func directoryURL() -> URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["WHYTAP_TRANSLATION_RENDER_DIR"] ?? NSTemporaryDirectory())
    }

    private func write<V: View>(_ content: V, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
