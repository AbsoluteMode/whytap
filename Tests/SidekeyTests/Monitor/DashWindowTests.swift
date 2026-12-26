import AppKit
import SwiftUI
import WebKit
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class DashWindowTests: XCTestCase {
    func testSizingOnSecondaryDisplayAndGrowingDownFromTitleBar() {
        let visible = CGRect(x: -1440, y: 50, width: 1440, height: 900)
        let first = DashWindowLayout.frame(content: CGSize(width: 403, height: 248), titleBar: 28, visible: visible)
        XCTAssertEqual(first.size, CGSize(width: 403, height: 276))
        XCTAssertEqual(first.midX, visible.midX, accuracy: 1)
        XCTAssertEqual(first.midY, visible.midY, accuracy: 1)
        let open = DashWindowLayout.frame(content: CGSize(width: 403, height: 400), titleBar: 28,
                                          visible: visible, keepingTopOf: first)
        XCTAssertEqual(first.maxY, open.maxY)
        XCTAssertEqual(first.minX, open.minX)
        let huge = DashWindowLayout.frame(content: CGSize(width: 8200, height: 4200), titleBar: 28,
                                          visible: visible, keepingTopOf: open)
        XCTAssertEqual(huge, visible.insetBy(dx: 20, dy: 20))
    }

    func testToolAndOldSearchAliases() {
        XCTAssertEqual(HoverToolRegistry.info(for: .monitor).title, "Dash")
        XCTAssertEqual(HoverTool.monitor.rawValue, "monitor")
        for query in ["dash", "monitor", "мониторинг", "даш", "server status"] {
            XCTAssertEqual(IslandHoverToolSearch.results(for: query).first, .monitor, query)
        }
    }

    private final class Offline: CaseBrokerCalling {
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse { throw CaseBrokerClientError.unavailable }
    }

    func testTaskHandoffOpensActualDocumentAndFollowsSameIDWithoutPollingSSH() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MonitorStore(root: root) { _ in
            XCTFail("Custom documents and task menus must only read the files")
            throw CancellationError()
        }
        try FileManager.default.createDirectory(at: store.dashboardsDirectory, withIntermediateDirectories: true)
        try Data(#"{"servers":[{"id":"one","name":"One","group":"Team","sshTarget":"example"}]}"#.utf8)
            .write(to: root.appendingPathComponent("servers.json"))
        let snapshot = store.dashboardsDirectory.appendingPathComponent("result.json")
        func writeBoard(_ title: String, _ height: Int) throws {
            let html = "<main style='height:\(height)px'>\(title)</main>"
            let json: [String: Any] = ["title": title, "id": "result", "html": html, "preferredWidth": 400]
            try JSONSerialization.data(withJSONObject: json).write(to: snapshot, options: .atomic)
        }
        try writeBoard("Sales", 208)
        XCTAssertEqual(DashPresenter.choices(in: store).map(\.id), ["server-status", "result"])
        let file = root.appendingPathComponent("planner.json")
        let planner = PlannerStore(url: file)
        let task = PlannerTask(title: "Compare sales")
        XCTAssertTrue(planner.saveTask(task))
        let command = TodoCommand(client: Offline(), fileURL: file)
        XCTAssertEqual(command.run(args: ["set", task.id.uuidString, "--dash", "result"], write: { _ in }), 0)
        planner.refreshFromDisk()
        let id = try XCTUnwrap(planner.archive.tasks.first?.dashID)
        let controller = MonitorWindowController(store: store)
        let window = controller.prepare(id: id)
        defer { window.close() }
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.title, "Sales")
        let host = try XCTUnwrap(window.contentView)
        func waitForHeight(_ height: CGFloat) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if abs(host.frame.height - height) < 1 { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(host.frame.height, height, accuracy: 1)
            XCTAssertEqual(host.frame.width, 400, accuracy: 1)
        }
        try await waitForHeight(208)
        try writeBoard("Updated", 355)
        store.reloadFiles()
        XCTAssertEqual(window.title, "Updated")
        try await waitForHeight(355)
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
        try writeBoard("After manual resize", 140)
        store.reloadFiles()
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(host.frame.height, 355, accuracy: 1)
        try FileManager.default.removeItem(at: snapshot)
        store.reloadFiles()
        XCTAssertEqual(window.title, "Dash")
        XCTAssertTrue(store.dashboards.isEmpty)
        XCTAssertEqual(planner.archive.tasks.first?.dashID, id)
        try writeBoard("Restored", 116)
        store.reloadFiles()
        XCTAssertEqual(window.title, "Restored")
        XCTAssertFalse(window.isVisible)
    }

    func testOffscreenPicker() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_DASH_PREVIEW_DIR"] else { return }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MonitorStore(root: root)
        try FileManager.default.createDirectory(at: store.dashboardsDirectory, withIntermediateDirectories: true)
        for (id, title, subtitle, image, color) in [
            ("sales", "Print sales", "April · Leaf Press", "chart.bar.fill", "#426DFF"),
            ("light", "Golden hour", "Cape Alder · April 28", "sun.horizon.fill", "#F6AF64")
        ] {
            let board = ["id": id, "title": title, "subtitle": subtitle, "systemImage": image,
                         "accentHex": color, "html": "<main>\(title)</main>"]
            try JSONSerialization.data(withJSONObject: board)
                .write(to: store.dashboardsDirectory.appendingPathComponent(id + ".json"))
        }
        store.reloadFiles()
        let view = NSHostingView(rootView: MonitorHoverPanel(store: store, onBack: {})
            .environment(\.islandEdgeStyle, true).environment(\.colorScheme, .dark)
            .background(Color(white: 0.09)))
        let window = NSWindow(contentRect: CGRect(x: -22000, y: -22000, width: 320, height: 190),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { store.stop(); window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(120))
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path).appendingPathComponent("dash-picker.png"))
        XCTAssertFalse(window.isVisible)
    }
}
