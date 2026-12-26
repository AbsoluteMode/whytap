import AppKit
import SwiftUI
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class TodoDashLinksTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("planner.json") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fixture(_ store: PlannerStore) -> PlannerTask {
        let task = PlannerTask(title: "Разобрать продажи за декабрь",
                               status: "На приёмке · Сравнить с ноябрём", dashID: "sales",
                               handoff: TodoHandoff(result: "Декабрьские продажи выросли.",
                                                    check: ["Сравнить с ноябрём"]))
        XCTAssertTrue(store.saveTask(task))
        return task
    }

    func testEachOpenTargetKeepsItsTaskIdentityWhenControlsWrap() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: url)
        let task = fixture(store)
        // Space to the right of the circle at 310 pt, at root and level five.
        for width: CGFloat in [257, 172] {
            var opened: [DashLink] = []
            let host = NSHostingView(rootView: TodoDashLinks(task: task, store: store, open: { opened.append($0) })
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true))
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -22000, y: -22000), size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            func findChooser(in view: NSView) -> TodoFilterAnchor? {
                if let anchor = view as? TodoFilterAnchor, !anchor.visibleRect.isEmpty { return anchor }
                for child in view.subviews { if let anchor = findChooser(in: child) { return anchor } }
                return nil
            }
            func shares(in view: NSView) -> [DashLinkButton] {
                if let button = view as? DashLinkButton { return [button] }
                return view.subviews.flatMap(shares)
            }
            let chooser = try XCTUnwrap(findChooser(in: host))
            let rect = chooser.convert(chooser.bounds, to: nil)
            var copied: [DashLink] = []
            var dragged: [String] = []
            let buttons = shares(in: host)
            for button in buttons {
                button.copyLink = { copied.append($0); return true }
                button.startDrag = { item, _ in
                    if let value = (item.item as? NSPasteboardItem)?.string(forType: .string) { dragged.append(value) }
                }
            }
            let taskLink = try XCTUnwrap(buttons.first { $0.link == .task(task.id) && !$0.visibleRect.isEmpty })
            let boardLink = try XCTUnwrap(buttons.first { $0.link == .board("sales", taskID: task.id) && !$0.visibleRect.isEmpty })
            let taskRect = taskLink.convert(taskLink.bounds, to: nil)
            let boardRect = boardLink.convert(boardLink.bounds, to: nil)
            XCTAssertLessThanOrEqual(boardRect.maxX, width)
            XCTAssertGreaterThanOrEqual(boardRect.minX, rect.maxX)
            XCTAssertEqual(abs(boardRect.midY - taskRect.midY), width == 257 ? 0 : 24, accuracy: 1)
            let first = CGPoint(x: taskRect.minX - 20, y: taskRect.midY)
            let second = CGPoint(x: rect.minX - 24, y: rect.midY)
            func interact(at point: CGPoint, dragging: Bool = false) async throws {
                let events: [NSEvent.EventType] = dragging ? [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
                    : [.leftMouseDown, .leftMouseUp]
                for type in events {
                    let offset: CGFloat = (dragging && type != .leftMouseDown) ? 8 : 0
                    let location = CGPoint(x: point.x + offset, y: point.y)
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try await interact(at: first)
            try await interact(at: second)
            for frame in [taskRect, boardRect] {
                let point = CGPoint(x: frame.midX, y: frame.midY)
                try await interact(at: point)
                try await interact(at: point, dragging: true)
            }
            XCTAssertEqual(opened, [.task(task.id), .board("sales", taskID: task.id)])
            XCTAssertEqual(copied, opened)
            XCTAssertEqual(dragged, opened.map(\.string))
            XCTAssertEqual(store.archive.tasks, [task])
        }
    }

    func testPersonalMenuAndHandoffRemovalStayIndependent() throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: url)
        let task = fixture(store)
        let original = try XCTUnwrap(task.handoff)
        let menu = TodoDashControl.menu(task: task, store: store, choices: [("targets", "Targets")])
        menu.performActionForItem(at: 0)
        let replacement = try XCTUnwrap(store.archive.tasks.first)
        XCTAssertEqual(replacement.dashID, "targets")
        XCTAssertEqual(replacement.handoff, original)
        let newer = TodoHandoff(result: "Revised")
        try store.editTasks { try TodoTree.update(task.id, handoff: .set(newer), in: &$0, now: Date()) }
        XCTAssertFalse(store.removeHandoff(for: task.id, replacing: original))
        XCTAssertEqual(store.archive.tasks.first?.handoff, newer)
        let detach = TodoDashControl.menu(task: replacement, store: store, choices: [])
        let action = try XCTUnwrap(detach.item(withTitle: "Detach Dash"))
        detach.performActionForItem(at: detach.index(of: action))
        XCTAssertNil(store.archive.tasks.first?.dashID)
        XCTAssertEqual(store.archive.tasks.first?.handoff, newer)
        XCTAssertTrue(store.setDash("sales", for: task.id, replacing: nil))
        XCTAssertTrue(store.removeHandoff(for: task.id, replacing: newer))
        let reopened = try XCTUnwrap(PlannerStore(url: url).archive.tasks.first)
        XCTAssertNil(reopened.handoff)
        XCTAssertEqual(reopened.dashID, task.dashID)
        XCTAssertEqual(reopened.title, task.title)
    }

    func testTaskLinksInListDetailsAndHistory() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_DASH_PREVIEW_DIR"] else { return }
        _ = NSApplication.shared
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = PlannerStore(url: url)
        let task = fixture(store)
        let single = PlannerTask(title: "Проверить лимиты API", handoff: TodoHandoff(result: "Доступно 60%"))
        XCTAssertTrue(store.saveTask(single))
        for state in ["both", "expanded", "history"] {
            let model = TodoHoverModel(store: store)
            model.begin()
            if state == "expanded" { model.toggleOpened(single.id) }
            if state == "history" {
                XCTAssertTrue(store.setCompleted(task.id, true, now: Date(timeIntervalSince1970: 1_798_269_600)))
                model.showingHistory = true
            }
            let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {})
                .environment(\.islandEdgeStyle, true)
                .background(Color(white: 0.09)).environment(\.colorScheme, .dark))
            let size = NSSize(width: 310, height: TodoHoverView.contentHeight)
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
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: destination.appendingPathComponent("tasks-handoff-\(state).png"))
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
    }
}
