import AppKit
import Carbon.HIToolbox
import CryptoKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The real hover drawer (`IslandDropModeHoverPanel`) hosted offscreen in a
/// never-shown panel, inside the same frame and glass surface `IslandView`
/// gives it. Measures the main thread's CPU time while the drawer animates a
/// removal, an addition and the More section, and writes frame strips.
/// Set WHYTAP_HOVER_MOTION_DIR to run it; it never shows a window.
@MainActor
final class IslandHoverDrawerMotionTests: XCTestCase {
    private final class Harness: ObservableObject {
        @Published var panelMode: IslandHoverPanelMode = .controls
        @Published var moreExpanded = false
        @Published var edgeWorkHeight: CGFloat = 600
    }

    private struct Drawer: View {
        @Environment(\.islandEdgeStyle) private var edge
        @ObservedObject var harness: Harness
        @ObservedObject var store: HoverLayoutStore
        let bridge: IslandHoverHitBridge
        let deps: Deps
        var width: CGFloat = 312
        var hostHeight: CGFloat = 640
        var onNotes: () -> Void = {}
        var onQuit: () -> Void = {}
        var onScreenshot: () -> Void = {}

        var body: some View {
            let height = IslandView.hoverPanelHeight(
                for: harness.panelMode, musicActive: false, toolCount: store.slots.count,
                moreTools: harness.moreExpanded ? store.unpinnedTools.count : nil, edge: edge,
                edgeWorkHeight: harness.edgeWorkHeight
            ) - IslandDropModeControl.detachedPanelGap
            VStack(spacing: 0) {
                IslandDropModeHoverPanel(
                    panelWidth: width, mode: .fast, selectedLanguage: nil, targetLanguage: nil,
                    meetingRecordingActive: false,
                    panelMode: $harness.panelMode, moreToolsExpanded: $harness.moreExpanded,
                    hoverHitBridge: bridge,
                    onSearchFocusChange: { _ in }, onVocabularyFocusChange: { _ in }, onSearchWillActivate: { _ in },
                    hoverStore: store, hotkeys: deps.hotkeys,
                    vocabularyViewModel: deps.vocab, fillerViewModel: deps.filler, caseViewModel: deps.caseVM,
                    onToggle: {}, onOpenSettings: {}, onOpenHotkeys: {}, onOpenHistory: { .clipboard },
                    historyCards: { _ in [] }, onSelectHistoryMode: { _ in }, onCopyHistoryCards: { _ in },
                    onHistoryPreviewAnchorChange: { _, _ in }, onPasteHistoryCards: { _ in },
                    historyPasteTargetName: { nil }, onOpenNotes: onNotes, onOpenScreenshot: onScreenshot,
                    onOpenHelp: {}, onQuit: onQuit,
                    moreRowLimit: edge ? EdgeCommandLayout.moreRows(pinned: store.slots.count, music: false, visibleHeight: harness.edgeWorkHeight)
                                       : IslandHoverMoreToolsLayout.maxVisibleRows,
                    onSelectLanguage: { _ in }, onSelectOutputLanguage: { _ in }
                )
                .frame(width: width, height: height)
                .modifier(GlassIfWanted())
                Spacer(minLength: 0)
            }
            .frame(width: width, height: hostHeight, alignment: .top)
            .coordinateSpace(name: IslandView.hoverZoneSpace)
            .overlay(alignment: .topLeading) {
                IslandHoverFloatingLayer(stage: bridge.stage, motion: bridge.motion)
            }
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
        }
    }

    private struct GlassIfWanted: ViewModifier {
        func body(content: Content) -> some View {
            if ProcessInfo.processInfo.environment["WHYTAP_HOVER_MOTION_NO_GLASS"] != nil {
                content.background(Color(white: 0.15))
            } else {
                content.islandHoverGlassSurface()
            }
        }
    }

    private struct Deps {
        let hotkeys: HotkeyPreferences
        let vocab: IslandVocabularyViewModel
        let filler: IslandFillerViewModel
        let caseVM: CaseViewModel
    }

    private struct MemoryVault: CaseVaultStoring {
        func load(using key: SymmetricKey) throws -> CaseVaultPayload { CaseVaultPayload() }
        func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws {}
        func reset() throws {}
    }

    private struct Keys: CaseVaultKeyProviding {
        func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
    }

    private final class NoAuth: CaseAuthenticating {
        func authenticate(reason: String) async throws {}
    }

    private var suiteName = ""
    /// How the drawer's strip toggles More (`toggleMoreTools`); nil reproduces
    /// the toggle before 2026-11-27, which changed the drawer's height unanimated.
    static var toggleAnimation: Animation? {
        ProcessInfo.processInfo.environment["WHYTAP_HOVER_MOTION_UNANIMATED_TOGGLE"] != nil
            ? nil : IslandHoverHitBridge.reorderAnimation
    }

