import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TodoCompletionTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("planner.json") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // SwiftUI immediately completes transactions without an observing view.
    private func host(_ model: TodoHoverModel) -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {}))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 350, height: 290),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    func testAnimationKeepsSavedRowsInPlaceUntilAllStrokesFinish() async throws {
        let store = PlannerStore(url: file)
        let model = TodoHoverModel(store: store)
        let ids = try store.addTasks(["Short", "A longer title that wraps onto the next line", "Third"]).map(\.id)
        model.begin()
        let window = host(model)
        defer { window.contentView = nil; window.close() }
        model.toggle(ids[0], animated: true)
        model.toggle(ids[1], animated: true)
        XCTAssertEqual(model.rows.map(\.id), ids)
        XCTAssertEqual(model.striking, Set(ids.prefix(2)))
        XCTAssertEqual(PlannerStore(url: file).archive.tasks.map(\.completed), [true, true, false])
        let sorted = expectation(description: "Both checks finish before sorting")
        let observation = model.$striking.first(where: { $0.isEmpty }).sink { _ in sorted.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [sorted], timeout: 2)
        XCTAssertEqual(model.rows.map(\.id), [ids[2], ids[0], ids[1]])
    }

    func testUndoAndHistoryDuringStrokeKeepTreeAndTimestamps() throws {
        let store = PlannerStore(url: file)
        let model = TodoHoverModel(store: store)
        let roots = try store.addTasks(["Project", "Other"]).map(\.id)
        let steps = try store.addTasks(["One", "Two"], under: roots[0]).map(\.id)
        model.begin()
        model.toggleOpened(roots[0])
        let window = host(model)
        defer { window.contentView = nil; window.close() }
        let initial = model.rows
        model.toggle(roots[0], animated: true)
        XCTAssertEqual(model.rows.map(\.id), initial.map(\.id))
        XCTAssertEqual(model.striking, Set([roots[0]] + steps))
        model.toggle(roots[0], animated: true)
        XCTAssertTrue(model.striking.isEmpty)
        XCTAssertEqual(model.rows, initial)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        model.toggle(steps[0], now: now, animated: true)
        XCTAssertEqual(model.rows.map(\.id), initial.map(\.id))
        model.showingHistory = true
        XCTAssertTrue(model.striking.isEmpty)
        XCTAssertEqual(model.rows.map(\.id), [steps[0]])
        XCTAssertEqual(model.rows.first?.task.completedAt, now)
        XCTAssertEqual(model.rows.first?.parentTitle, "Project")
        model.showingHistory = false
        XCTAssertEqual(model.rows.map(\.id), [roots[0], steps[1], steps[0], roots[1]])
    }

    func testReducedMotionAndClosingDuringStroke() throws {
        let store = PlannerStore(url: file)
        let model = TodoHoverModel(store: store)
        let ids = try store.addTasks(["First", "Second", "Third"]).map(\.id)
        model.begin()
        let window = host(model)
        defer { window.contentView = nil; window.close() }
        model.toggle(ids[0], animated: false)
        XCTAssertTrue(model.striking.isEmpty)
        XCTAssertEqual(model.rows.map(\.id), [ids[1], ids[2], ids[0]])
        model.toggle(ids[1], animated: true)
        model.detach()
        model.end()
        XCTAssertEqual(model.striking, [ids[1]])
        model.returnToIsland()
        model.begin()
        XCTAssertTrue(model.striking.isEmpty)
        XCTAssertEqual(model.rows.map(\.id), [ids[2], ids[0], ids[1]])
        model.end()
        model.begin()
        XCTAssertEqual(model.rows.map(\.id), [ids[2]])
    }

    func testOffscreenDestinationKeepsScrollAnchorOnNextTask() async throws {
        let store = PlannerStore(url: file)
        let model = TodoHoverModel(store: store)
        let ids = try store.addTasks((1...35).map { "Page \($0)" }).map(\.id)
        model.begin()
        model.scrollID = ids[9]
        let window = host(model)
        defer { window.contentView = nil; window.close() }
        let sorted = expectation(description: "Offscreen task rejoins the list")
        let observation = model.$exiting.drop(while: { $0.isEmpty }).first(where: { $0.isEmpty })
            .sink { _ in sorted.fulfill() }
        defer { observation.cancel() }
        model.toggle(ids[9], animated: true)
        await fulfillment(of: [sorted], timeout: 2)
        XCTAssertEqual(model.scrollID, ids[10])
        XCTAssertEqual(model.rows.last?.id, ids[9])
    }
}
