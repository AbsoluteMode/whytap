import AppKit
import Carbon.HIToolbox
import CryptoKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeCommandTests: XCTestCase {
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]

    func testEdgeSymbolsAreAvailableAndIdentifyTheModeAndLanguage() {
        for mode in TranscriptionMode.allCases {
            for tool in HoverTool.allCases {
                let name = tool.edgeSymbol(mode: mode)
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
            }
            XCTAssertNotEqual(HoverTool.inputLang.edgeSymbol(mode: mode), HoverTool.outputLang.edgeSymbol(mode: mode))
            XCTAssertTrue(HoverTool.dropMode.edgeTitle(mode: mode).contains(IslandDropModeControl.label(for: mode)))
        }
    }

    func testFieldAndKeyboardFocusUseFillWithoutAnOutline() throws {
        func check<V: View>(_ view: V, file: StaticString = #filePath, line: UInt = #line) throws {
            let host = NSHostingView(rootView: view.frame(width: 100, height: 32)
                .padding(4).background(Color.black).environment(\.colorScheme, .dark))
            host.frame = NSRect(x: 0, y: 0, width: 108, height: 40)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let x = bitmap.pixelsWide / 2
            let scale = bitmap.pixelsHigh / 40
            let fill = try XCTUnwrap(bitmap.colorAt(x: x, y: 20 * scale))
            XCTAssertNotEqual(fill, bitmap.colorAt(x: x, y: 0), file: file, line: line)
            // The first pixel of the flat top and bottom must match the field interior.
            for y in [4 * scale, 36 * scale - 1] {
                XCTAssertEqual(bitmap.colorAt(x: x, y: y), fill, file: file, line: line)
            }
        }
        try check(Color.clear.modifier(EdgeEditorSurface()).environment(\.islandEdgeStyle, true))
        try check(Color.clear.modifier(IslandFieldSurface(radius: 10)))
        try check(IslandHoverBackSurface(focused: true))
    }

    func testEveryCommandKeepsItsOwnDestination() {
        let modes = IslandHoverPanelMode.allCases
        let embedded = Set(modes.compactMap(\.edgeTool))
        let actions: Set<HoverTool> = [.dropMode, .hotkeys, .notes, .meetingRecord, .translate,
                                       .subtitles, .quit, .settings, .screenshot, .help]
        XCTAssertEqual(modes.filter { $0.edgeTool == nil }, [.controls, .edgeShortcuts])
        XCTAssertEqual(embedded.count, modes.count - 2)
        XCTAssertEqual(embedded.union(actions), Set(HoverTool.allCases))
        XCTAssertTrue(embedded.isDisjoint(with: actions))
        for tool in embedded {
            guard case .openPanel(let panel) = HoverSlotRouter.effect(for: tool) else {
                return XCTFail("No panel for \(tool)")
            }
            XCTAssertEqual(IslandView.panelMode(for: panel, mode: .smart).edgeTool, tool)
            let fast = IslandView.panelMode(for: panel, mode: .fast)
            XCTAssertEqual(fast.edgeTool, tool == .outputLang ? nil : tool)
        }
    }

    func testLanguageChooserPreservesVariantsAndSearchesByCodeOrNativeName() throws {
        let english = try XCTUnwrap(AppLanguage.find(code: "en"))
        let russian = try XCTUnwrap(AppLanguage.find(code: "ru"))
        for leading in [IslandLanguageControl.autoOption(), IslandLanguageControl.offOption()] {
            func matches(_ text: String) -> [IslandLanguageOption] {
                EdgeLanguagePicker.choices(selected: english, leading: leading, query: text)
            }
            let options = matches("")
            XCTAssertEqual(options.first?.id, leading.id)
            XCTAssertEqual(options.dropFirst().first?.language, english)
            XCTAssertEqual(options.count, AppLanguage.all.count + 1)
            XCTAssertEqual(Set(options.map(\.id)).count, options.count)
            XCTAssertEqual(matches("  RU ").first?.language, russian)
            XCTAssertEqual(matches(russian.displayName).first?.language, russian)
            XCTAssertTrue(matches("zzzzzz").isEmpty)
        }
    }

    func testMotionSettlesOnceWithoutReversingOrOvershooting() {
        for mode in IslandHoverPanelMode.allCases {
            let motion = EdgeCommandMotion(mode)
            let frames = Int(ceil(60 * motion.duration))
            let phases = (0...frames).map { tick in
                EdgeCommandMotion.curve.value(at: min(1, Double(tick) / 60 / motion.duration))
            }
            XCTAssertEqual(phases.first, 0)
            XCTAssertEqual(phases.last, 1)
            for (p, q) in zip(phases, phases.dropFirst()) {
                XCTAssertGreaterThanOrEqual(q, p)
                XCTAssertLessThanOrEqual((q - p) * motion.travel, 3.2)
            }
        }
    }

    func testShortAndTallCommandsIgnoreTheNumberOfShortcuts() {
        for mode in IslandHoverPanelMode.allCases where mode != .controls {
            let one = IslandView.hoverPanelHeight(for: mode, toolCount: 1, edge: true)
            let many = IslandView.hoverPanelHeight(for: mode, toolCount: 15, edge: true)
            XCTAssertEqual(one, many, "\(mode)")
            let stale = EdgeContentHeight(mode: .controls, height: 900)
            XCTAssertEqual(one, IslandView.hoverPanelHeight(for: mode, toolCount: 1,
                                                            edge: true, measured: stale))
            for side in sides {
                let motion = EdgeCommandMotion(mode)
                let delta = motion.offset(from: side)
                XCTAssertEqual(side.horizontal ? delta.width : delta.height, 0)
                XCTAssertEqual(hypot(delta.width, delta.height), motion.travel)
                XCTAssertTrue((0.2...0.27).contains(motion.duration))
            }
        }
    }

    func testHistoryAndPlannerPreviewsFitBetweenTheHostTopAndDock() {
        let area = CGRect(x: -1580, y: -300, width: 800, height: 600)
        for side in sides {
            for fraction: CGFloat in [0, 0.47, 0.5, 0.94, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                for tool in [HoverTool.clipboard, .tasks, .calendar] {
                    let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true, command: tool)
                    let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                        presentation: EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight),
                        bandHeight: 208, wingWidth: 0, answerSize: .zero)
                    let range = EdgeCommandLayout.previewRange(compact: layout.compact, in: area)
                    let width = HistoryHoverPreviewPolicy.bubbleWidth
                    for height: CGFloat in [52, 200, 384, 900] {
                        let top = EdgePreviewPlacement.top(row: 170, height: height, in: range)
                        let visible = min(height, range.upperBound - range.lowerBound)
                        let bubble = CGRect(x: edge.opensRight ? layout.drawer.maxX + 8 : layout.drawer.minX - width - 8,
                            y: layout.compact.maxY - top - visible, width: width, height: visible)
                        XCTAssertTrue(area.contains(bubble), "\(edge) \(bubble)")
                        XCTAssertFalse(layout.drawer.intersects(bubble))
                    }
                }
            }
        }
    }

    func testMoreUsesAllAvailableRowsWithoutCrowdingTheRing() {
        for available: CGFloat in [600, 700, 812, 1024] {
            for pinned in 1...HoverTool.allCases.count {
                let limit = EdgeCommandLayout.moreRows(pinned: pinned, visibleHeight: available)
                let rest = HoverTool.allCases.count - pinned
                let height = IslandView.hoverPanelHeight(for: .controls, toolCount: pinned,
                    moreTools: rest, edge: true, edgeWorkHeight: available)
                let visible = height - IslandDropModeControl.detachedPanelGap
                XCTAssertLessThanOrEqual(visible + EdgeCommandLayout.ringInset + EdgeCommandLayout.outerInset, available)
                XCTAssertFalse(IslandHoverMoreToolsLayout.requiresScrolling(toolCount: rest, limit: limit))
            }
        }
        XCTAssertEqual(EdgeCommandLayout.moreRows(pinned: 12, visibleHeight: 600), 4)
    }

    func testSearchStaysStillWhileTheResultsShrink() {
        let area = CGRect(x: 1250.5, y: -112.5, width: 1024, height: 600)
        let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true)
        for side in sides {
            for fraction: CGFloat in [0, 0.125, 0.47, 0.5, 0.9, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let presentation = EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight)
                for answer in [CGSize.zero, CGSize(width: EdgeAnchor.answerWidth, height: 480)] {
                    var fieldY: CGFloat?
                    for height: CGFloat? in [nil, 306, 150, 98, 128, nil] {
                        let band = IslandView.hoverPanelHeight(for: .controls, toolCount: 12,
                            edge: true, measured: height.map { .init(mode: .controls, height: $0) })
                        let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                            presentation: presentation, bandHeight: band, wingWidth: 0, answerSize: answer)
                        let edgeY = edge.searchAtBottom ? layout.drawer.minY : layout.drawer.maxY
                        if let fieldY {
                            XCTAssertEqual(edgeY, fieldY, accuracy: 1, "\(side) \(fraction) \(answer)")
                        }
                        fieldY = edgeY
                    }
                }
            }
        }
    }

    func testFilteringFromMoreKeepsTheFieldOnShortSideEdges() {
        let area = CGRect(x: -1056, y: 170, width: 1024, height: 600)
        let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true)
        for side in [IslandPosition.left, .right] {
            for fraction: CGFloat in [0.47, 0.5] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let expanded = IslandView.hoverPanelHeight(for: .controls,
                    toolCount: 12, moreTools: 10, edge: true, edgeWorkHeight: area.height)
                let presentation = EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight,
                    fullToolsHeight: expanded - IslandDropModeControl.detachedPanelGap)
                func fieldEdge(_ band: CGFloat) -> CGFloat {
                    let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                        presentation: presentation, bandHeight: band, wingWidth: 0, answerSize: .zero)
                    return edge.searchAtBottom ? layout.drawer.minY : layout.drawer.maxY
                }
                let one = IslandView.hoverPanelHeight(for: .controls, toolCount: 12,
                    moreTools: 10, edge: true, edgeWorkHeight: area.height, measured: .init(mode: .controls, height: 98))
                XCTAssertEqual(fieldEdge(expanded), fieldEdge(one), accuracy: 1)
            }
        }
    }

    func testMeasuredHistoryKeepsEveryRowAndItsFooterInsideTheScreenAndHitRegion() {
        let work = CGRect(x: -1480, y: -430, width: 1440, height: 812)
        let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true,
                                command: .clipboard)
        for side in sides {
            for fraction: CGFloat in [0, 0.04, 0.5, 0.96, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let presentation = EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight)
                for count in [0, 1, 5, 8] {
                    for selected in [false, true] {
                        for canPaste in [false, true] {
                            let height = HistoryHoverView.edgeHeight(count: count, selected: selected, canPaste: canPaste)
                            let band = IslandView.hoverPanelHeight(for: .history, edge: true,
                                measured: EdgeContentHeight(mode: .history, height: height))
                            let layout = EdgeCommandLayout(anchor: edge, in: work, compact: edge.compactFrame(in: work),
                                presentation: presentation, bandHeight: band, wingWidth: 0, answerSize: .zero)
                            let shift = EdgeCommandLayout.drawerInset(anchor: edge, bandHeight: band, answerHeight: 0)
                            let hit = IslandHoverPanelHitZone(compactFrame: layout.compact.offsetBy(dx: 0, dy: -shift),
                                                             bandHeight: band).drawerFrame
                            XCTAssertTrue(work.contains(layout.drawer))
                            XCTAssertTrue(layout.drawer.contains(hit))
                            XCTAssertEqual(hit.height, height, accuracy: 0.1)
                        }
                    }
                }
            }
        }
    }

    func testActualCommandAndCompanionFitAtCornersAndFollowTheHitRegion() {
        let screens = [CGRect(x: -1480, y: -430, width: 1440, height: 812),
                       CGRect(x: 1250.5, y: -112.5, width: 1024, height: 600)]
        let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true)
        for area in screens {
            for side in sides {
                for fraction: CGFloat in [0, 0.125, 0.47, 0.5, 0.9, 1] {
                    let edge = EdgeAnchor(side: side, fraction: fraction)
                    let frame = edge.fanFrame(in: area)
                    let ring = EdgeFanLayout(anchor: edge, slots: [], in: area).rect(.orb, open: true)
                        .offsetBy(dx: frame.minX, dy: frame.minY)
                    for mode in IslandHoverPanelMode.allCases {
                        var status = fan
                        status.command = mode.edgeTool
                        let presentation = EdgePresentation(fan: status, showsIsland: true, wide: false, leading: edge.opensRight)
                        for answer in [CGSize.zero, CGSize(width: EdgeAnchor.answerWidth, height: 480)] {
                            let band = IslandView.hoverPanelHeight(for: mode, toolCount: 12,
                                moreTools: mode == .controls ? 10 : nil, edge: true, edgeWorkHeight: area.height)
                            let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                                presentation: presentation, bandHeight: band, wingWidth: 0, answerSize: answer)
                            let shift = EdgeCommandLayout.drawerInset(anchor: edge, bandHeight: band, answerHeight: answer.height)
                            let hit = IslandHoverPanelHitZone(compactFrame: layout.compact.offsetBy(dx: 0, dy: -shift),
                                bandHeight: band).drawerFrame
                            let detail = "\(side) \(fraction) \(mode) answer \(answer) \(area) \(layout)"
                            XCTAssertTrue(layout.row.isNull)
                            XCTAssertTrue(layout.drawer.contains(hit), detail)
                            XCTAssertEqual(layout.drawer.minY, hit.minY, accuracy: 0.1)
                            XCTAssertTrue(area.contains(layout.drawer), detail)
                            XCTAssertFalse(ring.intersects(layout.drawer), detail)
                            if answer != .zero {
                                XCTAssertTrue(area.contains(layout.answer), detail)
                                if edge.searchAtBottom && shift > 0 {
                                    XCTAssertEqual(layout.answer.minY, hit.minY, accuracy: 0.1, detail)
                                }
                                XCTAssertFalse(layout.drawer.intersects(layout.answer), detail)
                                XCTAssertFalse(ring.intersects(layout.answer), detail)
                            }
                        }
                    }
                }
            }
        }
    }

    // Only synthetic models in an offscreen NSWindow. Never touch the live
    // calendar, microphone, brightness, pasteboard or credential stores.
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

    private final class Display: ScreenBrightnessDevice {
        func displays() -> [ScreenBrightnessDisplay] { [.init(id: 1, potentialHeadroom: 2)] }
        func read(_ id: CGDirectDisplayID) -> Double? { 0.68 }
        func write(_ value: Double, to id: CGDirectDisplayID) -> Bool { false }
        func makeBoost(for id: CGDirectDisplayID, onEnd: @escaping (BrightnessBoostEnd) -> Void) -> BrightnessBoost? { nil }
    }

    private struct Sample<Content: View>: View {
        let mode: IslandHoverPanelMode
        let ring: EdgeFanModel
        let flow: IslandAgentFlowStore
        let meeting: AppState
        let area: CGRect
        let content: Content
        var progress: CGFloat = 1
        var opacity: Double = 1
        @State private var measured: EdgeContentHeight?

        var body: some View {
            let edge = ring.layout.anchor
            let band = IslandView.hoverPanelHeight(for: mode, edge: true, measured: measured)
            let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                presentation: EdgePresentation(fan: ring.status, showsIsland: true, wide: false, leading: edge.opensRight),
                bandHeight: band, wingWidth: 0, answerSize: .zero)
            let fan = edge.fanFrame(in: area)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(white: 0.93), Color(white: 0.58)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 0) {
                    if let title = mode.edgeTitle, let tool = mode.edgeTool {
                        EdgeCommandHeader(title: title, tool: tool) {}
                    }
                    content
                }
                .frame(width: layout.drawer.width, height: layout.drawer.height)
                .islandHoverGlassSurface()
                .modifier(EdgeCommandPhase(motion: .init(mode), side: edge.side, progress: progress))
                .opacity(opacity)
                .position(x: layout.drawer.midX, y: area.height - layout.drawer.midY)
                .onPreferenceChange(EdgeContentHeight.self) { size in
                    if size?.mode == mode { measured = size }
                }
                EdgeFanView(model: ring, flow: flow, meeting: meeting)
                    .position(x: fan.midX, y: area.height - fan.midY)
            }
            .environment(\.islandEdgeStyle, true)
            .environment(\.islandEdgeAnchor, edge)
        }
    }

    private func recordOption(_ key: Int, in bridge: IslandHoverHitBridge) throws {
        let editor = try XCTUnwrap(bridge.hotkeyEditor)
        let keys: [(NSEvent.EventType, Int, NSEvent.ModifierFlags)] = [
            (.flagsChanged, kVK_Option, .option), (.keyDown, key, .option),
            (.keyUp, key, .option), (.flagsChanged, kVK_Option, [])
        ]
        for (type, code, flags) in keys {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code)))
            XCTAssertNil(editor.handle(event))
        }
    }

    func testOpenFromRingBackSearchSwitchAndDismiss() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DisplayPreferences(defaults: defaults)
        preferences.hideIslandHoverWidgets = false
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.clipboard, .inputLang, .notes, .vocab, .outputLang], persist: false)
        let bridge = IslandHoverHitBridge()
        bridge.monitorsHotkeyEvents = false
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        var presentation: EdgePresentation?
        var requests: [HoverTool] = []
        var keyboard = false
        var composing = false
        var band: CGFloat = 0
        var mode = TranscriptionMode.fast
        var outputCode: String?
        var actions = IslandActions.noOp
        actions.currentDropMode = { mode }
        actions.setTargetLanguage = { outputCode = $0?.code }
        actions.toggleDropMode = { _ in
            requests.append(.dropMode)
            mode = mode == .fast ? .smart : .fast
            return mode
        }
        actions.openHotkeys = { requests.append(.hotkeys) }
        actions.openMeetings = { requests.append(.notes) }
        actions.openSettings = { requests.append(.settings) }
        actions.toggleMeetingRecord = { requests.append(.meetingRecord) }
        actions.openTranslate = { requests.append(.translate) }
        actions.openSubtitles = { requests.append(.subtitles) }
        actions.openScreenshot = { requests.append(.screenshot) }
        actions.openHelpCenter = { requests.append(.help) }
        actions.quitApplication = { requests.append(.quit) }
        var count = 8
        actions.historyCards = { _ in
            try? await Task.sleep(for: .milliseconds(36))
            return (0..<count).map { index in
                .clipboard(.init(id: Int64(index), createdAt: Date(), payload: .text("Synthetic item \(index)")))
            }
        }
        actions.historyPasteTargetName = { "TextEdit" }
        let view = IslandView(compactHeight: 38, edge: .init(side: .bottom, fraction: 0.02),
            onEdgeChange: { presentation = $0 }, appState: state,
            onKeyboardFocusRequest: { keyboard = $0 }, hoverHitBridge: bridge,
            onHoverPanelBandHeightChange: { band = $0 }, actions: actions, agentFlow: flow,
            onAgentKeyboardFocusChange: { composing = $0 },
            displayPreferences: preferences, hoverLayout: store, vocabulary: { VocabularyCache(defaults: defaults) })
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 910, height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // SwiftUI needs a window server display cycle to finish the insertion
        // before we compare the rendered hit regions with AppKit's final band.
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(310))
            // The compositor throttles offscreen windows. Poll the actual glass
            // instead of treating a fixed delay as the end of the animation.
            let end = ContinuousClock.now.advanced(by: .seconds(2))
            repeat {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                if !bridge.dispatchEnabled { return }
                if let rect = bridge.drawerFrame(in: window),
                   abs(rect.height - (band - IslandDropModeControl.detachedPanelGap)) < 0.5 { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < end
            XCTFail("Edge drawer did not reach its AppKit height")
        }
        func center(_ id: IslandHoverHitTargetID, file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
            let frame = try XCTUnwrap(bridge.targetFrame(id, in: window), "\(id)", file: file, line: line)
            let drawer = try XCTUnwrap(bridge.drawerFrame(in: window), file: file, line: line)
            XCTAssertTrue(drawer.contains(frame), "\(drawer) vs \(frame)", file: file, line: line)
            XCTAssertEqual(drawer.height, band - IslandDropModeControl.detachedPanelGap, accuracy: 1, file: file, line: line)
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        func press(_ id: IslandHoverHitTargetID, file: StaticString = #filePath, line: UInt = #line) throws {
            let point = try center(id, file: file, line: line)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true), file: file, line: line)
            XCTAssertEqual(bridge.pressedID, id, file: file, line: line)
            bridge.mouseUp(at: point, in: window, allowed: true)
            XCTAssertNil(bridge.pressedID, file: file, line: line)
        }

        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        let initialTools = store.slots
        bridge.edgeActions.send(.orb)
        XCTAssertEqual(requests, [.settings])
        requests.removeAll()
        try await settle()
        XCTAssertFalse(state.programmaticHoverExpansion)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)
        XCTAssertFalse(bridge.edgeWantsSearch)
        bridge.edgeActions.send(.add)
        try await settle()
        XCTAssertTrue(keyboard)
        XCTAssertEqual(presentation?.fan?.drawerOpen, true)
        XCTAssertEqual(band - IslandDropModeControl.detachedPanelGap, EdgeShortcutPicker.height, accuracy: 1)
        XCTAssertFalse(bridge.edgeWantsSearch)
        try press(.init(edgePin: .notes))
        try await settle()
        XCTAssertFalse(store.edgeTools.contains(.notes))
        try press(.init(edgePin: .notes))
        try await settle()
        XCTAssertEqual(store.edgeTools.last, .notes)
        XCTAssertEqual(store.slots, initialTools)
        try press(.init(surface: .edgeShortcuts, tool: .notes))
        try await settle()
        XCTAssertNotNil(bridge.hotkeyNotice, "Missing focus must leave shortcuts unchanged")
        XCTAssertNil(bridge.hotkeyEditor)
        try press(.finishEdgeSelection)
        try await settle()
        XCTAssertFalse(bridge.edgePickerOwnsFocus)
        bridge.edgeActions.send(.add)
        try await settle()
        let temporaryKeys = HotkeyPreferences(defaults: defaults)
        temporaryKeys.toolShortcuts = [:]
        bridge.hotkeys = temporaryKeys
        bridge.requestHotkeyFocus = { $0 }
        try press(.init(surface: .edgeShortcuts, tool: .notes))
        try await settle()
        XCTAssertTrue(bridge.edgePickerOwnsFocus)
        XCTAssertNil(bridge.targetFrame(.init(edgePin: .notes), in: window))
        try recordOption(kVK_ANSI_M, in: bridge)
        try await settle()
        XCTAssertNotNil(bridge.hotkeyEditor?.warning)
        XCTAssertNil(bridge.targetFrame(.init(hotkey: .confirm, surface: .edgeShortcuts), in: window))
        try recordOption(kVK_ANSI_D, in: bridge)
        try await settle()
        try press(.init(hotkey: .confirm, surface: .edgeShortcuts))
        try await settle()
        XCTAssertEqual(temporaryKeys.toolShortcuts[.notes], .combo(.optionD))
        XCTAssertTrue(bridge.edgePickerOwnsFocus)
        XCTAssertNil(bridge.hotkeyEditor)
        try press(.finishEdgeSelection)
        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)
        // A secondary click can open the recorder for a command that
        // starts below the visible rows of the shortcut picker.
        bridge.edgeActions.send(.hotkey(.settings))
        try await settle()
        XCTAssertEqual(bridge.hotkeyEditor?.tool, .settings)
        XCTAssertEqual(bridge.hotkeyEditor?.surface, .edgeShortcuts)
        XCTAssertNil(bridge.requestedEdgeHotkey)
        try await settle()
        try recordOption(kVK_ANSI_S, in: bridge)
        try await settle()
        XCTAssertTrue(HotkeyRecordingCapture.isActive)
        _ = try center(.init(hotkey: .cancel, surface: .edgeShortcuts))
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertFalse(HotkeyRecordingCapture.isActive)
        XCTAssertTrue(requests.isEmpty, "A click on an open drawer must only dismiss it")
        XCTAssertEqual(temporaryKeys.toolShortcuts[.notes], .combo(.optionD))
        XCTAssertNil(temporaryKeys.toolShortcuts[.settings])
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)
        for tool in [HoverTool.hotkeys, .notes, .translate, .subtitles, .meetingRecord, .help, .screenshot, .settings, .quit] {
            requests.removeAll()
            bridge.edgeActions.send(.tool(tool))
            XCTAssertEqual(requests, [tool])
            XCTAssertFalse(bridge.dispatchEnabled)
        }
        bridge.edgeActions.send(.tool(.outputLang))
        try await settle()
        XCTAssertTrue(presentation?.feedback.smartOnly == true)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)
        bridge.edgeActions.send(.tool(.dropMode))
        try await settle()
        XCTAssertEqual(presentation?.feedback.mode, .smart)
        XCTAssertFalse(presentation?.feedback.smartOnly == true)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertTrue(keyboard)
        XCTAssertEqual(presentation?.fan?.command, .clipboard)
        XCTAssertNotNil(bridge.edgeHistoryKeys)
        XCTAssertEqual(band, HistoryHoverView.edgeHeight(count: 5, selected: false, canPaste: true)
                         + IslandDropModeControl.detachedPanelGap, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(bridge.drawerFrame(in: window)).height, band - IslandDropModeControl.detachedPanelGap,
                       accuracy: 0.5)
        try press(.init(back: HoverTool.clipboard.rawValue))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertNil(presentation?.fan?.command)
        XCTAssertFalse(keyboard)
        try press(.init(surface: .tile, tool: .inputLang))
        try await settle()
        XCTAssertTrue(keyboard)
        XCTAssertEqual(presentation?.fan?.command, .inputLang)
        let down = try center(.init(back: HoverTool.inputLang.rawValue))
        XCTAssertTrue(bridge.mouseDown(at: down, in: window, allowed: true))
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = .init(panel: .outputLanguagePicker, token: 1)
        try await settle()
        bridge.mouseUp(at: down, in: window, allowed: true)
        try await settle()
        XCTAssertEqual(presentation?.fan?.command, .outputLang, "A release must not operate a replacement surface")
        try press(.init(back: HoverTool.outputLang.rawValue))
        try await settle()
        requests.removeAll()
        try press(.init(surface: .tile, tool: .notes))
        try await settle()
        XCTAssertEqual(requests, [.notes])
        XCTAssertFalse(keyboard)
        XCTAssertFalse(bridge.dispatchEnabled)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        try press(.init(back: HoverTool.clipboard.rawValue))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(presentation?.fan?.drawerOpen == true)
        func search(_ root: NSView) -> IslandHoverSearchNativeField? {
            if let field = root as? IslandHoverSearchNativeField { return field }
            for child in root.subviews {
                if let field = search(child) { return field }
            }
            return nil
        }
        let editor = NSTextView()
        func type(_ text: String, in field: IslandHoverSearchNativeField) throws {
            let handler = try XCTUnwrap(field.delegate as? IslandHoverSearchField.Coordinator)
            handler.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
            field.stringValue = text
            handler.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func send(_ selector: Selector, to field: IslandHoverSearchNativeField) throws {
            let handler = try XCTUnwrap(field.delegate as? IslandHoverSearchField.Coordinator)
            XCTAssertTrue(handler.control(field, textView: editor, doCommandBy: selector))
        }
        let tools = try XCTUnwrap(search(host))
        let initialHeight = band
        try press(.moreToolsToggle)
        try await settle()
        let withMore = band
        XCTAssertGreaterThan(withMore, initialHeight)
        XCTAssertEqual(presentation?.fullToolsHeight, withMore - IslandDropModeControl.detachedPanelGap)
        try type("doesnotexist", in: tools)
        try await settle()
        XCTAssertTrue(keyboard)
        XCTAssertLessThan(band, initialHeight)
        XCTAssertEqual(presentation?.fullToolsHeight, withMore - IslandDropModeControl.detachedPanelGap)
        XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .filler), in: window))
        try send(#selector(NSResponder.insertNewline(_:)), to: tools)
        try send(#selector(NSResponder.cancelOperation(_:)), to: tools)
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(keyboard)
        XCTAssertEqual(tools.stringValue, "")
        XCTAssertEqual(band, withMore)
        try press(.moreToolsToggle)
        try await settle()
        XCTAssertEqual(band, initialHeight)
        try type("output lang", in: tools)
        try await settle()
        try send(#selector(NSResponder.insertNewline(_:)), to: tools)
        try await settle()
        XCTAssertEqual(presentation?.fan?.command, .outputLang)
        let languages = try XCTUnwrap(search(host))
        try type("русский", in: languages)
        try await settle()
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = .init(panel: .brightness, token: 2, isGlance: true)
        try await settle()
        XCTAssertTrue(keyboard)
        XCTAssertEqual(presentation?.fan?.command, .outputLang)
        XCTAssertEqual(languages.stringValue, "русский")
        try send(#selector(NSResponder.insertNewline(_:)), to: languages)
        try await settle()
        XCTAssertEqual(outputCode, "ru")
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertNil(presentation?.fan?.command)
        bridge.edgeActions.send(.orb)
        try await Task.sleep(for: .milliseconds(36))
        count = 1
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertEqual(presentation?.fan?.command, .clipboard)
        XCTAssertNotNil(bridge.edgeHistoryKeys)
        XCTAssertEqual(band, HistoryHoverView.edgeHeight(count: 1, selected: false, canPaste: true)
                         + IslandDropModeControl.detachedPanelGap, accuracy: 0.1)
        try press(.init(back: HoverTool.clipboard.rawValue))
        try await settle()
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)
        preferences.hideIslandHoverWidgets = true
        try await settle()
        XCTAssertEqual(presentation?.fan?.permitsHover, false)
        requests.removeAll()
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertEqual(requests, [.settings], "An explicit click opens Settings even when hover is off")
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(keyboard)

        // Secondary-click on a completed answer still opens the searchable catalog.
        let response = flow.responseStoreForViews
        await response.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "The train leaves at five."))
            stream.finish()
        })
        flow.refreshFromResponseStore()
        try await settle()
        XCTAssertEqual(presentation?.fan?.closesAnswer, true)
        requests.removeAll()
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(keyboard)
        XCTAssertEqual(band, initialHeight)
        for (index, query) in ["no such tool", "input lang"].enumerated() {
            let field = try XCTUnwrap(search(host))
            try type(query, in: field)
            try await settle()
            XCTAssertLessThan(band, initialHeight)
            bridge.edgeActions.send(.orb)
            if index == 0 { try await settle() }
            else { try await Task.sleep(for: .milliseconds(36)) }
            bridge.edgeActions.send(.orb)
            try await settle()
            XCTAssertTrue(bridge.dispatchEnabled)
            XCTAssertEqual(search(host)?.stringValue, "")
            XCTAssertTrue(keyboard, "The reopened catalog must be ready for typing at step \(index)")
            XCTAssertFalse(bridge.edgeWantsSearch)
            XCTAssertEqual(band, initialHeight, "A reopened catalog must forget the last results height")
            try press(.moreToolsToggle)
            try await settle()
            XCTAssertEqual(band, withMore)
            try press(.moreToolsToggle)
            try await settle()
        }
        try press(.init(surface: .tile, tool: .inputLang))
        try await settle()
        try type("русский", in: XCTUnwrap(search(host)))
        try await settle()
        bridge.edgeActions.send(.orb)
        try await Task.sleep(for: .milliseconds(36))
        bridge.edgeActions.send(.tool(.inputLang))
        try await settle()
        XCTAssertEqual(presentation?.fan?.command, .inputLang)
        XCTAssertEqual(search(host)?.stringValue, "")
        XCTAssertTrue(keyboard)
        try press(.init(back: HoverTool.inputLang.rawValue))
        try await settle()
        XCTAssertEqual(band, initialHeight)
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertTrue(requests.isEmpty)
        response.reset()
        flow.refreshFromResponseStore()
        preferences.hideIslandHoverWidgets = false
        try await settle()
        XCTAssertEqual(presentation?.fan?.permitsHover, true)
        state.agentPhase = .textInputActive
        flow.agentPhaseChanged(.textInputActive)
        try await settle()
        XCTAssertTrue(composing)
        XCTAssertEqual(presentation?.fan?.voice, .agentTextInputActive)
        XCTAssertEqual(presentation?.showsRow, false)
        state.agentPhase = .idle
        flow.agentPhaseChanged(.idle)
        try await settle()
        XCTAssertFalse(composing)
        XCTAssertNil(presentation?.fan?.voice)
        window.orderOut(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testMarkedHistoryGetsEscapeBeforeTheEdgeDrawer() throws {
        let keys = HistoryHoverKeyMonitor()
        let selection = HistoryPasteSelection()
        keys.selectedCards = { selection.cards }
        keys.onClearSelection = { selection.clear() }
        let bridge = IslandHoverHitBridge()
        bridge.edgeHistoryKeys = keys
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: HistoryKeyDecision.escapeKeyCode))
        XCTAssertFalse(bridge.escapeBelongsToHistory(escape))
        selection.toggle(.clipboard(.init(id: 1, createdAt: Date(), payload: .text("Sample"))))
        XCTAssertTrue(bridge.escapeBelongsToHistory(escape))
        keys.onClearSelection()
        XCTAssertFalse(bridge.escapeBelongsToHistory(escape))
    }

    func testOpenCommandRingHasNoGhostShortcuts() {
        let area = CGRect(x: -600, y: -500, width: 1120, height: 640)
        for side in sides {
            for fraction: CGFloat in [0, 0.3, 0.5, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let fan = EdgeFanLayout(anchor: edge, slots: [.clipboard, .notes, .settings], in: area)
                for target in fan.targets {
                    let frame = fan.rect(target, open: true)
                    let point = CGPoint(x: frame.midX, y: frame.midY)
                    XCTAssertEqual(fan.target(at: point, open: false, drawerOpen: true), target == .orb ? .orb : nil)
                    XCTAssertEqual(fan.target(at: point, open: false, closesAnswer: true), target == .orb ? .closeAnswer : nil)
                }
            }
        }
    }

    // Give .task and ScrollViewReader a turn on the main actor before sampling a panel.
    // Pumping a nested RunLoop alone can leave a calendar at midnight.
    private func renderSample<V: View>(_ view: V, size: CGSize, to url: URL,
                                       settle: Duration = .milliseconds(210)) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: settle)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.size, size)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    func testRenderCommandSurfaces() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let meeting = AppState()
        let settingsSuite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: settingsSuite))
        defer { defaults.removePersistentDomain(forName: settingsSuite) }
        let center = NotificationCenter()
        let placement = EdgeFanPreferences(defaults: defaults, center: center)
        placement.mode = .edge
        let display = DisplayPreferences(defaults: defaults)
        let picker = DisplayPickerViewModel(defaults: defaults, screens: { [("1", "Studio Display")] }, center: center)
        for dark in [false, true] {
            display.hideIslandHoverWidgets = dark
            let general = SettingsOtherView(displayPicker: picker,
                islandIdlePreferences: IslandIdlePreferences(defaults: defaults, center: center),
                privacyPreferences: PrivacyPreferences(defaults: defaults),
                placement: placement, displayPreferences: display)
                .background(Color(nsColor: .windowBackgroundColor))
            try FeaturesFixture.render(general, size: NSSize(width: dark ? 540 : 808, height: 740), dark: dark,
                                       to: directory.appendingPathComponent("edge-general-\(dark ? "dark" : "light").png"))
        }
        let pinned: [HoverTool] = [.dropMode, .clipboard, .notes, .calendar, .meetingRecord, .settings]
        for (index, side) in sides.enumerated() {
            let model = EdgeFanModel()
            let anchor = EdgeAnchor(side: side, fraction: [0.5, 0.47, 0.96, 0.5][index])
            let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let recording = side == .top
            var keys = HotkeyConfiguration.defaults
            keys.toolShortcuts = [.clipboard: .combo(.optionTwo), .notes: .combo(.optionThree)]
            model.layout = EdgeFanLayout(anchor: anchor, slots: pinned, recording: recording, in: area,
                                         mode: .smart, bindings: keys.edgeBindings())
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false, dropMode: .smart)
            model.expanded = true
            model.hovered = .tool(.clipboard)
            if side == .left { model.pressed = model.hovered }
            let view = EdgeFanView(model: model, flow: flow, meeting: meeting)
                .background(LinearGradient(colors: [Color(white: 0.87), Color(white: 0.53)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            try FeaturesFixture.render(view, size: model.layout.size, dark: index.isMultiple(of: 2),
                                       to: directory.appendingPathComponent("menu-\(side.rawValue).png"))
        }
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        func draw<V: View>(_ mode: IslandHoverPanelMode, _ content: V, suffix: String = "") async throws {
            let area = CGRect(x: 0, y: 0, width: 398, height: 434)
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: edge, slots: [], in: area)
            model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                         drawerOpen: true, command: mode.edgeTool)
            let view = Sample(mode: mode, ring: model, flow: flow, meeting: meeting, area: area, content: content)
            try await renderSample(view, size: area.size,
                                   to: directory.appendingPathComponent("command-\(mode)\(suffix).png"))
            guard suffix.isEmpty, let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MOTION_DIR"] else { return }
            // Sample the same modifier and ease-out curve at 60 Hz. Hidden test
            // windows have no display link to drive SwiftUI transitions.
            let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("\(mode)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let duration = EdgeCommandMotion(mode).duration
            for index in 0...Int(ceil(duration * 60)) {
                let progress = EdgeCommandMotion.curve.value(at: min(1, Double(index) / 60 / duration))
                let frame = Sample(mode: mode, ring: model, flow: flow, meeting: meeting,
                                   area: area, content: content, progress: progress)
                try await renderSample(frame, size: area.size,
                    to: folder.appendingPathComponent(String(format: "%03d.png", index)), settle: .milliseconds(135))
            }
            for tick in 1...8 {
                let opacity = 1 - UnitCurve.easeOut.value(at: min(1, Double(tick) / 60 / 0.12))
                let frame = Sample(mode: mode, ring: model, flow: flow, meeting: meeting,
                                   area: area, content: content, opacity: opacity)
                try await renderSample(frame, size: area.size,
                    to: folder.appendingPathComponent(String(format: "out-%02d.png", tick)), settle: .milliseconds(135))
            }
        }
        let edgeTools = HoverLayoutStore(defaults: defaults)
        edgeTools.replaceEditableSlots(with: pinned)
        let hotkeys = HotkeyPreferences(defaults: defaults)
        hotkeys.toolShortcuts = [.clipboard: .combo(.optionTwo), .notes: .combo(.optionThree)]
        let shortcutBridge = IslandHoverHitBridge()
        shortcutBridge.layoutStore = edgeTools
        shortcutBridge.hotkeys = hotkeys
        shortcutBridge.setEnabled(true)
        shortcutBridge.monitorsHotkeyEvents = false
        shortcutBridge.setSurface(.edgeShortcuts)
        shortcutBridge.requestHotkeyFocus = { $0 }
        let shortcuts = EdgeShortcutPicker(store: edgeTools, hotkeys: hotkeys, bridge: shortcutBridge,
                                           mode: .smart, context: "fixture", width: 310, done: {})
        try await draw(.edgeShortcuts, shortcuts)
        do {
            defer { shortcutBridge.setEnabled(false) }
            XCTAssertTrue(shortcutBridge.editHotkey(for: .calendar, in: .edgeShortcuts))
            try await draw(.edgeShortcuts, shortcuts, suffix: "-listening")
            try recordOption(kVK_ANSI_M, in: shortcutBridge)
            try await draw(.edgeShortcuts, shortcuts, suffix: "-conflict")
            try recordOption(kVK_ANSI_D, in: shortcutBridge)
            try await draw(.edgeShortcuts, shortcuts, suffix: "-review")
        }
        let en = AppLanguage.find(code: "en")
        try await draw(.languagePicker, IslandLanguagePickerPanel(selectedLanguage: nil) { _ in })
        try await draw(.outputLanguagePicker, IslandLanguagePickerPanel(selectedLanguage: en,
            leadingOption: IslandLanguageControl.offOption()) { _ in })
        let vocab = IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: fixture.defaults))
        for word in ["Whytap", "AppKit", "SwiftUI", "Core Audio", "macOS"] {
            vocab.query = word
            await vocab.submitCurrentQuery()
        }
        try await draw(.vocabularyEditor, IslandVocabularyEditorPanel(viewModel: vocab))
        vocab.query = "Whytap"
        await vocab.submitCurrentQuery()
        try await draw(.vocabularyEditor, IslandVocabularyEditorPanel(viewModel: vocab), suffix: "-duplicate")
        let filler = IslandFillerViewModel(store: FillerTermsStore(defaults: fixture.defaults))
        for word in ["um", "you know", "э-э", "как бы"] {
            filler.query = word
            filler.submitCurrentQuery()
        }
        try await draw(.fillerEditor, IslandFillerEditorPanel(viewModel: filler))
        filler.query = "um"
        filler.submitCurrentQuery()
        try await draw(.fillerEditor, IslandFillerEditorPanel(viewModel: filler), suffix: "-duplicate")
        let controller = LayoutSwitchController(defaults: fixture.defaults)
        controller.addException("API")
        try await draw(.switchWords, IslandSwitchWordsPanel(controller: controller))
        let cards: [HistoryStripCard] = [
            .clipboard(.init(id: 1, createdAt: Date(), payload: .text("Meeting notes from Tuesday"))),
            .clipboard(.init(id: 2, createdAt: Date(), payload: .text("A long clipboard item that must fit on one row and keep the preview available."))),
            .clipboard(.init(id: 3, createdAt: Date(), payload: .text("Обновить макет")))
        ]
        for count in [0, 3] {
            try await draw(.history, HistoryHoverView(mode: .constant(.clipboard), cards: Array(cards.prefix(count)),
                targetAppName: "TextEdit", onSelectMode: { _ in }, onCopy: { _ in }, onPreviewAnchorChange: { _, _ in },
                onPaste: { _ in }), suffix: count == 0 ? "-empty" : "")
        }
        try await draw(.history, HistoryHoverView(mode: .constant(.clipboard), cards: cards,
            targetAppName: "Research Notes — Weekly planning session", onSelectMode: { _ in },
            onCopy: { _ in }, onPreviewAnchorChange: { _, _ in }, onPaste: { _ in },
            initialSelection: [cards[2], cards[0]]), suffix: "-selected")
        let store = PlannerStore(url: fixture.files.appendingPathComponent("planner.json"))
        // Synthetic clipboard rows, no clipboard read and no real image sidecars.
        var mixed: [HistoryStripCard] = []
        let symbols = ["paperplane.fill", "leaf.fill", "moon.fill", "camera.fill", "cloud.fill", "sun.max.fill"]
        let colors: [NSColor] = [.systemIndigo, .systemTeal, .systemBlue, .systemOrange, .systemGreen, .systemPink]
        for (index, symbol) in symbols.enumerated() {
            let thumb = NSImage(size: .init(width: 64, height: 44), flipped: false) { rect in
                colors[index].setFill()
                rect.fill()
                let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                icon?.draw(in: rect.insetBy(dx: 17, dy: 9))
                return true
            }
            let data = try XCTUnwrap(thumb.tiffRepresentation)
            let payload = ClipboardImagePayload(uuid: UUID(), fileExtension: "png", thumbnailData: data)
            mixed.append(.clipboard(.init(id: Int64(10 + index), createdAt: Date().addingTimeInterval(-102 * Double(index)),
                                          payload: .image(payload))))
        }
        try await draw(.history, HistoryHoverView(mode: .constant(.clipboard), cards: mixed,
            targetAppName: nil, onSelectMode: { _ in }, onCopy: { _ in }, onPreviewAnchorChange: { _, _ in },
            onPaste: { _ in }), suffix: "-images")
        mixed[2] = cards[1]
        mixed[4] = .clipboard(.init(id: 30, createdAt: Date(), payload: .fileURLs([URL(fileURLWithPath: "/sample/Notes.pdf")])))
        try await draw(.history, HistoryHoverView(mode: .constant(.clipboard), cards: mixed,
            targetAppName: "TextEdit", onSelectMode: { _ in }, onCopy: { _ in }, onPreviewAnchorChange: { _, _ in },
            onPaste: { _ in }), suffix: "-mixed")
        let todo = TodoHoverModel(store: store)
        todo.begin()
        try await draw(.tasks, TodoHoverView(model: todo, onBack: {}), suffix: "-empty")
        for task in ["Review the recording", "Обсудить план встречи"] {
            todo.draft = task
            XCTAssertTrue(todo.submit())
        }
        try await draw(.tasks, TodoHoverView(model: todo, onBack: {}))
        let parent = try XCTUnwrap(todo.rows.first)
        todo.beginEditing(.subtask(parent: parent.id))
        try await draw(.tasks, TodoHoverView(model: todo, onBack: {}), suffix: "-subtask")
        todo.end()
        let calendar = CalendarHoverModel(store: store, connections: fixture.calendars)
        try await draw(.calendar, CalendarHoverView(model: calendar, liveUpdates: false, onBack: {}))
        calendar.moveDay(1)
        let start = calendar.interval.start.addingTimeInterval(11 * 3600)
        XCTAssertTrue(store.saveEvent(PlannerEvent(title: "Review command animations",
            start: start, end: start.addingTimeInterval(2700))))
        XCTAssertTrue(store.saveEvent(PlannerEvent(title: "Обсуждение итогов проверки интерфейса",
            start: start.addingTimeInterval(3600), end: start.addingTimeInterval(7200))))
        XCTAssertEqual(calendar.events.count, 2)
        try await draw(.calendar, CalendarHoverView(model: calendar, liveUpdates: false, onBack: {}), suffix: "-day")
        calendar.page = .providers
        try await draw(.calendar, CalendarHoverView(model: calendar, liveUpdates: false, onBack: {}), suffix: "-providers")
        let hub = LocalNotificationHub(directory: fixture.files.appendingPathComponent("alerts"))
        hub.setSuspended(true)
        let notices = MeetingReadyNotifications(defaults: fixture.defaults, hub: hub)
        for sources in [false, true] {
            try await draw(.notifications, NotifyHoverPanel(hub: hub, supervisor: fixture.notifySupervisor,
                meetingNotifications: notices, showsSources: sources, onBack: {}), suffix: sources ? "-sources" : "")
        }
        _ = await hub.receive(LocalNotificationEvent(id: "test", source: "sample", sourceName: "Feedback",
            title: "Новый комментарий", body: "Макет готов к проверке", link: nil, timestamp: Date(),
            customTint: "#4A7CC0", customLogo: "bubble.left.fill"))
        try await draw(.notifications, NotifyHoverPanel(hub: hub, supervisor: fixture.notifySupervisor,
            meetingNotifications: notices, onBack: {}), suffix: "-list")
        try await draw(.monitor, MonitorHoverPanel(store: fixture.monitor, onBack: {}))
        let brightness = ScreenBrightnessController(device: Display(), selectedDisplayID: { 1 },
            observeSystem: false, isDisplayAwake: { _ in true })
        defer { brightness.shutdown() }
        try await draw(.brightness, IslandBrightnessStrip(controller: brightness, onBack: {}))
        let vault = CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                  authenticator: NoAuth())
        try await vault.unlock()
        try await draw(.caseVault, IslandCaseVaultPanel(viewModel: vault))
    }
}