    override func tearDown() async throws {
        if !suiteName.isEmpty { UserDefaults().removePersistentDomain(forName: suiteName) }
    }

    func testMeasureAndRenderDrawerMotion() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_HOVER_MOTION_DIR"] else {
            throw XCTSkip("Set WHYTAP_HOVER_MOTION_DIR to measure and render the drawer's motion")
        }
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        suiteName = "IslandHoverDrawerMotionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.inputLang, .notes, .meetingRecord, .hotkeys, .monitor, .vocab])
        let bridge = IslandHoverHitBridge()
        bridge.layoutStore = store
        bridge.setEnabled(true)
        let deps = Deps(
            hotkeys: HotkeyPreferences(defaults: defaults),
            vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
            filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
            caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                  authenticator: NoAuth())
        )
        let harness = Harness()
        let host = NSHostingView(rootView: Drawer(harness: harness, store: store, bridge: bridge, deps: deps))
        let size = NSSize(width: 312, height: 640)
        let window = NSPanel(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        defer { window.contentView = nil; window.close() }
        pump(host, seconds: 0.6)

        var report: [String] = [try measure("idle (no change)", host: host) {}]
        let scenarios: [(String, () -> Void, () -> Void)] = [
            ("remove", { _ = bridge.unpin(.notes) }, { _ = bridge.pin(.notes) }),
            ("add", { _ = bridge.pin(.filler) }, { _ = bridge.unpin(.filler) }),
            ("more-open", { withAnimation(Self.toggleAnimation) { harness.moreExpanded = true } },
             { harness.moreExpanded = false }),
            ("add-from-more", { harness.moreExpanded = true; _ = bridge.pin(.filler) },
             { _ = bridge.unpin(.filler); harness.moreExpanded = false }),
            ("more-close", { withAnimation(Self.toggleAnimation) { harness.moreExpanded = false } },
             { harness.moreExpanded = true }),
            ("more-open (second time)", { withAnimation(Self.toggleAnimation) { harness.moreExpanded = true } },
             { harness.moreExpanded = false }),
            ("reorder (reference)", { withAnimation(IslandHoverHitBridge.reorderAnimation) {
                _ = store.placeTool(.vocab, at: 0) } }, {}),
        ]
        let original = store.slots
        for (name, change, revertChange) in scenarios {
            let revert = {
                revertChange()
                var plain = Transaction(); plain.disablesAnimations = true
                withTransaction(plain) { store.replaceEditableSlots(with: original) }
            }
            if name == "add-from-more" { harness.moreExpanded = true; pump(host, seconds: 0.5) }
            report.append(try measure(name, host: host, change: change))
            revert(); pump(host, seconds: 0.6)
            if name == "add-from-more" { harness.moreExpanded = true; pump(host, seconds: 0.5) }
            try capture(name, host: host, destination: destination, change: change)
            revert(); pump(host, seconds: 0.6)
            if name == "more-close" { harness.moreExpanded = false; pump(host, seconds: 0.5) }
            if name == "add-from-more" { harness.moreExpanded = true; pump(host, seconds: 0.5) }
        }
        try renderDragFeedback(to: destination.appendingPathComponent("drag-feedback.png"))
        let text = report.joined(separator: "\n") + "\n"
        try text.write(to: destination.appendingPathComponent("motion-report.txt"), atomically: true, encoding: .utf8)
        print(text)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    private func pump(_ host: NSView, seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    /// Main-thread CPU time and the longest single update while the change
    /// animates for 500 ms (no captures in this pass).
    private func measure(_ name: String, host: NSView, change: () -> Void) throws -> String {
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = Date()
        var longest = 0.0
        var steps = 0
        change()
        while Date().timeIntervalSince(start) < 0.5 {
            let stepStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            longest = max(longest, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - stepStart) / 1e6)
            steps += 1
        }
        let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1e6
        return String(format: "%@: main-thread CPU %.1f ms over 500 ms, longest update %.1f ms, %d updates",
                      name, cpu, longest, steps)
    }

    /// A strip of frames at fixed moments after the change.
    private func capture(_ name: String, host: NSView, destination: URL, change: () -> Void) throws {
        let moments: [Double] = [0, 0.05, 0.1, 0.15, 0.22, 0.3, 0.45]
        var frames: [NSBitmapImageRep] = []
        let start = Date()
        change()
        for moment in moments {
            while Date().timeIntervalSince(start) < moment {
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 240))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
            }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            frames.append(rep)
        }
        try writeStrip(frames, to: destination.appendingPathComponent("\(name).png"))
    }

    /// The lifted tile inside the hover, outside it (letting go removes it)
    /// and puffing away after the release.
    private func renderDragFeedback(to url: URL) throws {
        let motion = IslandHoverReorderMotion()
        func tile(lifted: Bool, outside: Bool, vanished: Bool) -> some View {
            let control = IslandHoverPanelControl(title: "Notes", systemImage: "note.text", pdfResource: nil,
                                                  label: nil, circleSize: IslandHoverPanelControl.iconSize,
                                                  accessibilityLabel: "Notes", action: {})
            return IslandHoverFloatingTile(motion: outside ? Self.outsideMotion : motion, origin: CGPoint(x: 70, y: 50),
                                           settle: nil, lifted: lifted, vanished: vanished) { control }
                .frame(width: 140, height: 100)
        }
        let view = HStack(spacing: 0) {
            tile(lifted: true, outside: false, vanished: false)
            tile(lifted: true, outside: true, vanished: false)
            tile(lifted: true, outside: false, vanished: true)
        }
        .background(Color(white: 0.2))
        .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 420, height: 100),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 100)
        defer { window.contentView = nil; window.close() }
        pump(host, seconds: 0.5)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private static let outsideMotion: IslandHoverReorderMotion = {
        let motion = IslandHoverReorderMotion()
        motion.setOutside(true)
        return motion
    }()

    private func writeStrip(_ frames: [NSBitmapImageRep], to url: URL) throws {
        guard let first = frames.first else { return }
        let width = first.pixelsWide, height = first.pixelsHigh * 3 / 4
        let strip = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width * frames.count, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: strip)
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: width * frames.count, height: height).fill()
        for (index, frame) in frames.enumerated() {
            // The drawer is at the top of the host (bitmap y grows upward).
            let source = NSRect(x: 0, y: 0, width: width, height: height)
            frame.draw(in: NSRect(x: index * width, y: 0, width: width, height: height), from: source,
                       operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(strip.representation(using: .png, properties: [:])).write(to: url)
    }
}

