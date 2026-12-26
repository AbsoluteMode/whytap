import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TodoSearchFieldTests: XCTestCase {
    func testTypingFiltersInPlaceAndReturnCreatesFromTheSameField() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = ProcessInfo.processInfo.environment["WHYTAP_TASK_SEARCH_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

        for edge in [true, false] {
            let name = edge ? "edge" : "notch"
            let url = directory.appendingPathComponent("\(name).json")
            let store = PlannerStore(url: url)
            let titles = ["Сверить продажи за декабрь", "Проверить лимиты API", "Обновить график релизов"]
            _ = try store.addTasks(titles)
            let original = try Data(contentsOf: url)
            let model = TodoHoverModel(store: store)
            model.begin()
            let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {})
                .environment(\.islandEdgeStyle, edge)
                .background(Color(white: 0.09)).environment(\.colorScheme, .dark))
            let frame = CGRect(x: -22000, y: -22000, width: edge ? 310 : 360, height: TodoHoverView.contentHeight)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }

            func capture(_ state: String) async throws {
                try await Task.sleep(for: .milliseconds(80))
                host.layoutSubtreeIfNeeded()
                guard let output else { return }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("tasks-\(name)-\(state).png"))
            }
            func inputs(_ view: NSView) -> [NSTextField] {
                if let field = view as? NSTextField, field.isEditable, field.isEnabled { return [field] }
                return view.subviews.flatMap(inputs)
            }
            try await capture("all")
            XCTAssertEqual(inputs(host).count, 1)
            let field = try XCTUnwrap(inputs(host).first)
            XCTAssertTrue(window.makeFirstResponder(field))
            func type(_ value: String) {
                field.stringValue = value
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            }
            type("лимиты")
            try await capture("match")
            XCTAssertEqual(model.draft, "лимиты")
            XCTAssertEqual(model.rows.map { $0.task.title }, [titles[1]])
            let newTitle = "Согласовать бюджет"
            type(newTitle)
            try await capture("empty")
            XCTAssertTrue(model.rows.isEmpty)
            XCTAssertEqual(try Data(contentsOf: url), original, "Searching must leave the archive untouched")
            XCTAssertTrue(inputs(host).first === field)
            XCTAssertTrue(field.sendAction(field.action, to: field.target))
            try await capture("added")
            XCTAssertTrue(model.draft.isEmpty)
            XCTAssertEqual(model.rows.map { $0.task.title }, titles + [newTitle])
            XCTAssertEqual(PlannerStore(url: url).archive.tasks.map(\.title), titles + [newTitle])
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
    }
}
