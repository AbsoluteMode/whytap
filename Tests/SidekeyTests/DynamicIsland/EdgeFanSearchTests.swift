import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeFanSearchTests: XCTestCase {
    private let saved: [HoverTool] = [.dropMode, .clipboard, .notes, .calendar, .meetingRecord,
                                      .caseVault, .brightness, .filler, .help, .tasks]
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
    private let sides: [IslandPosition] = [.right, .left, .top, .bottom]

    func testLoupeAndEditorHaveSeparateTargetsOnEveryEdge() throws {
        let shortcut = try XCTUnwrap(AppControlHotkeys.shortcut(from: "command+option+shift+d"))
        let bindings = Dictionary(uniqueKeysWithValues: HoverTool.allCases.map { ($0, shortcut) })
        for screen in [area, CGRect(x: 1440, y: -100, width: 800, height: 600)] {
            for side in sides {
                for fraction: CGFloat in [0, 0.1, 0.47, 0.5, 0.77, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    for pins in [saved, [], [.notes]] {
                        var editorFrame: CGRect?
                        var direction: Bool?
                        var panelSize: CGSize?
                        var reserved: CGRect?
                        for query: String? in [nil, "", "перевод", "e", "ocr", "нетсовпадений"] {
                            var search = EdgeFanSearch(savedOffset: 3)
                            search.setQuery(query ?? "")
                            let layout = EdgeFanLayout(anchor: anchor, slots: pins, in: screen, mode: .smart,
                                bindings: bindings, search: query == nil ? nil : search)
                            let field = layout.rect(.search, open: true)
                            if query != nil {
                                if let editorFrame, let direction, let panelSize, let reserved {
                                    XCTAssertEqual(editorFrame, field)
                                    XCTAssertEqual(direction, layout.mirrored)
                                    XCTAssertEqual(panelSize, layout.size)
                                    XCTAssertEqual(reserved, layout.menuBounds, "Typing must not move nearby panels")
                                }
                                editorFrame = field
                                direction = layout.mirrored
                                panelSize = layout.size
                                reserved = layout.menuBounds
                            }
                            XCTAssertEqual(field.width, query == nil ? 40 : EdgeFanLayout.searchWidth)
                            XCTAssertEqual(layout.buttons.first, .search)
                            XCTAssertEqual(layout.buttons.contains(.add), search.matches == nil)
                            XCTAssertEqual(layout.window.selection, pins)
                            XCTAssertLessThanOrEqual(layout.tools.count, 5)
                            XCTAssertEqual(layout.emptyResult != nil, search.matches?.isEmpty == true)
                            if let first = layout.tools.first {
                                XCTAssertGreaterThan(field.minY, layout.rect(.tool(first), open: true).maxY)
                            }
                            var others = [CGRect]()
                            if let empty = layout.emptyResult {
                                XCTAssertNil(layout.target(at: CGPoint(x: empty.midX, y: empty.midY), open: true))
                                others.append(empty)
                            }
                            for target in layout.targets {
                                let rect = layout.rect(target, open: true, magnified: true)
                                let context = "\(side) \(fraction) \(target) \(query ?? "idle")"
                                XCTAssertTrue(layout.menuBounds.contains(rect), context)
                                XCTAssertFalse(others.contains(where: rect.intersects), context)
                                let center = CGPoint(x: rect.midX, y: rect.midY)
                                XCTAssertEqual(layout.target(at: center, open: true), target, context)
                                others.append(rect)
                            }
                        }
                    }
                }
            }
        }
    }

    func testTopFieldAndRingKeepSeparateHitsOnNarrowDisplays() {
        for width: CGFloat in [360, 400, 463, 464, 640] {
            let area = CGRect(x: -901.5, y: 18.5, width: width, height: 640)
            for fraction: CGFloat in [0, 0.25, 0.49, 0.5, 0.51, 0.75, 1] {
                let edge = EdgeAnchor(side: .top, fraction: fraction)
                var field: CGRect?
                var bounds: CGRect?
                for page in 0...2 {
                    var search = EdgeFanSearch(savedOffset: page)
                    for query in ["", "е", "tasks", "ocr", "zzzzqqq"] {
                        search.setQuery(query)
                        let menu = EdgeFanLayout(anchor: edge, slots: saved, in: area,
                                                 bindings: HotkeyConfiguration.defaults.edgeBindings(),
                                                 offset: page, search: search)
                        let rect = menu.rect(.search, open: true)
                        let ring = menu.rect(.orb, open: true)
                        XCTAssertFalse(rect.intersects(ring))
                        if width >= 464 { XCTAssertEqual(rect.midY, ring.midY) }
                        for x in [rect.minX + 1, rect.maxX - 1] {
                            XCTAssertEqual(menu.target(at: CGPoint(x: x, y: rect.midY), open: true), .search)
                        }
                        if let field, let bounds {
                            XCTAssertEqual(rect, field)
                            XCTAssertEqual(menu.menuBounds, bounds)
                        }
                        field = rect
                        bounds = menu.menuBounds
                        for target in menu.buttons where target != .search {
                            let button = menu.rect(target, open: true, magnified: true)
                            XCTAssertFalse(button.intersects(rect) || button.intersects(ring))
                            XCTAssertTrue(menu.menuBounds.contains(button))
                        }
                    }
                }
            }
        }
    }

    func testHoverPreparationKeepsTheFieldDetachedAndEachSessionStartsEmpty() {
        let model = EdgeFanModel()
        model.prepareSearchField()
        model.prepareSearchField()
        XCTAssertNil(model.search)
        let field = model.makeSearchField()
        XCTAssertNil(field.window)
        XCTAssertNil(field.currentEditor())
        field.stringValue = "tasks"
        let next = model.makeSearchField()
        XCTAssertFalse(field === next)
        XCTAssertEqual(next.stringValue, "")
    }

    func testFilteringKeepsTheEditorAndTheFirstVerticalSlotStill() throws {
        for side in [IslandPosition.right, .left] {
            for fraction: CGFloat in [0, 0.3, 0.77, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let base = EdgeFanLayout(anchor: edge, slots: saved, in: area, offset: 3)
                let y = base.rect(.tool(saved[3]), open: true).midY
                let loupe = base.rect(.search, open: true)
                var search = EdgeFanSearch(savedOffset: 3)
                for q in ["", "п", "пе", "перевод", "язык", "xxyyz", "ocr"] {
                    search.setQuery(q)
                    let layout = EdgeFanLayout(anchor: edge, slots: saved, in: area, search: search)
                    let field = layout.rect(.search, open: true)
                    XCTAssertEqual(field.midY, loupe.midY)
                    XCTAssertEqual(side == .right ? field.maxX : field.minX, side == .right ? loupe.maxX : loupe.minX)
                    if let first = layout.tools.first { XCTAssertEqual(layout.rect(.tool(first), open: true).midY, y) }
                    if q == "ocr" { XCTAssertTrue(layout.labels[.screenshot]?.title.contains("Copy text") == true) }
                }
            }
        }
    }

    func testCompactFanKeepsTheLoupeUnderThePointerWhereFiveResultsFit() {
        for side in [IslandPosition.right, .left] {
            for count in 0...5 {
                for recording in [false, true] {
                    let pins = Array(saved.prefix(count))
                    let edge = EdgeAnchor(side: side, fraction: 0.5)
                    let idle = EdgeFanLayout(anchor: edge, slots: pins, recording: recording, in: area)
                    let idleFrame = edge.fanFrame(in: area, size: idle.size)
                    let origin = idle.rect(.search, open: true).offsetBy(dx: idleFrame.minX, dy: idleFrame.minY)
                    var search = EdgeFanSearch(savedOffset: 0)
                    search.setQuery("e")
                    let active = EdgeFanLayout(anchor: edge, slots: pins, recording: recording, in: area, search: search)
                    let frame = edge.fanFrame(in: area, size: active.size)
                    XCTAssertEqual(idleFrame.maxY, frame.maxY)
                    XCTAssertEqual(active.input.ring.offsetBy(dx: frame.minX, dy: frame.minY), edge.inputLayout(in: area).ring)
                    XCTAssertEqual(active.tools.count, 5)
                    XCTAssertEqual(origin.midY, active.rect(.search, open: true).midY + frame.minY)
                    let point = CGPoint(x: origin.midX - frame.minX, y: origin.midY - frame.minY)
                    XCTAssertEqual(active.target(at: point, open: true), .search)
                }
            }
        }
    }

    func testKeyboardReachesEveryAvailableResultWithoutSelectingHiddenRecord() throws {
        for recording in [false, true] {
            var search = EdgeFanSearch(savedOffset: 3)
            search.setQuery("e", recording: recording)
            let matches = try XCTUnwrap(search.matches?.filter { !$0.isComingSoon })
            XCTAssertGreaterThan(matches.count, 5)
            var offset = 0
            for direction in [1, -1] {
                var seen = Set<HoverTool>()
                for _ in matches.indices {
                    let window = EdgeFanWindow(selection: saved, recording: recording, offset: offset, matches: matches)
                    let selected = try XCTUnwrap(search.selected)
                    XCTAssertTrue(window.tools.contains(selected))
                    XCTAssertFalse(window.canMove(selected))
                    XCTAssertLessThanOrEqual(window.tools.count, 5)
                    if recording { XCTAssertFalse(window.tools.contains(.meetingRecord)) }
                    seen.insert(selected)
                    offset = search.step(direction, in: window)
                }
                XCTAssertEqual(seen, Set(matches))
            }
            let page = EdgeFanWindow(selection: saved, recording: recording, offset: 0, matches: matches)
            search.select(try XCTUnwrap(matches.first { $0 != .meetingRecord }))
            search.scrolled(to: page.maxOffset, in: page)
            XCTAssertTrue(page.tools(at: page.maxOffset).contains(try XCTUnwrap(search.selected)))
            XCTAssertEqual(search.savedOffset, 3)
            search.setQuery("перевод")
            XCTAssertEqual(search.matches, [.outputLang, .translate, .subtitles])
            search.select(.meetingRecord)
            XCTAssertEqual(search.selected, .outputLang)
            search.setQuery("xxyyzz")
            XCTAssertNil(search.selected)
            XCTAssertEqual(search.matches, [])
            search.setQuery("")
            XCTAssertNil(search.matches)
            XCTAssertEqual(search.savedOffset, 3)
        }
    }

    func testArrowKeysReachSavedToolsBeforeTypingAndRestoreThePage() throws {
        for recording in [false, true] {
            var search = EdgeFanSearch(savedOffset: 2)
            var offset = 2
            let window = EdgeFanWindow(selection: saved, recording: recording, offset: offset)
            XCTAssertNil(search.selected)
            _ = search.step(-1, in: window)
            XCTAssertEqual(search.selected, window.tools.last)
            var seen = Set<HoverTool>()
            for _ in window.allTools.indices {
                let current = EdgeFanWindow(selection: saved, recording: recording, offset: offset)
                offset = search.step(1, in: current)
                let selected = try XCTUnwrap(search.selected)
                XCTAssertTrue(current.tools(at: offset).contains(selected))
                seen.insert(selected)
            }
            XCTAssertEqual(seen, Set(saved.filter { !recording || $0 != .meetingRecord }))
            search.setQuery("перевод")
            search.setQuery("")
            XCTAssertEqual(search.savedOffset, offset)
            XCTAssertNil(search.selected)
        }
        let empty = EdgeFanWindow(selection: [], recording: false, offset: 0)
        var search = EdgeFanSearch(savedOffset: 0)
        XCTAssertEqual(search.step(1, in: empty), 0)
        XCTAssertNil(search.selected)
    }

    func testHoverAndShortcutFocusTheNativeFieldWithoutClicking() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: saved)
        let original = store.edgeTools
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let state = AppState()
        let panel = EdgeFanPanel(flow: flow, store: store, appState: state)
        defer { panel.hideFan(); panel.close() }
        let anchor = EdgeAnchor(side: .right, fraction: 0.77)
        let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        func send(_ type: NSEvent.EventType, _ target: EdgeFanTarget) throws {
            let rect = panel.currentLayout.rect(target, open: true)
            XCTAssertFalse(rect.isEmpty)
            let location = CGPoint(x: rect.midX, y: rect.midY)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        func click(_ target: EdgeFanTarget) throws {
            try send(.leftMouseDown, target)
            try send(.leftMouseUp, target)
        }
        func find(_ view: NSView) -> IslandHoverSearchNativeField? {
            if let field = view as? IslandHoverSearchNativeField { return field }
            for child in view.subviews { if let field = find(child) { return field } }
            return nil
        }
        let hoverOff = EdgeFanStatus(permitsHover: false, recording: false, dimmed: true)
        func open(shortcut: Bool = false) async throws -> IslandHoverSearchNativeField {
            panel.present(anchor: anchor, visible: area, status: shortcut ? hoverOff : status)
            if shortcut {
                panel.openFromShortcut()
                panel.present(anchor: anchor, visible: area, status: hoverOff)
            } else {
                panel.openFan(at: anchor.orbCenter(in: area))
            }
            XCTAssertEqual(panel.currentLayout.rect(.search, open: true).width, EdgeFanLayout.searchWidth)
            XCTAssertTrue(panel.canBecomeKey)
            XCTAssertTrue(state.edgeSearchActive)
            XCTAssertTrue(panel.isExpanded)
            let host = try XCTUnwrap(panel.contentView)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            repeat {
                host.layoutSubtreeIfNeeded()
                if let field = find(host), field.currentEditor() != nil { return field }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            let field = try XCTUnwrap(find(host))
            XCTAssertNotNil(field.currentEditor(), "Opening Edge should start the field editor after \(actions.count) actions. Responder \(String(describing: panel.firstResponder))")
            return field
        }
        func type(_ text: String, _ field: IslandHoverSearchNativeField) throws {
            let handler = try XCTUnwrap(field.delegate as? IslandHoverSearchField.Coordinator)
            field.stringValue = text
            handler.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func command(_ selector: Selector, _ field: IslandHoverSearchNativeField) throws {
            let handler = try XCTUnwrap(field.delegate as? IslandHoverSearchField.Coordinator)
            XCTAssertTrue(handler.control(field, textView: NSTextView(), doCommandBy: selector))
        }
        func key(_ keyCode: UInt16, _ characters: String, repeated: Bool = false) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: keyCode))
            panel.sendEvent(event)
        }
        let outside = CGPoint(x: area.maxX + 500, y: area.midY)
        panel.present(anchor: anchor, visible: area, status: status)
        state.hotkeyRecordingActive = true
        panel.openFan(at: anchor.orbCenter(in: area))
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)
        state.hotkeyRecordingActive = false
        _ = try await open()
        try click(.orb)
        XCTAssertEqual(actions, [.orb], "An empty search must keep the Settings action")
        actions.removeAll()
        _ = try await open()
        _ = panel.route(outside)
        XCTAssertFalse(panel.canBecomeKey || panel.isExpanded || state.edgeSearchActive)

        let hovered = try await open()
        let hoveredID = try XCTUnwrap(panel.currentSearch?.id)
        panel.openFromShortcut()
        _ = panel.route(outside)
        XCTAssertTrue(panel.isExpanded, "The first shortcut press takes over a passing hover")
        XCTAssertEqual(panel.currentSearch?.id, hoveredID)
        XCTAssertNotNil(hovered.currentEditor())
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)

        panel.openFromShortcut()
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive,
                       "A second press can arrive before the search field mounts")

        let searchField = try await open(shortcut: true)
        let searchID = try XCTUnwrap(panel.currentSearch?.id)
        try type("перевод", searchField)
        XCTAssertNotNil(panel.currentSearch?.selected)
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)
        XCTAssertNil(panel.currentSearch)
        XCTAssertNil(searchField.currentEditor())
        XCTAssertTrue(actions.isEmpty)

        let reopened = try await open(shortcut: true)
        XCTAssertNotEqual(panel.currentSearch?.id, searchID)
        XCTAssertEqual(panel.currentSearch?.query, "")
        XCTAssertEqual(reopened.stringValue, "")
        XCTAssertNil(panel.currentSearch?.selected)
        _ = panel.route(outside)
        XCTAssertTrue(panel.isExpanded)
        try key(36, "\r")
        XCTAssertTrue(actions.isEmpty, "Do not run a command without a selection")
        try key(125, "\u{f701}")
        XCTAssertEqual(panel.currentSearch?.selected, original.first)
        try key(36, "\r")
        XCTAssertEqual(actions, [.tool(original[0])])
        actions.removeAll()

        _ = try await open(shortcut: true)
        try key(53, "\u{1b}")
        XCTAssertFalse(panel.canBecomeKey || panel.isExpanded || state.edgeSearchActive)
        let field = try await open()
        XCTAssertTrue(field.cell is IslandHoverSearchGlassCell)
        XCTAssertFalse(field.drawsBackground)
        XCTAssertEqual(field.appearance?.name, .darkAqua)
        XCTAssertEqual(field.textColor, .white)
        XCTAssertEqual(field.placeholderAttributedString?.string, "Search tools")
        let focusedEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertFalse(focusedEditor.drawsBackground)
        XCTAssertEqual(focusedEditor.insertionPointColor, field.textColor)
        XCTAssertEqual(field.focusRingType, .none)
        XCTAssertEqual(field.font?.pointSize, 13)
        for _ in 0..<7 { try command(#selector(NSResponder.moveDown(_:)), field) }
        XCTAssertEqual(panel.currentLayout.window.offset, 2)
        let before = panel.currentLayout.tools
        try type("перевод", field)
        XCTAssertEqual(panel.currentLayout.tools, [.outputLang, .translate, .subtitles])
        let last = panel.currentLayout.rect(.tool(.subtitles), open: true)
        let pointer = panel.convertPoint(toScreen: CGPoint(x: last.midX, y: last.midY))
        _ = panel.route(pointer)
        XCTAssertEqual(panel.currentSearch?.selected, .subtitles)
        try key(126, "\u{f700}")
        _ = panel.route(pointer)
        XCTAssertEqual(panel.currentSearch?.selected, .translate, "A stationary mouse must not undo arrow selection")
        _ = panel.route(CGPoint(x: pointer.x + 2, y: pointer.y))
        XCTAssertEqual(panel.currentSearch?.selected, .subtitles)
        try key(125, "\u{f701}")
        _ = panel.route(CGPoint(x: area.maxX + 500, y: area.midY))
        XCTAssertTrue(panel.isExpanded, "Typing survives pointer exit")
        try command(#selector(NSResponder.moveDown(_:)), field)
        XCTAssertEqual(panel.currentSearch?.selected, .translate)
        try send(.leftMouseDown, .tool(.translate))
        try type("яркость", field)
        try send(.leftMouseUp, .tool(.brightness))
        XCTAssertTrue(actions.isEmpty)
        try type("nothingmatches84005841", field)
        try command(#selector(NSResponder.insertNewline(_:)), field)
        XCTAssertTrue(actions.isEmpty)
        try key(53, "\u{1b}")
        try key(53, "\u{1b}", repeated: true)
        XCTAssertEqual(panel.currentSearch?.query, "")
        XCTAssertEqual(panel.currentLayout.tools, before)
        XCTAssertEqual(panel.currentLayout.window.offset, 2)
        try key(53, "\u{1b}")
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(state.edgeSearchActive)
        XCTAssertTrue(panel.isExpanded)
        XCTAssertEqual(panel.currentLayout.tools, before)
        XCTAssertTrue(actions.isEmpty)
        let next = try await open(shortcut: true)
        let editor = try XCTUnwrap(next.currentEditor() as? NSTextView)
        editor.insertText("перевод", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(panel.currentSearch?.query, "перевод")
        try key(125, "\u{f701}")
        XCTAssertEqual(panel.currentSearch?.selected, .translate)
        try key(36, "\r")
        XCTAssertEqual(actions, [.tool(.translate)])
        XCTAssertFalse(panel.canBecomeKey || panel.isExpanded)
        XCTAssertEqual(store.edgeTools, original)
        XCTAssertNil(store.edgeSelection)

        let corrected = try await open()
        let input = try XCTUnwrap(corrected.currentEditor() as? NSTextView)
        input.insertText("Ршыещкн", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(input.string, "Ршыещкн")
        XCTAssertEqual(panel.currentLayout.tools.first, .clipboard)
        try key(36, "\r")
        XCTAssertEqual(actions.popLast(), .tool(.clipboard))

        let direct = try await open()
        try type("щск", direct)
        XCTAssertEqual(panel.currentLayout.labels[.screenshot]?.title, "Shot — Copy text")
        try key(53, "\u{1b}")
        XCTAssertEqual(panel.currentSearch?.query, "")
        XCTAssertEqual(panel.currentLayout.tools, Array(original.prefix(5)))
        try type("яркость", direct)
        try key(36, "\r")
        XCTAssertEqual(actions.popLast(), .tool(.brightness))

        let third = try await open()
        try type("язык", third)
        try click(.orb)
        XCTAssertNil(panel.currentSearch)
        XCTAssertTrue(panel.isExpanded)
        XCTAssertEqual(actions, [.tool(.translate)])
        try click(.orb)
        XCTAssertEqual(actions, [.tool(.translate), .orb])
        let fourth = try await open()
        try type("яркость", fourth)
        try click(.tool(.brightness))
        XCTAssertEqual(actions.last, .tool(.brightness))
        XCTAssertEqual(store.edgeTools, original)
        _ = try await open()
        panel.present(anchor: anchor, visible: area, status: .init(permitsHover: false, recording: false,
                      dimmed: false, voice: .dropVoice))
        XCTAssertNil(panel.currentSearch)
        XCTAssertFalse(panel.canBecomeKey || panel.isExpanded)
        XCTAssertFalse(state.edgeSearchActive)
        for busy in [EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, voice: .agentTextInputActive),
                     EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, hasRequest: true),
                     EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, drawerOpen: true)] {
            panel.present(anchor: anchor, visible: area, status: busy)
            panel.openFromShortcut()
            XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)
        }
    }

    func testShotFreezesFanSearchAndHoverOnlyUntilCaptureEnds() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults), appState: state)
        defer { panel.hideFan(); panel.close() }
        let host = try XCTUnwrap(panel.contentView as? NSHostingView<EdgeFanView>)
        let model = host.rootView.model
        let anchor = EdgeAnchor(side: .right, fraction: 0.77)
        let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        let outside = CGPoint(x: area.maxX + 500, y: area.midY)
        let shot = EdgeFanTarget.tool(.screenshot)
        enum Trigger: CaseIterable { case click, enter, hotkey, permission }
        for trigger in Trigger.allCases {
            panel.present(anchor: anchor, visible: area, status: status)
            panel.openFan(at: anchor.orbCenter(in: area))
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !(panel.firstResponder is NSTextView), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
            editor.insertText("ocr", replacementRange: NSRange(location: 0, length: 0))
            let rect = panel.currentLayout.rect(shot, open: true)
            XCTAssertFalse(rect.isEmpty)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            _ = panel.route(panel.convertPoint(toScreen: point))
            XCTAssertEqual(model.hovered, shot)
            let search = try XCTUnwrap(panel.currentSearch)
            XCTAssertEqual(search.selected, .screenshot)

            var actions: [EdgeFanTarget] = []
            panel.onAction = { target in
                actions.append(target)
                XCTAssertTrue(model.expanded && state.edgeSearchActive)
                XCTAssertEqual(model.search, search)
                if trigger != .permission { state.screenshotPreparing = true }
            }
            switch trigger {
            case .click, .permission:
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
                }
            case .enter:
                panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
            case .hotkey:
                panel.openFromShortcut()
                state.screenshotPreparing = true
                panel.openFromShortcut()
            }
            XCTAssertEqual(actions, trigger == .hotkey ? [] : [shot])
            if trigger != .permission {
                _ = panel.route(outside)
                model.dismiss()
                let busy = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, hasRequest: true)
                panel.present(anchor: anchor, visible: area, status: busy)
                XCTAssertTrue(panel.isExpanded && state.edgeSearchActive)
                XCTAssertTrue(panel.firstResponder === editor)
                XCTAssertEqual(model.hovered, shot)
                XCTAssertEqual(panel.currentSearch, search)
                state.screenshotPreparing = false
                XCTAssertEqual(model.status, busy)
            }
            XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)
        }
        state.screenshotPreparing = true
        panel.present(anchor: anchor, visible: area, status: status)
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded)
        panel.hideFan()
        state.screenshotPreparing = false
        XCTAssertFalse(panel.isVisible)
    }

    func testOpenFieldKeepsADarkSurfaceOverLightAndDarkContent() throws {
        let model = EdgeFanModel()
        model.search = EdgeFanSearch(savedOffset: 0)
        model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: .right, fraction: 0.5),
                                     slots: saved, in: area, search: model.search)
        let size = model.layout.size
        let rect = model.layout.rect(.search, open: true)
        func brightness(over page: Color) throws -> CGFloat {
            let view = EdgeFanSearchBar(model: model)
                .frame(width: size.width, height: size.height)
                .background(page)
            let image = try FeaturesFixture.render(view, size: size, dark: true, settle: 0.08)
            let scale = CGFloat(image.pixelsWide) / size.width
            // Sample the empty space after the placeholder.
            let fill = try XCTUnwrap(image.colorAt(x: Int((rect.maxX - 24) * scale),
                                                   y: Int((size.height - rect.midY) * scale))?
                .usingColorSpace(.sRGB))
            return fill.brightnessComponent
        }
        let resting = try brightness(over: .white)
        XCTAssertLessThan(resting, 0.45)
        XCTAssertEqual(resting, try brightness(over: .black), accuracy: 0.01)
        model.hovered = .search
        let hovered = try brightness(over: .white)
        XCTAssertGreaterThan(hovered, resting)
        XCTAssertEqual(hovered, try brightness(over: .black), accuracy: 0.01)
    }

    func testRenderSearchInTheFan() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_SEARCH_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let state = AppState()
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.77)
            for (index, query) in [nil, "", "перевод", "e", "xxyyz", "ocr"].enumerated() {
                let model = EdgeFanModel()
                model.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, dropMode: .smart)
                if let query {
                    var search = EdgeFanSearch(savedOffset: 0)
                    search.setQuery(query)
                    model.search = search
                }
                model.layout = EdgeFanLayout(anchor: edge, slots: saved, in: area, mode: .smart,
                    bindings: HotkeyConfiguration.defaults.edgeBindings(), search: model.search)
                model.expanded = true
                if query == "e" { model.hovered = .search }
                // Place dense text behind the entire fan, including the search field.
                let darkPage = (side == .left || side == .bottom) != (query == "ocr")
                let view = EdgeFanView(model: model, flow: flow, meeting: state)
                    .background {
                        Text("""
                        На краю экрана откройте меню и начните вводить название инструмента. Поиск работает и с теми командами, которые вы ещё не добавили в меню.

                        **Выбор команды**

                        Перемещайтесь по списку стрелками. Когда нужная команда окажется выделена, нажмите Return для запуска.

                        **Возврат к списку**

                        Нажмите Escape, чтобы очистить запрос. Вы увидите сохранённые команды в прежнем порядке. Ещё одно нажатие закроет поиск.
                        """)
                        .font(.system(size: 12, weight: .regular))
                        .lineSpacing(2)
                        .foregroundStyle(darkPage ? Color(white: 0.93) : Color(white: 0.12))
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(darkPage ? Color(white: 0.12) : .white)
                    }
                try FeaturesFixture.render(view, size: model.layout.size, dark: true,
                    to: directory.appendingPathComponent("\(side.rawValue)-\(index).png"), settle: 0.08)
            }
        }
    }
}