extension IslandHoverDrawerMotionTests {
    func testEdgeToolSurfaces() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        suiteName = "IslandEdgeDrawer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.dropMode, .clipboard, .notes, .calendar, .meetingRecord, .caseVault,
                                          .notifs, .outputLang, .monitor, .tasks, .subtitles])
        let deps = Deps(hotkeys: HotkeyPreferences(defaults: defaults),
                        vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
                        filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
                        caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                              authenticator: NoAuth()))
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.monitorsHotkeyEvents = false
        let height = IslandView.hoverPanelHeight(for: .controls, musicActive: false, toolCount: store.slots.count, edge: true)
            - IslandDropModeControl.detachedPanelGap
        let drawer = Drawer(harness: Harness(), store: store, bridge: bridge, deps: deps,
                            width: 310, hostHeight: height).environment(\.islandEdgeStyle, true)
        try FeaturesFixture.render(drawer, size: NSSize(width: 310, height: height), dark: true,
                                   to: directory.appendingPathComponent("edge-tools.png"))
        let expanded = Harness()
        expanded.moreExpanded = true
        let moreHeight = IslandView.hoverPanelHeight(for: .controls, musicActive: false, toolCount: store.slots.count,
            moreTools: store.unpinnedTools.count, edge: true) - IslandDropModeControl.detachedPanelGap
        let more = Drawer(harness: expanded, store: store, bridge: bridge, deps: deps,
                          width: 310, hostHeight: moreHeight).environment(\.islandEdgeStyle, true)
        try FeaturesFixture.render(more, size: NSSize(width: 310, height: moreHeight), dark: true,
                                   to: directory.appendingPathComponent("edge-more.png"))
        let otherTools = store.unpinnedTools
        store.replaceEditableSlots(with: otherTools)
        let otherHeight = IslandView.hoverPanelHeight(for: .controls, musicActive: false, toolCount: store.slots.count,
            edge: true) - IslandDropModeControl.detachedPanelGap
        let other = Drawer(harness: Harness(), store: store, bridge: bridge, deps: deps,
                           width: 310, hostHeight: otherHeight).environment(\.islandEdgeStyle, true)
        try FeaturesFixture.render(other, size: NSSize(width: 310, height: otherHeight), dark: true,
                                   to: directory.appendingPathComponent("edge-other.png"))
        let query = "language"
        let matches = IslandHoverToolSearch.results(for: query)
        let searchHeight = IslandHoverToolSearch.searchBandHeight
            + CGFloat(matches.count) * (IslandHoverSearchResultsList.edgeRowHeight + 2) + 4
        let results = VStack(spacing: 6) {
            IslandHoverSearchField(text: .constant(query), onFocusChange: { _ in }, onCommand: { _ in })
                .frame(height: IslandHoverToolSearch.fieldHeight)
                .modifier(IslandToolSearchSurface(focused: true))
                .padding(.horizontal, 10).padding(.top, 6)
            IslandHoverSearchResultsList(query: query, matches: matches, selectedIndex: 0,
                                         bridge: bridge, hitContext: "preview", unreadNotifications: 0,
                                         onActivate: { _ in }, onHover: { _, _, _ in })
        }
        .frame(width: 310, height: searchHeight)
        .islandHoverGlassSurface()
        .background(Color(white: 0.32))
        .environment(\.islandEdgeStyle, true)
        try FeaturesFixture.render(results, size: NSSize(width: 310, height: searchHeight), dark: true,
                                   to: directory.appendingPathComponent("edge-search.png"))
        for dark in [true, false] {
            let view = VStack(spacing: 12) {
                ForEach(IslandPlacement.allCases, id: \.self) { mode in
                    IslandPlacementControl(selection: .constant(mode))
                }
                IslandPlacementControl(selection: .constant(.edge)).disabled(true)
            }.padding(16).background(MacSettingsTheme.segSel)
            try FeaturesFixture.render(view, size: NSSize(width: 226, height: 164), dark: dark,
                                       to: directory.appendingPathComponent("edge-switch-\(dark ? "dark" : "light").png"))
        }
    }

    /// Real drawer and hit targets, backed by temporary stores. The test
    /// panel never orders front, claims focus or registers a key.
    func testSetHotkeyInTheRealDrawer() throws {
        suiteName = "IslandHoverHotkeyDrawer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.dropMode, .clipboard, .notes, .calendar, .meetingRecord, .caseVault,
                                          .notifs, .outputLang, .monitor, .tasks, .subtitles])
        let deps = Deps(hotkeys: HotkeyPreferences(defaults: defaults),
                        vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
                        filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
                        caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                              authenticator: NoAuth()))
        let history = try XCTUnwrap(AppControlHotkeys.shortcut(from: "option+x"))
        XCTAssertEqual(deps.hotkeys.assignToolShortcut(.combo(.optionOne), to: .dropMode), .saved)
        XCTAssertEqual(deps.hotkeys.assignToolShortcut(history, to: .clipboard), .saved)
        let output = ProcessInfo.processInfo.environment["WHYTAP_HOVER_HOTKEY_RENDER_DIR"]
        let widths: [CGFloat] = output == nil ? [326] : [310, 312, 326, 390]
        let layouts = widths.map { (width: $0, edge: false) } + [(width: CGFloat(310), edge: true)]
        for (width, edge) in layouts {
            deps.hotkeys.assignToolShortcut(nil, to: .notes)
            let bridge = IslandHoverHitBridge()
            bridge.setEnabled(true)
            bridge.monitorsHotkeyEvents = false
            bridge.requestHotkeyFocus = { $0 }
            let height = IslandView.hoverPanelHeight(for: .controls, musicActive: false, toolCount: store.slots.count, edge: edge)
                - IslandDropModeControl.detachedPanelGap
            var opened = 0
            let drawer = Drawer(harness: Harness(), store: store, bridge: bridge, deps: deps,
                                width: width, hostHeight: height, onNotes: { opened += 1 })
                .environment(\.islandEdgeStyle, edge)
            let host = NSHostingView(rootView: drawer)
            let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            defer {
                bridge.setEnabled(false)
                window.contentView = nil
                window.close()
            }
            func snapshot(_ name: String) throws {
                // The fading 62 pt editor overlaps the hint sample above a 52 pt tile.
                // Verify hover immediately, then inspect pixels after its 150 ms exit.
                let closing = name == "confirmed" || name == "cancelled"
                if closing { XCTAssertNil(bridge.hoveredTile) }
                pump(host, seconds: output == nil && !closing ? 0.02 : 0.25)
                XCTAssertFalse(window.isVisible || window.isKeyWindow)
                guard let output else { return }
                let folder = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: folder.appendingPathComponent("hover-\(edge ? "edge-" : "")\(Int(width))-\(name).png"))
            }
            func click(_ point: NSPoint) {
                XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
                bridge.mouseUp(at: point, in: window, allowed: true)
            }
            func key(_ code: Int, _ modifiers: UInt32, down: Bool) {
                XCTAssertTrue(HotkeyRecordingCapture.redirect(code: UInt32(code), modifiers: modifiers, down: down))
            }
            pump(host, seconds: 0.46)
            let grid = try XCTUnwrap(bridge.regionFrame(.tile, in: window))
            func frame(_ tool: HoverTool) throws -> CGRect {
                try XCTUnwrap(bridge.targetFrame(.init(surface: .tile, tool: tool), in: window))
            }
            let drop = try frame(.dropMode)
            let historyFrame = try frame(.clipboard)
            let notesFrame = try frame(.notes)
            let record = try frame(.meetingRecord)
            let notes = NSPoint(x: notesFrame.midX, y: notesFrame.midY)

            // Measure actual pixels above the capsules. The sample is inside
            // the keycaps, outside the button, and excludes the footer.
            func showsHint(over tile: CGRect) throws -> Bool {
                let area = host.convert(CGRect(x: tile.midX - 18, y: tile.maxY + 3,
                                               width: 36, height: 10), from: nil)
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: rep)
                // A glyph on a dark cap has a broad brightness range.
                // Ignore small changes in glass and shadows during editing.
                var low: CGFloat = 1, high: CGFloat = 0
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide {
                        let value = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent)
                        low = min(low, value)
                        high = max(high, value)
                    }
                }
                return high - low > 0.25
            }
            try snapshot("empty")
            for tile in [drop, historyFrame, notesFrame, record] {
                XCTAssertFalse(try showsHint(over: tile))
            }
            bridge.noteTileHover(.dropMode, inside: true)
            try snapshot("drop")
            XCTAssertTrue(try showsHint(over: drop))
            XCTAssertFalse(try showsHint(over: historyFrame))
            bridge.noteTileHover(.clipboard, inside: true)
            bridge.noteTileHover(.dropMode, inside: false)
            try snapshot("history")
            XCTAssertFalse(try showsHint(over: drop))
            XCTAssertTrue(try showsHint(over: historyFrame))
            bridge.noteTileHover(.clipboard, inside: false)
            try snapshot("outside")
            XCTAssertFalse(try showsHint(over: drop))
            XCTAssertFalse(try showsHint(over: historyFrame))
            bridge.noteTileHover(.meetingRecord, inside: true)
            try snapshot("primary")
            XCTAssertTrue(try showsHint(over: record))
            bridge.setEnabled(false)
            bridge.setEnabled(true)
            try snapshot("reopened")
            XCTAssertFalse(try showsHint(over: record))
            XCTAssertEqual(try frame(.dropMode), drop)
            XCTAssertEqual(try frame(.clipboard), historyFrame)
            XCTAssertEqual(try frame(.notes), notesFrame)
            XCTAssertEqual(try frame(.meetingRecord), record)
            bridge.noteTileHover(.notes, inside: true)
            try snapshot("unassigned")
            XCTAssertFalse(try showsHint(over: notesFrame))
            let target = try XCTUnwrap(bridge.contextMenuTarget(at: notes, in: window, allowed: true))
            XCTAssertEqual(target.tool, .notes)
            let items = IslandHoverToolMenu.items(for: target, slots: store.slots)
            let menu = IslandHoverToolMenu.menu(for: items, bridge: bridge)
            bridge.toolMenuWillOpen()
            menu.performActionForItem(at: 0)
            bridge.toolMenuDidClose()
            bridge.noteTileHover(.dropMode, inside: true)
            try snapshot("record")
            XCTAssertNil(bridge.hoveredTile)
            XCTAssertFalse(try showsHint(over: drop))
            let cell = try XCTUnwrap(bridge.regionFrame(.hotkeyEditor, in: window))
            XCTAssertEqual(cell.midX, notes.x, accuracy: 1)
            XCTAssertEqual(cell.midY, notes.y, accuracy: 1)
            XCTAssertTrue(grid.contains(cell))
            let check = NSPoint(x: cell.midX + 17, y: cell.midY - 11)
            key(kVK_ANSI_M, UInt32(optionKey), down: true)
            key(kVK_ANSI_M, UInt32(optionKey), down: false)
            try snapshot("conflict")
            XCTAssertFalse(bridge.mouseDown(at: check, in: window, allowed: true))
            XCTAssertNil(deps.hotkeys.toolShortcuts[.notes])
            key(kVK_ANSI_D, UInt32(optionKey), down: true)
            try snapshot("held")
            key(kVK_ANSI_D, UInt32(optionKey), down: false)
            try snapshot("review")
            XCTAssertNil(deps.hotkeys.toolShortcuts[.notes])
            XCTAssertTrue(bridge.mouseDown(at: check, in: window, allowed: true))
            XCTAssertEqual(bridge.pressedID, .init(hotkey: .confirm))
            try snapshot("pressed")
            bridge.mouseUp(at: check, in: window, allowed: true)
            try snapshot("confirmed")
            XCTAssertNil(bridge.hotkeyEditor)
            XCTAssertFalse(try showsHint(over: notesFrame))
            bridge.noteTileHover(.notes, inside: true)
            try snapshot("saved")
            XCTAssertTrue(try showsHint(over: notesFrame))
            XCTAssertEqual(deps.hotkeys.toolShortcuts[.notes], .combo(.optionD))
            XCTAssertTrue(bridge.editHotkey(for: .notes))
            let all = UInt32(controlKey | optionKey | shiftKey | cmdKey)
            key(kVK_ForwardDelete, all, down: true)
            key(kVK_ForwardDelete, all, down: false)
            try snapshot("long")
            let tab = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     characters: "\t", charactersIgnoringModifiers: "\t",
                                                     isARepeat: false, keyCode: UInt16(kVK_Tab)))
            bridge.hotkeyEditor?.handle(tab)
            try snapshot("focus")
            click(NSPoint(x: cell.midX - 17, y: cell.midY - 11))
            XCTAssertNil(bridge.hotkeyEditor)
            XCTAssertEqual(deps.hotkeys.toolShortcuts[.notes], .combo(.optionD))
            XCTAssertEqual(opened, 0)
            try snapshot("cancelled")
            XCTAssertNil(bridge.hoveredTile)
            XCTAssertFalse(try showsHint(over: notesFrame))
            XCTAssertEqual(try frame(.notes), notesFrame)
            pump(host, seconds: 0.2)
            click(notes)
            XCTAssertEqual(opened, 1)
        }
    }
}

