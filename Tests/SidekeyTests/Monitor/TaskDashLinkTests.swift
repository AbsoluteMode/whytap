import AppKit
import WebKit
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class TaskDashLinkTests: XCTestCase {
    func testUnambiguousWireFormatAndShowOnlyRoute() throws {
        let id = UUID()
        for link in [DashLink.task(id), .board("a-b_c.d", taskID: id),
                     .board(String(repeating: "z", count: 120), taskID: nil)] {
            XCTAssertEqual(DashLink(string: link.string), link)
            XCTAssertEqual(WhytapLink.request(for: try XCTUnwrap(URL(string: link.string))), .show(.dash(link)))
        }
        let uuid = id.uuidString
        for invalid in ["file:///etc/hosts", "whytap://user@dash/task/\(uuid)", "whytap://dash:80/task/\(uuid)",
                        "whytap://dash/task/a", "whytap://dash/task/\(uuid)?delete=true", "whytap://dash/task/\(uuid)#x",
                        "whytap://dash/task/\(uuid)/", "whytap://dash/board/..", "whytap://dash/board/%2e%2e",
                        "whytap://dash/board/a%2Fb", "whytap://dash/board/a?task=\(uuid)&task=\(uuid)",
                        "whytap://dash/board/a?task=bad", "whytap://dash/board/a?edit=1",
                        "whytap://dash/board/" + String(repeating: "a", count: 121)] {
            XCTAssertNil(DashLink(string: invalid), invalid)
            if let url = URL(string: invalid) { XCTAssertNil(WhytapLink.request(for: url), invalid) }
        }
    }

    func testTransferCanBeDroppedAsAnEditableLinkWithoutPublishingTheReport() throws {
        _ = NSApplication.shared
        let link = DashLink.task(UUID())
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        XCTAssertTrue(DashTransfer.copy(link, to: pb))
        XCTAssertEqual(pb.string(forType: .string), link.string)
        XCTAssertEqual(pb.string(forType: .URL), link.string)
        XCTAssertNil(pb.string(forType: .fileURL))
        XCTAssertNil(pb.data(forType: .html))
        XCTAssertEqual((pb.readObjects(forClasses: [NSURL.self])?.first as? URL)?.absoluteString, link.string)
        let chat = NSTextView()
        chat.isRichText = false
        chat.isEditable = true
        XCTAssertTrue(chat.readSelection(from: pb))
        XCTAssertEqual(chat.string, link.string)
        chat.insertText(" Looks good", replacementRange: NSRange(location: chat.string.utf16.count, length: 0))
        XCTAssertEqual(chat.string, link.string + " Looks good")
    }

    func testChatOpensOnlyItsTaskWithoutLookingUpSameNamedBoardAndFollowsChanges() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = PlannerStore(url: root.appendingPathComponent("tasks.json"))
        let store = MonitorStore(root: root) { _ in
            XCTFail("No SSH from a link")
            throw CancellationError()
        }
        let id = UUID()
        let link = DashLink.task(id)
        let report = TodoHandoff(result: "Done", check: ["Open"], skip: ["Record"])
        let task = PlannerTask(id: id, title: "Export", dashID: id.uuidString, handoff: report)
        XCTAssertTrue(planner.saveTask(task))
        try FileManager.default.createDirectory(at: store.dashboardsDirectory, withIntermediateDirectories: true)
        let personal = store.dashboardsDirectory.appendingPathComponent("personal.json")
        try JSONSerialization.data(withJSONObject: ["id": id.uuidString, "title":"Personal", "html":"<p>My board</p>"])
            .write(to: personal)
        let windowController = MonitorWindowController(store: store, planner: planner)
        await windowController.prepare(link, fromChat: true).value
        let window = try XCTUnwrap(windowController.window)
        defer { window.close() }
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.title, "Export")
        XCTAssertEqual(windowController.shareButton.link, link)
        XCTAssertTrue(store.dashboards.isEmpty)
        XCTAssertIdentical(window.titlebarAccessoryViewControllers.first?.view, windowController.shareButton)
        let web = try await webView(in: window)
        try await waitFor("Done", in: web)
        let changed = try TodoRequest("todo_update", [
            "id": .string(id.uuidString), "handoff": .object(["result":.string("Revised")])
        ])
        _ = try planner.editTasks { try changed.apply(to: &$0, now: Date()) }
        try await waitFor("Revised", in: web)
        let choices = await DashPresenter.choices(in: store)
        XCTAssertEqual(choices.map(\.title), ["Personal"])
        let handoff = try XCTUnwrap(planner.archive.tasks.first?.handoff)
        XCTAssertTrue(planner.removeHandoff(for: id, replacing: handoff))
        XCTAssertNil(windowController.shareButton.link)
        XCTAssertFalse(windowController.shareButton.isEnabled)
        XCTAssertEqual(window.title, "Dash")
        await windowController.prepare(.board(id.uuidString, taskID: id), fromChat: true).value
        XCTAssertEqual(window.title, "Personal")
        XCTAssertEqual(windowController.shareButton.link, .board(id.uuidString, taskID: id))
        XCTAssertTrue(planner.setDash(nil, for: id, replacing: id.uuidString))
        XCTAssertNil(windowController.shareButton.link)
        await windowController.prepare(link, fromChat: true).value
        XCTAssertNil(windowController.shareButton.link)
        XCTAssertEqual(window.title, "Dash")
        XCTAssertTrue(FileManager.default.fileExists(atPath: personal.path))
    }

    func testHandoffSwitchesToCustomReportAndBack() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = PlannerStore(url: root.appendingPathComponent("tasks.json"))
        let report = TodoHandoff(result: "Summary", html: "<main>Graph</main>")
        let task = PlannerTask(title: "Export", handoff: report)
        XCTAssertTrue(planner.saveTask(task))
        let controller = MonitorWindowController(store: MonitorStore(root: root), planner: planner)
        await controller.prepare(.task(task.id), fromChat: true).value
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let initial = try await webView(in: window)
        try await waitFor("Summary", in: initial)
        func picker(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            for child in view.subviews { if let control = picker(child) { return control } }
            return nil
        }
        let control = try XCTUnwrap(picker(try XCTUnwrap(window.contentView)))
        for (segment, expected) in [(1, "Graph"), (0, "Summary")] {
            control.selectedSegment = segment
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
            window.contentView?.layoutSubtreeIfNeeded()
            let page = try await webView(in: window)
            try await waitFor(expected, in: page)
            XCTAssertEqual(controller.shareButton.link, .task(task.id))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("dashboards").path))
    }

    func testServerLinkNeedsExplicitOpenAndDetachingStopsPoll() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = PlannerStore(url: root.appendingPathComponent("tasks.json"))
        let task = PlannerTask(title: "Check servers", dashID: MonitorStore.serverStatusID)
        XCTAssertTrue(planner.saveTask(task))
        try Data(#"{"servers":[{"id":"one","name":"One","group":"Team","sshTarget":"example"}]}"#.utf8)
            .write(to: root.appendingPathComponent("servers.json"))
        let began = XCTestExpectation(description: "Interactive polling starts")
        let cancelled = XCTestExpectation(description: "Detaching cancels polling")
        let store = MonitorStore(root: root) { _ in
            began.fulfill()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { cancelled.fulfill() }
            throw CancellationError()
        }
        let controller = MonitorWindowController(store: store, planner: planner)
        let link = DashLink.board(MonitorStore.serverStatusID, taskID: task.id)
        await controller.prepare(link, fromChat: true).value
        defer { controller.window?.close() }
        XCTAssertEqual(controller.shareButton.link, link)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(store.readings.contains(where: { $0.refreshing }))
        await controller.prepare(link).value
        await fulfillment(of: [began], timeout: 3)
        XCTAssertTrue(planner.setDash(nil, for: task.id, replacing: MonitorStore.serverStatusID))
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertNil(controller.shareButton.link)
    }

    private func webView(in window: NSWindow) async throws -> WKWebView {
        func find(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews { if let web = find(child) { return web } }
            return nil
        }
        let host = try XCTUnwrap(window.contentView)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let web = find(host) { return web }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try XCTUnwrap(find(host))
    }

    private func waitFor(_ value: String, in web: WKWebView) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            let result = try? await web.callAsyncJavaScript("return document.body?.innerText ?? ''",
                                                             arguments: [:], in: nil, contentWorld: .defaultClient)
            if let text = result as? String, text.contains(value) { return }
            try await Task.sleep(for: .milliseconds(35))
        }
        XCTFail("Missing handoff content")
    }
}
