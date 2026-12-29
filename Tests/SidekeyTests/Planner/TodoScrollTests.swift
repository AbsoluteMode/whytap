import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TodoScrollTests: XCTestCase {
    func testRefreshDuringLiveScrollKeepsThePartialRowInBothHosts() async throws {
        _ = NSApplication.shared
        for floating in [false, true] {
            try await checkRefresh(floating: floating)
        }
    }

    private func checkRefresh(floating: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: folder.lastPathComponent)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = PlannerStore(url: folder.appendingPathComponent("planner.json"))
        _ = try store.addTasks((1...48).map { "Task \($0)" })
        let model = TodoHoverModel(store: store)
        model.begin()
        model.draft = "Pending"
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] }, present: { _ in })
        let frame = CGRect(x: -21800, y: -21400, width: 330, height: 290)
        var edgeHeight: CGFloat?
        let window: NSWindow
        if floating {
            controller.detach(from: frame, moving: false, leaveIsland: { model.end() })
            window = try XCTUnwrap(controller.panel)
        } else {
            window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TodoHoverView(model: model, controller: controller, onBack: {})
                .environment(\.islandEdgeStyle, true)
                .onPreferenceChange(EdgeContentHeight.self) { edgeHeight = $0?.height })
        }
        defer {
            if floating { controller.dock() } else { window.contentView = nil; window.close() }
        }

        func list(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentVisibleRect.height < (scroll.documentView?.frame.height ?? 0) {
                return scroll
            }
            return view.subviews.lazy.compactMap { list(in: $0) }.first
        }
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let scroll = try XCTUnwrap(list(in: host))
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        // End between rows. AppKit reports the nearest ID while the gesture
        // is still in progress. A refresh must not align that row to the top.
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 221))
        scroll.reflectScrolledClipView(scroll.contentView)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(80))
        let y = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(y, 200)
        let top = try XCTUnwrap(model.scrollID)
        let before = window.frame
        let responder = window.firstResponder
        try store.editTasks { $0[40].status = "Working" }
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.minY, y, accuracy: 0.5, floating ? "Detached" : "Edge")
        XCTAssertEqual(model.scrollID, top)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertEqual(window.frame, before)
        XCTAssertTrue(window.firstResponder === responder)
        XCTAssertEqual(model.draft, "Pending")
        XCTAssertFalse(window.isKeyWindow || window.isVisible)

        if !floating { XCTAssertEqual(edgeHeight, TodoHoverView.contentHeight) }
        model.applyFilters(project: .all, status: .work)
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(model.rows.count, 1)
        let height = floating ? window.frame.height : try XCTUnwrap(edgeHeight)
        XCTAssertGreaterThan(height, 98)
        XCTAssertLessThan(height, TodoHoverView.contentHeight)
    }
}
