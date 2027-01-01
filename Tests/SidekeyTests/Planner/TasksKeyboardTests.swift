import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class TasksKeyboardTests: XCTestCase {
    private let desktop = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var defaults: UserDefaults { UserDefaults(suiteName: directory.lastPathComponent)! }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: directory.lastPathComponent)
        try? FileManager.default.removeItem(at: directory)
    }

    private func fixture() throws -> (TodoHoverModel, TodoFloatingController, TodoFloatingPanel) {
        _ = NSApplication.shared
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("planner.json")))
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        model.begin()
        model.draft = "Example"
        XCTAssertTrue(model.submit())
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 329, height: 359),
                          moving: false, leaveIsland: { model.end() })
        return (model, controller, try XCTUnwrap(controller.panel))
    }

    private func settle(_ panel: TodoFloatingPanel) async throws {
        try await Task.sleep(for: .milliseconds(90))
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
    }

    func testMouseRoutingKeepsOnlyEnabledFieldsActiveAndPreservesDraft() async throws {
        let (model, controller, panel) = try fixture()
        defer { controller.dock() }
        try await settle(panel)
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let host = try XCTUnwrap(panel.contentView)
        let field = try XCTUnwrap(fields(host).first { $0.isEditable })
        let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let passive = CGPoint(x: 18, y: 18)
        panel.routePointerDown(at: center)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.makeFirstResponder(field))
        field.stringValue = "Keep this draft"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        panel.routePointerDown(at: passive)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertEqual(model.draft, "Keep this draft")
        XCTAssertFalse(panel.firstResponder is NSText)
        field.isEnabled = false
        panel.routePointerDown(at: center)
        XCTAssertFalse(panel.canBecomeKey)
        field.isEnabled = true
        panel.routePointerDown(at: center)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.makeFirstResponder(field))
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await settle(panel)
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertFalse(panel.canBecomeKey, "Commit should hand keyboard input back")
        XCTAssertEqual(model.tasks.filter { $0.title == "Keep this draft" }.count, 1)
    }

    func testKeyboardCollapseKeepsNavigationUntilTheNextPointerAction() async throws {
        let (_, controller, panel) = try fixture()
        defer { controller.dock() }
        try await settle(panel)
        panel.beginTextEntry()
        panel.navigatingByKeyboard = { true }
        controller.collapse()
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.firstResponder is TodoCompactButton)
        controller.expand(first: nil)
        XCTAssertTrue(panel.canBecomeKey)
        panel.navigatingByKeyboard = { false }
        controller.collapse()
        XCTAssertFalse(panel.canBecomeKey)
        controller.expand(first: nil)
        XCTAssertFalse(panel.canBecomeKey)
    }

    func testPassivePanelDoesNotRequestKeyboardAfterEditingOrCollapsing() async throws {
        let (model, controller, panel) = try fixture()
        defer { controller.dock() }
        try await settle(panel)
        XCTAssertFalse(panel.canBecomeKey, "Opening must leave the external editor in control")
        let task = try XCTUnwrap(model.tasks.first)
        model.beginEditing(.title(task.id))
        try await settle(panel)
        XCTAssertTrue(panel.canBecomeKey, "Explicit rename needs the keyboard")
        model.editor?.text = "Changed"
        XCTAssertTrue(model.commitEditor())
        try await settle(panel)
        XCTAssertEqual(model.tasks.first?.title, "Changed")
        XCTAssertFalse(panel.canBecomeKey, "A completed edit must release the keyboard")
        model.showingHistory = true
        try await settle(panel)
        model.showingHistory = false
        try await settle(panel)
        XCTAssertFalse(panel.canBecomeKey, "Leaving History must not focus Add a task")
        model.draft = "Keep this draft"
        model.beginEditing(.title(task.id))
        try await settle(panel)
        XCTAssertTrue(panel.canBecomeKey)
        model.editor?.text = "Discard this title"
        model.editor = nil
        try await settle(panel)
        XCTAssertFalse(panel.canBecomeKey, "Cancelling a rename must release the keyboard")
        XCTAssertEqual(model.tasks.first?.title, "Changed")
        XCTAssertEqual(model.draft, "Keep this draft")
        XCTAssertNil(model.opened)
        controller.collapse()
        XCTAssertTrue(panel.contentView is TodoCompactBar)
        XCTAssertFalse(panel.canBecomeKey, "Pointer collapse must not retain keyboard focus")
        controller.expand(first: nil)
        try await settle(panel)
        XCTAssertFalse(panel.canBecomeKey, "Restoring the list must not request the keyboard")
        XCTAssertEqual(model.draft, "Keep this draft")
        XCTAssertEqual(model.tasks.first?.title, "Changed")
    }
}
