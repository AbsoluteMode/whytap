import AppKit
import SwiftUI
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class TodoDashControlTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("planner.json") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAttachReplaceAndDetachByIDIncludingHistoryAndMissingBoards() throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: url)
        let task = PlannerTask(title: "Compare markets", status: "ready_to_check")
        XCTAssertTrue(store.saveTask(task))
        let choices = [("east", "Sales"), ("west", "Sales"), ("server-status", "Server status")]
        let add = TodoDashControl.menu(task: task, store: store, choices: choices)
        XCTAssertEqual(add.items.map(\.title), ["Sales · east", "Sales · west", "Server status"])
        add.performActionForItem(at: 1)
        let linked = try XCTUnwrap(store.archive.tasks.first)
        XCTAssertEqual(linked.dashID, "west")
        let change = TodoDashControl.menu(task: linked, store: store, choices: choices)
        XCTAssertEqual(change.items.filter { $0.state == .on }.map(\.title), ["Sales · west"])
        change.performActionForItem(at: 2)
        XCTAssertEqual(store.archive.tasks.first?.dashID, "server-status")
        XCTAssertTrue(store.setCompleted(task.id, true))

        let history = TodoHoverModel(store: PlannerStore(url: url))
        history.begin()
        history.showingHistory = true
        let completed = try XCTUnwrap(history.tasks.first)
        XCTAssertEqual(completed.dashID, "server-status")
        let missing = TodoDashControl.menu(task: completed, store: history.store, choices: [])
        XCTAssertFalse(try XCTUnwrap(missing.items.first).isEnabled)
        let detach = try XCTUnwrap(missing.item(withTitle: "Detach Dash"))
        missing.performActionForItem(at: missing.index(of: detach))
        XCTAssertNil(history.tasks.first?.dashID)
        XCTAssertEqual(history.tasks.first?.status, task.status)
        XCTAssertTrue(try XCTUnwrap(history.tasks.first?.completed))
    }

    func testAnOldMenuCannotReplaceANewerAgentHandoff() throws {
        let store = PlannerStore(url: url)
        let task = PlannerTask(title: "Backlog", dashID: "previous")
        XCTAssertTrue(store.saveTask(task))
        let stale = TodoDashControl.menu(task: task, store: store, choices: [("old", "Old")])
        XCTAssertTrue(PlannerStore(url: url).setDash("handoff", for: task.id, replacing: task.dashID))
        stale.performActionForItem(at: 0)
        XCTAssertEqual(store.archive.tasks.first?.dashID, "handoff")
        XCTAssertEqual(PlannerStore(url: url).archive.tasks.first?.dashID, "handoff")
    }

    func testPrimaryActionOpensOnlyItsBoardAndChevronPresentsOnlyTheChooser() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: url)
        let task = PlannerTask(title: "Review", dashID: "report")
        XCTAssertTrue(store.saveTask(task))
        var opened: [DashLink] = []
        var reads = 0
        let control = TodoDashControl(task: task, store: store, open: { opened.append($0) },
                                      choices: { reads += 1; return [("report", "Quarterly report")] })
        let host = NSHostingView(rootView: control.disabled(false))
        let window = NSWindow(contentRect: CGRect(x: -22000, y: -22000, width: 240, height: 50),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        try await Task.sleep(for: .milliseconds(90))
        host.layoutSubtreeIfNeeded()
        func anchor(in view: NSView) -> TodoFilterAnchor? {
            if let anchor = view as? TodoFilterAnchor { return anchor }
            for child in view.subviews { if let found = anchor(in: child) { return found } }
            return nil
        }
        let trigger = try XCTUnwrap(anchor(in: host))
        let rect = trigger.convert(trigger.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(rect.width, 22)
        var seen: NSMenu?
        trigger.showMenu = { menu, _, _ in seen = menu }
        func click(_ x: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: rect.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await click(rect.minX - 24)
        XCTAssertEqual(opened, [.board("report", taskID: task.id)])
        XCTAssertEqual(reads, 0)
        try await click(rect.midX)
        XCTAssertEqual(seen?.items.first?.title, "Quarterly report")
        XCTAssertEqual(reads, 1)
        host.rootView = control.disabled(true)
        try await Task.sleep(for: .milliseconds(60))
        try await click(rect.minX - 24)
        try await click(rect.midX)
        XCTAssertEqual(opened, [.board("report", taskID: task.id)])
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(store.archive.tasks, [task])
    }

    func testBothButtonTargetsHaveDistinctFeedbackAndIgnoreHoverWhenDisabled() throws {
        for chevron in [false, true] {
            func render(hovered: Bool = false, focused: Bool = false, pressed: Bool = false,
                        disabled: Bool = false) throws -> Data {
                let button = Button {} label: {
                    if chevron { Image(systemName: "chevron.down").frame(width: 22) }
                    else { Text("Open Dash") }
                }
                .buttonStyle(TodoDashButtonStyle(ink: .white, hovered: hovered, focused: focused))
                .environment(\.islandHoverNativePressed, pressed)
                .disabled(disabled)
                .padding(3)
                let image = try XCTUnwrap(ImageRenderer(content: button).cgImage)
                return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            }
            let idle = try render()
            let hover = try render(hovered: true)
            XCTAssertNotEqual(idle, hover)
            XCTAssertNotEqual(hover, try render(focused: true))
            XCTAssertNotEqual(hover, try render(hovered: true, pressed: true))
            XCTAssertNotEqual(idle, try render(disabled: true))
            XCTAssertEqual(try render(disabled: true), try render(hovered: true, disabled: true))
        }
    }

    func testOffscreenTasksPreview() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_DASH_PREVIEW_DIR"] else { return }
        _ = NSApplication.shared
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = PlannerStore(url: url)
        let report = PlannerTask(title: "Разобрать продажи за декабрь",
                                 status: "На приёмке · Сравнить с ноябрём", dashID: "sales")
        let limits = PlannerTask(title: "Проверить лимиты API", status: "В работе")
        XCTAssertTrue(store.saveTask(report))
        XCTAssertTrue(store.saveTask(limits))
        for width: CGFloat in [310, 360] {
            let model = TodoHoverModel(store: store)
            model.begin()
            model.toggleOpened(limits.id)
            let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {})
                .environment(\.islandEdgeStyle, width == 360)
                .background(Color(white: 0.09)).environment(\.colorScheme, .dark))
            let size = NSSize(width: width, height: TodoHoverView.contentHeight)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -22000, y: -22000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let filename = width == 360 ? "tasks.png" : "tasks-310.png"
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: destination.appendingPathComponent(filename))
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
    }
}
