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
        let small = NSSize(width: 120, height: 80)
        let minimum = windowController.windowWillResize(window, to: small)
        XCTAssertGreaterThanOrEqual(minimum.height, 245)
        XCTAssertGreaterThanOrEqual(minimum.width, 310)
        XCTAssertEqual(windowController.shareButton.link, link)
        XCTAssertTrue(store.dashboards.isEmpty)
        XCTAssertIdentical(window.titlebarAccessoryViewControllers.first?.view, windowController.shareButton)
        let web = try await webView(in: window)
        try await waitFor("Done", in: web)
        let changed = try TodoRequest("todo_update", [
            "id": .string(id.uuidString), "handoff": .object(["result":.string("Revised")])
        ])
        _ = try planner.editTasks { try changed.apply(to: &$0, now: Date()) }
        // A replacement creates a new review surface so quotes never cross versions.
        let replacement = try await webView(in: window, replacing: web)
        try await waitFor("Revised", in: replacement)
        let choices = await DashPresenter.choices(in: store)
        XCTAssertEqual(choices.map(\.title), ["Personal"])
        let handoff = try XCTUnwrap(planner.archive.tasks.first?.handoff)
        XCTAssertTrue(planner.removeHandoff(for: id, replacing: handoff))
        XCTAssertNil(windowController.shareButton.link)
        XCTAssertFalse(windowController.shareButton.isEnabled)
        XCTAssertEqual(window.title, "Dash")
        await windowController.prepare(.board(id.uuidString, taskID: id), fromChat: true).value
        XCTAssertEqual(window.title, "Personal")
        let boardMinimum = windowController.windowWillResize(window, to: small)
        XCTAssertLessThan(boardMinimum.height, minimum.height)
        XCTAssertLessThan(boardMinimum.width, minimum.width)
        XCTAssertEqual(windowController.shareButton.link, .board(id.uuidString, taskID: id))
        XCTAssertTrue(planner.setDash(nil, for: id, replacing: id.uuidString))
        XCTAssertNil(windowController.shareButton.link)
        await windowController.prepare(link, fromChat: true).value
        XCTAssertNil(windowController.shareButton.link)
        XCTAssertEqual(window.title, "Dash")
        XCTAssertTrue(FileManager.default.fileExists(atPath: personal.path))
    }

    func testTaskFileOpensInOnePageWithOptionalReviewNotes() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = PlannerStore(url: root.appendingPathComponent("tasks.json"))
        let layout = """
        <style>:root { --tone: rgb(40, 50, 60) } body { color: var(--tone) }
        .check, .skip, h2 { display:none !important } main { height: 180px }</style>
        <main><label><input type="checkbox">Graph</label></main>
        <iframe srcdoc="foreign"></iframe><input type="file"><a href="about:blank">Link</a>
        <script>document.body.remove()</script>
        """
        let report = TodoHandoff(result: "Summary", check: ["Try it"], skip: ["Recording"], html: layout)
        let task = PlannerTask(title: "Export", handoff: report)
        XCTAssertTrue(planner.saveTask(task))
        let controller = MonitorWindowController(store: MonitorStore(root: root), planner: planner)
        await controller.prepare(.task(task.id), fromChat: true).value
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let web = try await webView(in: window)
        try await waitFor("Try it", in: web)
        let state = try await web.callAsyncJavaScript("""
            const art = document.querySelector("article").shadowRoot;
            const graph = art.querySelector("main");
            graph.querySelector("label").click();
            document.querySelector(".check label").click();
            return [getComputedStyle(graph).color, graph.textContent, graph.querySelector("input").checked,
                    document.querySelector(".check input").checked, document.querySelector(".skip").offsetHeight > 0,
                    document.querySelector("header").getBoundingClientRect().top >= graph.getBoundingClientRect().bottom,
                    art.querySelectorAll("iframe,script,a[href],input[type=file]").length].join("|");
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        XCTAssertEqual(state as? String, "rgb(40, 50, 60)|Graph|true|true|true|true|0")
        XCTAssertEqual(controller.shareButton.link, .task(task.id))
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("dashboards").path))

        // A change to only the custom layout still invalidates the page.
        var revised = task.node
        revised.handoff = TodoHandoff(result: "Summary", check: ["Try it"], skip: ["Recording"],
                                      html: "<style>main{position:absolute;inset:0}</style><main>Updated</main>")
        try planner.editTasks { $0[0] = revised }
        let replacement = try await webView(in: window, replacing: web)
        let deadline = ContinuousClock.now + .seconds(4)
        var content: String?
        repeat {
            try await Task.sleep(for: .milliseconds(30))
            content = try await replacement.evaluateJavaScript("document.querySelector('article')?.shadowRoot?.textContent") as? String
        } while content?.contains("Updated") != true && ContinuousClock.now < deadline
        XCTAssertTrue(content?.contains("Updated") == true)
        let fits = try await replacement.evaluateJavaScript("""
            (() => {
                const artwork = document.querySelector('article').shadowRoot.querySelector('main').getBoundingClientRect();
                return artwork.height > 0 && artwork.bottom <= document.querySelector('p').getBoundingClientRect().top;
            })()
            """)
        XCTAssertEqual(fits as? Bool, true)
    }

    func testHTMLAloneIsTheWholeFileWithNoTabs() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = PlannerStore(url: root.appendingPathComponent("tasks.json"))
        let report = TodoHandoff(html: "<main><details><summary>Inspect</summary>Ready</details></main>")
        let task = PlannerTask(title: "Example", handoff: report)
        XCTAssertTrue(planner.saveTask(task))
        let controller = MonitorWindowController(store: MonitorStore(root: root), planner: planner)
        await controller.prepare(.task(task.id)).value
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let web = try await webView(in: window)
        try await waitFor("Inspect", in: web)
        func hasTabs(_ view: NSView) -> Bool {
            if view is NSSegmentedControl { return true }
            for child in view.subviews where hasTabs(child) { return true }
            return false
        }
        XCTAssertFalse(hasTabs(try XCTUnwrap(window.contentView)))
        let state = try await web.evaluateJavaScript("""
           document.querySelector("summary").click();
           [document.body.childElementCount, document.body.firstElementChild.tagName, document.querySelector("details").open].join("|")
           """)
        XCTAssertEqual(state as? String, "1|MAIN|true")
        XCTAssertEqual(controller.shareButton.link, .task(task.id))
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

    private func webView(in window: NSWindow, replacing previous: WKWebView? = nil) async throws -> WKWebView {
        func find(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView, web !== previous { return web }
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