extension IslandHoverDrawerMotionTests {
    /// Use the real activation path, but never quit, start a capture, register
    /// a shortcut or activate a window. All stores are temporary.
    func testMoreLaunchesFromTheRealDrawerAndOnlyThePlusPins() throws {
        suiteName = "IslandMoreActions.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = HoverLayoutStore(defaults: defaults)
        let more: [HoverTool] = [.vocab, .filler, .inputLang, .outputLang, .brightness, .translate,
                                 .quit, .screenshot, .help]
        store.replaceEditableSlots(with: HoverTool.allCases.filter { !more.contains($0) })
        let initial = store.slots
        let deps = Deps(hotkeys: HotkeyPreferences(defaults: defaults),
                        vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
                        filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
                        caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                              authenticator: NoAuth()))
        XCTAssertEqual(deps.hotkeys.assignToolShortcut(.combo(.optionD), to: .quit), .saved)
        let shortcuts = deps.hotkeys.configuration
        let harness = Harness()
        harness.moreExpanded = true
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.monitorsHotkeyEvents = false
        var calls: [HoverTool] = []
        let drawer = Drawer(harness: harness, store: store, bridge: bridge, deps: deps, width: 326,
                            onQuit: { calls.append(.quit) }, onScreenshot: { calls.append(.screenshot) })
        let host = NSHostingView(rootView: drawer)
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 326, height: 640),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            bridge.setEnabled(false)
            window.contentView = nil
            window.close()
        }
        pump(host, seconds: 0.55)
        func click(_ id: IslandHoverHitTargetID) throws {
            let frame = try XCTUnwrap(bridge.targetFrame(id, in: window))
            let point = NSPoint(x: frame.midX, y: frame.midY)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
            XCTAssertEqual(bridge.pressedID, id)
            bridge.mouseUp(at: point, in: window, allowed: true)
            XCTAssertNil(bridge.pressedID)
        }
        try click(.init(surface: .moreTools, tool: .quit))
        try click(.init(surface: .moreTools, tool: .screenshot))
        XCTAssertEqual(calls, [.quit, .screenshot])
        try click(.init(surface: .moreTools, tool: .outputLang))
        XCTAssertEqual(harness.panelMode, .controls, "Fast mode must not open the Smart output picker")
        try click(.init(surface: .moreTools, tool: .inputLang))
        XCTAssertEqual(harness.panelMode, .languagePicker)
        XCTAssertEqual(store.slots, initial)
        pump(host, seconds: 0.24)
        XCTAssertNil(bridge.targetFrame(.init(pin: .quit), in: window))
        harness.panelMode = .controls
        pump(host, seconds: 0.3)
        try click(.init(pin: .quit))
        pump(host, seconds: 0.45)
        XCTAssertEqual(calls, [.quit, .screenshot])
        XCTAssertEqual(store.slots, Array(initial.dropLast()) + [.quit, .settings])
        XCTAssertEqual(HoverLayoutStore(defaults: defaults).slots, store.slots)
        XCTAssertEqual(deps.hotkeys.configuration, shortcuts)
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).configuration, shortcuts)
        XCTAssertNil(bridge.targetFrame(.init(pin: .quit), in: window))
        XCTAssertNotNil(bridge.targetFrame(.init(surface: .moreTools, tool: .screenshot), in: window))
        XCTAssertTrue(bridge.holdsDrawer)
        harness.moreExpanded = false
        pump(host, seconds: 0.24)
        XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .screenshot), in: window))
        XCTAssertNil(bridge.targetFrame(.init(pin: .screenshot), in: window))
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }
}

