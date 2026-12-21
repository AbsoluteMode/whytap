import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class NotifyHistoryTests: XCTestCase {
    private let now = Date()

    private func event(_ id: String, _ source: String, _ name: String, age: TimeInterval = 0) -> LocalNotificationEvent {
        LocalNotificationEvent(id: id, source: source, sourceName: name, title: id, body: "",
            link: nil, timestamp: now.addingTimeInterval(-age),
            customTint: source == "notes" ? "#785EFF" : "#299FD6",
            customLogo: source == "notes" ? "doc.text.fill" : "hammer.fill", meetingID: UUID())
    }

    func testGroupingUsesStableIDsAndTheLatestNameInArchiveOrder() {
        let latest = event("3", "work", "Builds")
        let other = event("2", "personal", "Builds")
        let older = event("1", "work", "CI")
        let groups = NotifyHistoryGroup.grouped([latest, other, older])
        XCTAssertEqual(groups.map(\.id), ["work", "personal"])
        XCTAssertEqual(groups.map(\.name), ["Builds", "Builds"])
        XCTAssertEqual(groups.map(\.events), [[latest, older], [other]])
        XCTAssertTrue(NotifyHistoryGroup.grouped([]).isEmpty)
    }

    func testRestoredHistoryMovesUpdatedSourceFirstAndClearsAllGroups() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = LocalNotificationHub(directory: root)
        hub.setSuspended(true)
        await hub.receive(event("1", "work", "Builds"))
        await hub.receive(event("2", "notes", "Meeting notes"))
        XCTAssertEqual(NotifyHistoryGroup.grouped(hub.history).map(\.id), ["notes", "work"])
        await hub.receive(event("3", "work", "Builds"))
        let restored = LocalNotificationHub(directory: root)
        await restored.load()
        XCTAssertEqual(NotifyHistoryGroup.grouped(restored.history).map { $0.events.map(\.id) }, [["3", "1"], ["2"]])
        XCTAssertEqual(restored.unreadCount, 3)
        await restored.markRead()
        XCTAssertEqual(restored.unreadCount, 0)
        await restored.clear()
        XCTAssertTrue(NotifyHistoryGroup.grouped(restored.history).isEmpty)
    }

    func testClearUsesSourceIDAndPreservesOtherCardsOnDiskAndInTheQueue() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = LocalNotificationHub(directory: root)
        defer { hub.setSuspended(true) }
        let first = event("1", "work", "CI")
        let second = event("2", "personal", "Builds")
        let third = event("3", "work", "Builds")
        let fourth = event("4", "personal", "Builds")
        for item in [first, second, third, fourth] { await hub.receive(item) }
        XCTAssertEqual(hub.current, first)
        await hub.clear(source: "work")
        XCTAssertEqual(hub.current, second)
        XCTAssertEqual(hub.history, [fourth, second])
        XCTAssertEqual(hub.unreadCount, 2)
        let restored = LocalNotificationHub(directory: root)
        await restored.load()
        XCTAssertEqual(restored.history.map(\.id), [fourth.id, second.id])
        hub.dismiss()
        XCTAssertEqual(hub.current, fourth)
        let deadline = hub.deadline
        await hub.receive(event("5", "work", "Builds"))
        await hub.clear(source: "work")
        XCTAssertEqual(hub.current, fourth)
        XCTAssertEqual(hub.deadline, deadline)
        hub.dismiss()
        XCTAssertNil(hub.current)
        await hub.receive(first)
        XCTAssertEqual(hub.current, first)
        XCTAssertEqual(hub.history, [first, fourth, second])
    }

    func testOnlyTheHeadingTogglesOlderRowsAndEachRowKeepsItsOwnAction() async throws {
        let suite = "NotifyHistoryTests." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let hub = LocalNotificationHub(directory: root)
        hub.setSuspended(true)
        var selected: [UUID?] = []
        hub.openMeeting = { selected.append($0) }
        let older = event("Обсуждение макетов", "notes", "Meeting notes", age: 48)
        let other = event("Проверка завершена", "work", "Builds", age: 29)
        let latest = event("Планирование спринта", "notes", "Meeting notes", age: 6)
        for item in [older, other, latest] { await hub.receive(item) }
        let panel = NotifyHoverPanel(hub: hub, supervisor: NotifyScriptSupervisor(directory: root, hub: hub),
            meetingNotifications: MeetingReadyNotifications(defaults: defaults, hub: hub), onBack: {})
        let host = NSHostingView(rootView: panel.background(Color.black).environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 312, height: 252)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        func click(_ x: CGFloat, _ top: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: NSPoint(x: x, y: host.bounds.height - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await settle()
            }
        }
        func capture(_ state: String) throws {
            guard let output = ProcessInfo.processInfo.environment["EXODIA_NOTIFY_RENDER_DIR"] else { return }
            let directory = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("groups-" + state + ".png"))
        }
        try await settle()
        try capture("collapsed")
        try await click(150, 120)
        XCTAssertEqual(selected, [latest.meetingID])
        try await click(24, 88)
        try capture("expanded")
        try await click(150, 158)
        XCTAssertEqual(selected, [latest.meetingID, older.meetingID])
        // The transparent space after the chevron still folds the group.
        try await click(220, 88)
        try await click(150, 186)
        XCTAssertEqual(selected, [latest.meetingID, older.meetingID, other.meetingID])
        await hub.receive(event("Вторая сборка", "work", "Builds"))
        try await settle()
        try await click(150, 88)
        try await click(150, 158)
        XCTAssertEqual(selected, [latest.meetingID, older.meetingID, other.meetingID, other.meetingID])
        // Clearing the open group leaves the folded one and its actions intact.
        try await click(280, 88)
        XCTAssertEqual(hub.history.map(\.id), [latest.id, older.id])
        try await click(150, 120)
        XCTAssertEqual(selected.last, latest.meetingID)
        await hub.receive(other)
        try await settle()
        // Clear the folded second group, then the remaining single-item group.
        try await click(280, 154)
        XCTAssertEqual(hub.history.map(\.id), [other.id])
        try capture("cleared-source")
        try await click(280, 88)
        XCTAssertTrue(hub.isHistoryEmpty)
        XCTAssertEqual(selected.count, 5)
        XCTAssertFalse(window.isKeyWindow)
    }
}
