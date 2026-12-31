import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeLumiTests: XCTestCase {
    private let saved: [HoverTool] = [.notes, .meetingRecord, .tasks, .settings, .translate, .clipboard]
    private let area = CGRect(x: -1440, y: -300, width: 1440, height: 900)

    func testLumiIsTransientAndKeepsSavedRecordingSlotDuringReorder() {
        let hidden = EdgeLumiState(enabled: false, unreadCount: 2)
        let normal = EdgeLumiState(enabled: true)
        let waiting = EdgeLumiState(enabled: true, unreadCount: 2)
        XCTAssertEqual(EdgeFanWindow(selection: saved, recording: false, offset: 0,
                                     lumi: hidden.placement).allCommands, saved.map(EdgeFanTarget.tool))
        let end = EdgeFanWindow(selection: saved, recording: false, offset: 100, lumi: normal.placement)
        XCTAssertEqual(end.commands.last, .lumi)
        XCTAssertEqual(end.offset, 2)
        let first = EdgeFanWindow(selection: saved, recording: true, offset: 0, lumi: waiting.placement)
        XCTAssertEqual(first.commands, [.lumi, .tool(.notes), .tool(.tasks), .tool(.settings), .tool(.translate)])
        XCTAssertEqual(first.selection, saved)
        XCTAssertEqual(first.moving(.notes, to: .tasks),
                       [.tasks, .meetingRecord, .notes, .settings, .translate, .clipboard])
        var search = EdgeFanSearch(savedOffset: 0)
        XCTAssertEqual(search.step(1, in: first), 0)
        XCTAssertEqual(search.selectedTarget, .lumi)
        XCTAssertEqual(search.step(-1, in: first), first.maxOffset)
        XCTAssertEqual(search.selectedTarget, .tool(.clipboard))
    }

    func testLumiSearchRequiresOptInAndSupportsBothLayoutsAndTypos() {
        var search = EdgeFanSearch(savedOffset: 0)
        for query in ["Lumi", "chat", "assistant", "дгьш", "lmui"] {
            search.setQuery(query)
            XCTAssertFalse(search.results?.commands.contains(.lumi) == true, query)
            search.setQuery(query, includesLumi: true)
            XCTAssertEqual(search.selectedTarget, .lumi, query)
            let layout = EdgeFanLayout(anchor: .defaultPosition, slots: [], search: search, lumi: .last)
            XCTAssertTrue(layout.buttons.contains(.lumi))
            XCTAssertNil(layout.emptyResult)
        }
        search.setQuery("notes", includesLumi: true)
        XCTAssertEqual(search.selectedTarget, .tool(.notes))
        XCTAssertFalse(search.results?.commands.contains(.lumi) == true)
    }

    func testOrbAnchorMatchesTheHitCircleOnEverySideAndAtCorners() {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            for fraction in [CGFloat.zero, 0.5, 1] {
                let anchor = EdgeAnchor(side: side, fraction: fraction)
                let layout = EdgeFanLayout(anchor: anchor, slots: saved, in: area,
                                           search: EdgeFanSearch(savedOffset: 0), lumi: .first)
                XCTAssertEqual(Array(layout.buttons.prefix(2)), [.search, .lumi])
                let label = layout.rect(.lumi, open: true)
                XCTAssertEqual(layout.target(at: CGPoint(x: label.midX, y: label.midY), open: true), .lumi)
                let ring = layout.rect(.orb, open: true)
                let frame = anchor.fanFrame(in: area, size: layout.size)
                XCTAssertEqual(ring.size, CGSize(width: 48, height: 48))
                XCTAssertEqual(anchor.lumiOrbFrame(in: area), ring.offsetBy(dx: frame.minX, dy: frame.minY))
                let nearRim = CGPoint(x: ring.midX + 23, y: ring.midY)
                XCTAssertEqual(layout.target(at: nearRim, open: false, fullRing: true), .orb)
                XCTAssertNil(layout.target(at: ring.origin, open: false, fullRing: true))
            }
        }
    }

    func testChatYieldsToPriorityEdgeControls() {
        let chat = EdgeLumiState(enabled: true, unreadCount: 1, isOpen: true)
        var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: true, lumi: chat)
        XCTAssertTrue(status.showsLumiOrb)
        XCTAssertTrue(status.showsFullRing)
        XCTAssertNil(status.symbol(highlighted: true))
        for voice in [VoiceOrbMode.agentVoice, .agentProcessing, .dropVoice, .dropProcessing, .agentTextInputActive] {
            status.voice = voice
            XCTAssertFalse(status.showsLumiOrb)
        }
        status.voice = nil
        status.hasRequest = true
        XCTAssertFalse(status.showsLumiOrb)
        XCTAssertEqual(status.light, .waiting)
        status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false, lumi: chat)
        XCTAssertFalse(status.showsLumiOrb)
        XCTAssertEqual(status.light, .recording)
    }

    func testFanKeepsItsCurrentOrderUntilReopenedAndRetiresSearchOnClick() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: saved, persist: false)
        let before = store.edgeTools
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        let state = AppState()
        let panel = EdgeFanPanel(flow: flow, store: store, appState: state)
        defer { panel.hideFan(); panel.close() }
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        let screen = CGRect(x: -20000, y: -20000, width: 1200, height: 800)
        func click(_ rect: CGRect) throws {
            XCTAssertFalse(rect.isEmpty)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
        }
        var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                                   lumi: EdgeLumiState(enabled: true))
        panel.present(anchor: .defaultPosition, visible: screen, status: status)
        panel.openFromShortcut()
        let opened = panel.currentLayout
        status.lumi.unreadCount = 1
        panel.present(anchor: .defaultPosition, visible: screen, status: status)
        XCTAssertTrue(panel.isExpanded)
        XCTAssertEqual(panel.currentLayout, opened)
        panel.openFromShortcut()
        panel.openFromShortcut()
        XCTAssertEqual(panel.currentLayout.window.commands.first, .lumi)
        try click(panel.currentLayout.rect(.lumi, open: true))
        XCTAssertFalse(panel.isExpanded || state.edgeSearchActive)
        XCTAssertEqual(actions, [.lumi])
        status.lumi.isOpen = true
        panel.present(anchor: .defaultPosition, visible: screen, status: status)
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded)
        try click(panel.currentLayout.rect(.orb, open: true))
        XCTAssertEqual(actions, [.lumi, .orb])
        XCTAssertEqual(store.edgeTools, before)
    }

    func testVisibleChatReservesPopupSpaceWithoutBecomingItsOwnObstacle() {
        let screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        var placement: EdgePopupLayout?
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in placement = layout })
        let chat = CGRect(x: area.minX + 60, y: area.midY, width: 380, height: 340)
        coordinator.follow(EdgePopupLayout(anchor: screen.edge))
        coordinator.reserveLumi(chat)
        XCTAssertEqual(placement?.occupied, [chat])
        XCTAssertFalse(coordinator.commandFrames.contains(chat))
        coordinator.reserveLumi(nil)
        XCTAssertEqual(placement?.occupied, [])
    }
}