extension IslandHoverDrawerMotionTests {
    /// Real More tools layout, native geometry and fake keyboard input.
    /// No system hotkeys, real defaults, activation or quit.
    func testBindHotkeyInMoreTools() throws {
        for width: CGFloat in [310, 326] { try verifyMoreEditor(width: width) }
        try verifyMoreEditor(width: 310, edge: true)
    }

    private func verifyMoreEditor(width: CGFloat, edge: Bool = false) throws {
        let suite = "MoreHotkey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        let more: [HoverTool] = [.vocab, .filler, .inputLang, .hotkeys, .brightness, .translate,
                                 .quit, .screenshot, .help]
        store.replaceEditableSlots(with: HoverTool.allCases.filter { !more.contains($0) })
        let initial = store.slots
        let keys = HotkeyPreferences(defaults: defaults)
        let deps = Deps(hotkeys: keys,
                        vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
                        filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
                        caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                              authenticator: NoAuth()))
        let harness = Harness()
        harness.moreExpanded = true
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.monitorsHotkeyEvents = false
        var focus: [Bool] = []
        bridge.requestHotkeyFocus = { focus.append($0); return $0 }
        var calls: [HoverTool] = []
        let drawer = Drawer(harness: harness, store: store, bridge: bridge, deps: deps, width: width,
                            onQuit: { calls.append(.quit) }, onScreenshot: { calls.append(.screenshot) })
            .environment(\.islandEdgeStyle, edge)
        let host = NSHostingView(rootView: drawer)
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: 640),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            bridge.setEnabled(false)
            window.contentView = nil
            window.close()
        }
        let output = ProcessInfo.processInfo.environment["WHYTAP_MORE_HOTKEY_RENDER_DIR"]
        pump(host, seconds: 0.55)
        let list = try XCTUnwrap(bridge.regionFrame(.moreTools, in: window))
        func snapshot(_ name: String) throws {
            pump(host, seconds: 0.21)
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            XCTAssertEqual(bridge.regionFrame(.moreTools, in: window), list)
            guard let output else { return }
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let area = host.convert(CGRect(x: 0, y: list.minY, width: width,
                                           height: list.height + IslandHoverControlsLayout.descriptionHeight + 1), from: nil)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
            host.cacheDisplay(in: area, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("bind-\(edge ? "edge-" : "")\(Int(width))-\(name).png"))
        }
        func frame(_ id: IslandHoverHitTargetID) throws -> CGRect {
            try XCTUnwrap(bridge.targetFrame(id, in: window))
        }
        func begin(_ tool: HoverTool) throws {
            let item = try frame(.init(surface: .moreTools, tool: tool))
            let point = NSPoint(x: item.midX, y: item.midY)
            let target = try XCTUnwrap(bridge.contextMenuTarget(at: point, in: window, allowed: true))
            let items = IslandHoverToolMenu.items(for: target, slots: store.slots)
            XCTAssertEqual(items.map(\.title), ["Bind Hotkey", "Add to Hover"])
            bridge.toolMenuWillOpen()
            IslandHoverToolMenu.menu(for: items, bridge: bridge).performActionForItem(at: 0)
            XCTAssertNil(bridge.hotkeyEditor)
            bridge.toolMenuDidClose()
            XCTAssertEqual(bridge.hotkeyEditor?.tool, tool)
            XCTAssertEqual(bridge.hotkeyEditor?.surface, .moreTools)
        }
        func key(_ code: Int, _ modifiers: UInt32 = UInt32(optionKey)) {
            for down in [true, false] {
                XCTAssertTrue(HotkeyRecordingCapture.redirect(code: UInt32(code), modifiers: modifiers, down: down))
            }
        }
        func keyDown(_ code: Int) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code)))
            XCTAssertNil(try XCTUnwrap(bridge.hotkeyEditor).handle(event))
        }
        func click(_ id: IslandHoverHitTargetID) throws {
            let rect = try frame(id)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
            XCTAssertEqual(bridge.pressedID, id)
            bridge.mouseUp(at: point, in: window, allowed: true)
        }
        let save = IslandHoverHitTargetID(hotkey: .confirm, surface: .moreTools)
        let cancel = IslandHoverHitTargetID(hotkey: .cancel, surface: .moreTools)
        let all = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        try snapshot("idle")
        try begin(.quit)
        try snapshot("record")
        let small = try XCTUnwrap(bridge.regionFrame(.hotkeyEditor, in: window))
        XCTAssertEqual(small.width, IslandHoverControlsLayout.tileWidth(panelWidth: width), accuracy: 1)
        XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .screenshot), in: window))
        XCTAssertNil(bridge.targetFrame(.init(pin: .screenshot), in: window))
        key(kVK_ANSI_M)
        try snapshot("conflict")
        XCTAssertNil(bridge.targetFrame(save, in: window))
        XCTAssertFalse(bridge.hotkeyEditor?.canConfirm ?? true)
        key(kVK_ANSI_D)
        try snapshot("short")
        try keyDown(kVK_Tab)
        XCTAssertEqual(bridge.hotkeyEditor?.focused, .confirm)
        try snapshot("focused")
        XCTAssertNil(keys.toolShortcuts[.quit])
        try click(save)
        try snapshot("after")
        bridge.noteTileHover(.meetingRecord, inside: true)
        bridge.hoveredMoreControl = .init(surface: .moreTools, tool: .quit)
        bridge.noteTileHover(.meetingRecord, inside: false)
        XCTAssertEqual(bridge.hoveredMoreControl?.tool, .quit)
        try snapshot("saved-hover")
        XCTAssertNil(bridge.hoveredTile)
        bridge.hoveredMoreControl = .init(pin: .quit)
        try snapshot("pin-hover")
        bridge.notePointer(inside: false)
        XCTAssertNil(bridge.hoveredMoreControl)
        try snapshot("outside")
        XCTAssertEqual(keys.toolShortcuts[.quit], .combo(.optionD))
        XCTAssertEqual(store.slots, initial)
        XCTAssertTrue(calls.isEmpty)
        try begin(.quit)
        key(kVK_ForwardDelete, all)
        try snapshot("long")
        try click(cancel)
        try snapshot("cancel")
        XCTAssertEqual(keys.toolShortcuts[.quit], .combo(.optionD))
        // The middle column expands over Help. The old label is now
        // inert and the old plus sits under the editor's checkmark.
        let help = IslandHoverHitTargetID(surface: .moreTools, tool: .help)
        let pinHelp = IslandHoverHitTargetID(pin: .help)
        let name = try frame(help)
        let plus = try frame(pinHelp)
        let namePoint = NSPoint(x: name.midX, y: name.midY)
        let plusPoint = NSPoint(x: plus.midX, y: plus.midY)
        try begin(.screenshot)
        key(kVK_ForwardDelete, all)
        try snapshot("middle")
        let expanded = try XCTUnwrap(bridge.regionFrame(.hotkeyEditor, in: window))
        XCTAssertTrue(expanded.contains(namePoint))
        XCTAssertTrue(expanded.contains(plusPoint))
        XCTAssertNil(bridge.targetFrame(help, in: window))
        XCTAssertNil(bridge.targetFrame(pinHelp, in: window))
        XCTAssertNil(bridge.contextMenuTarget(at: plusPoint, in: window, allowed: true))
        XCTAssertFalse(bridge.mouseDown(at: namePoint, in: window, allowed: true))
        bridge.mouseUp(at: namePoint, in: window, allowed: true)
        XCTAssertTrue(bridge.mouseDown(at: plusPoint, in: window, allowed: true))
        XCTAssertEqual(bridge.pressedID, save)
        try snapshot("pressed")
        bridge.mouseDragged(at: namePoint, in: window, allowed: true)
        bridge.mouseUp(at: namePoint, in: window, allowed: true)
        XCTAssertTrue(bridge.hotkeyEditor?.canConfirm == true)
        try keyDown(kVK_Escape)
        try snapshot("escape")
        XCTAssertTrue(harness.moreExpanded)
        XCTAssertNil(keys.toolShortcuts[.screenshot])
        XCTAssertEqual(try frame(help), name)
        XCTAssertEqual(try frame(pinHelp), plus)
        try begin(.inputLang)
        key(kVK_ForwardDelete, all)
        try snapshot("right")
        try click(save)
        XCTAssertEqual(keys.toolShortcuts[.inputLang]?.contents.count, 5)
        bridge.hoveredMoreControl = .init(surface: .moreTools, tool: .inputLang)
        try snapshot("long-hover")
        XCTAssertEqual(focus, Array(repeating: [true, false], count: 4).flatMap { $0 })
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(store.slots, initial)
        XCTAssertTrue(harness.moreExpanded)

        // A VoiceOver action can originate below the three visible rows.
        // The entire recorder, including its buttons, must scroll into view.
        store.replaceEditableSlots(with: [.notes, .screenshot])
        pump(host, seconds: 0.42)
        if edge {
            // With a single pinned row the whole catalog fits. Shrink the work
            // area to exercise the scroll-to-editor path on Edge, too.
            XCTAssertNotNil(bridge.targetFrame(.init(surface: .moreTools, tool: .quit), in: window))
            harness.edgeWorkHeight = 350
            pump(host, seconds: 0.42)
        }
        let viewport = try XCTUnwrap(bridge.regionFrame(.moreTools, in: window))
        let limit = edge ? EdgeCommandLayout.moreRows(pinned: store.slots.count, music: false,
                                                        visibleHeight: harness.edgeWorkHeight)
                         : IslandHoverMoreToolsLayout.maxVisibleRows
        XCTAssertTrue(IslandHoverMoreToolsLayout.requiresScrolling(toolCount: store.unpinnedTools.count, limit: limit))
        XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .quit), in: window))
        XCTAssertTrue(bridge.editHotkey(for: .quit, in: .moreTools))
        key(kVK_ANSI_S)
        pump(host, seconds: 0.3)
        XCTAssertTrue(viewport.contains(try frame(save)))
        XCTAssertTrue(viewport.contains(try frame(cancel)))
        harness.moreExpanded = false
        pump(host, seconds: 0.22)
        XCTAssertNil(bridge.hotkeyEditor)
        XCTAssertNil(bridge.hoveredMoreControl)
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertEqual(keys.toolShortcuts[.quit], .combo(.optionD))
        XCTAssertTrue(calls.isEmpty)
    }
}
