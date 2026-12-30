import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SavedDropNotificationTests: XCTestCase {
    private func notice(_ id: Int64?) -> LocalNotificationEvent {
        LocalNotificationEvent(id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
                               title: "Couldn’t apply the edit", body: "Find your dictation in History → Drop.",
                               link: nil, timestamp: Date(), dropHistoryID: id)
    }

    func testArchivedAndLiveNoticesKeepTheExactRowWithoutTranscriptOrExternalLink() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = LocalNotificationHub(directory: root)
        defer { hub.setSuspended(true) }
        let store = try SQLiteHistoryStore(path: ":memory:")
        let feed = HistoryStripFeed(store: store)
        let now = Date()
        let id = try store.insertDropEntry(createdAt: now, rawTranscript: "test raw text",
                                           formattedText: "test formatted text", targetApp: nil)
        let accepted = await hub.receive(notice(id))
        XCTAssertTrue(accepted)
        var opened = [Int64]()
        hub.openDropHistory = { opened.append($0) }
        let event = try XCTUnwrap(hub.current)
        XCTAssertTrue(event.canActivate)
        hub.activate(event) { _ in XCTFail("No external action") }
        hub.dismiss(id: event.id)
        XCTAssertNil(hub.current)
        for index in 1...14 {
            try store.insertDropEntry(createdAt: now.addingTimeInterval(Double(index)), rawTranscript: "raw",
                                      formattedText: "Newer", targetApp: nil)
        }
        let ordinary = feed.cards(for: .drop)
        XCTAssertFalse(ordinary.contains { $0.id == "drop-\(id)" })
        let restored = LocalNotificationHub(directory: root)
        await restored.load()
        restored.openDropHistory = { opened.append($0) }
        let archived = try XCTUnwrap(restored.history.first)
        restored.activate(archived) { _ in XCTFail("No external action") }
        XCTAssertEqual(opened, [id, id])
        let data = try Data(contentsOf: root.appendingPathComponent("history.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("test raw text"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("test formatted text"))
        let cards = feed.dropCards(startingWith: id)
        XCTAssertEqual(cards.first?.id, "drop-\(id)")
        XCTAssertEqual(cards.count, HistoryStripFeed.uiFeedCap)
        XCTAssertEqual(Set(cards.map(\.id)).count, cards.count)
        XCTAssertEqual(ordinary, feed.cards(for: .drop))
        XCTAssertTrue(feed.dropCards(startingWith: id + 99).isEmpty)
    }

    func testOldOrUnsuccessfulNoticesAndScriptsHaveNoInternalAction() throws {
        let hub = LocalNotificationHub(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        hub.openDropHistory = { _ in XCTFail("No internal action") }
        let old = try JSONDecoder().decode(LocalNotificationEvent.self, from: JSONEncoder().encode(notice(nil)))
        let payload = try JSONDecoder().decode(NotifyPayload.self, from: Data(#"{"title":"Test","dropHistoryID":42}"#.utf8))
        let external = try LocalNotificationEvent.make(payload, script: .init(id: "example", name: "Example", command: ["/bin/sh"]))
        for event in [old, external] {
            XCTAssertFalse(event.canActivate)
            hub.activate(event)
        }
    }

    func testSavedDropReplacesAnOpenFeedWithoutPastingOrChangingTheRememberedTab() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let bridge = IslandHoverHitBridge()
        bridge.monitorsHotkeyEvents = false
        let prefs = DisplayPreferences(defaults: defaults)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        var presentation: EdgePresentation?
        var requests = [Int64]()
        var ordinary = [HistoryStripMode]()
        var actions = IslandActions.noOp
        actions.openHistory = { .clipboard }
        actions.historyCards = { ordinary.append($0); return [] }
        actions.savedDropCards = { id in
            requests.append(id)
            return [.drop(.init(id: id, createdAt: Date(), formattedText: "Saved sample \(id)", targetApp: nil))]
        }
        actions.selectHistoryMode = { _ in XCTFail("Must preserve the remembered tab") }
        actions.copyHistoryCards = { _ in XCTFail("Must not copy") }
        actions.pasteHistoryCards = { _ in XCTFail("Must not paste") }
        actions.retryDelivery = { XCTFail("Must not retry") }
        actions.dismissDeliveryFailure = { XCTFail("Must not dismiss a retry") }
        let view = IslandView(compactHeight: 38, edge: .init(side: .top, fraction: 0.5),
                              onEdgeChange: { presentation = $0 }, appState: state,
                              hoverHitBridge: bridge, actions: actions, agentFlow: flow,
                              displayPreferences: prefs, hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        let hub = LocalNotificationHub(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var token = 0
        hub.openDropHistory = { id in
            token += 1
            state.programmaticHoverExpansion = true
            state.programmaticHoverPanelRequest = .init(panel: .history, token: token, dropHistoryID: id)
        }
        try await Task.sleep(for: .milliseconds(260))
        for id: Int64 in [9, 3, 3] {
            hub.activate(notice(id))
            try await Task.sleep(for: .milliseconds(280))
            XCTAssertEqual(presentation?.fan?.command, .clipboard)
            XCTAssertEqual(requests.last, id)
        }
        XCTAssertEqual(requests, [9, 3, 3])
        XCTAssertTrue(ordinary.isEmpty)
        bridge.dismissals.send(())
        try await Task.sleep(for: .milliseconds(250))
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = .init(panel: .history, token: token + 1)
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(ordinary.last, .clipboard)
        XCTAssertEqual(requests, [9, 3, 3])
    }
}

extension SavedDropNotificationTests {
    func testClickingTheBodyOfTheLiveNoticeOpensOnlyItsOwnSavedDrop() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = LocalNotificationHub(directory: root)
        defer { hub.setSuspended(true) }
        var opened = [Int64]()
        hub.openDropHistory = { opened.append($0) }
        _ = await hub.receive(notice(71))
        _ = await hub.receive(notice(97))
        var bounds = CGRect.zero
        let host = NSHostingView(rootView: NotifyPanelRoot(hub: hub, edgeSide: .top) { rect, _ in bounds = rect })
        let window = NSPanel(contentRect: .init(x: -20000, y: -20000, width: 360, height: 65),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertFalse(bounds.isEmpty)
        let point = host.convert(CGPoint(x: bounds.midX, y: bounds.maxY - 9), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(opened, [71])
        XCTAssertEqual(hub.current?.dropHistoryID, 97)
        XCTAssertFalse(window.isKeyWindow)
    }
}
