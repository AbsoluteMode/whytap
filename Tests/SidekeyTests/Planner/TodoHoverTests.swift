import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TodoHoverTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("planner.json") }
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: directory) }

    func testCompleteReopenAndOpeningBoundaryPreserveHistoryOnDisk() throws {
        let store = PlannerStore(url: url)
        let old = PlannerTask(title: "Earlier", createdAt: Date(timeIntervalSince1970: 100))
        let next = PlannerTask(title: "Next", createdAt: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(store.saveTask(old)); XCTAssertTrue(store.saveTask(next))
        let model = TodoHoverModel(store: store)
        model.begin()
        let firstCompletion = Date(timeIntervalSince1970: 1_790_000_000)
        model.toggle(old.id, now: firstCompletion)
        XCTAssertEqual(model.tasks.map(\.id), [next.id, old.id])
        XCTAssertEqual(model.tasks.last?.completedAt, firstCompletion)
        // It can be undone before the panel closes.
        model.toggle(old.id)
        XCTAssertEqual(model.tasks.map(\.id), [old.id, next.id])
        XCTAssertNil(model.tasks.first?.completedAt)
        let finalCompletion = firstCompletion.addingTimeInterval(90)
        model.toggle(old.id, now: finalCompletion)
        model.showingHistory = true
        XCTAssertEqual(model.tasks.map(\.id), [old.id])
        model.showingHistory = false
        XCTAssertEqual(model.tasks.count, 2, "History navigation is still the same opening")
        model.end(); model.begin()
        XCTAssertEqual(model.tasks.map(\.id), [next.id])
        model.showingHistory = true
        XCTAssertEqual(model.tasks.first?.completedAt, finalCompletion)
        let restored = TodoHoverModel(store: PlannerStore(url: url))
        restored.begin(); restored.showingHistory = true
        XCTAssertEqual(restored.tasks.first?.completedAt, finalCompletion)
        restored.toggle(old.id)
        XCTAssertTrue(restored.tasks.isEmpty)
        restored.showingHistory = false
        XCTAssertEqual(restored.tasks.map(\.id), [old.id, next.id])
    }

    func testLegacyArchiveHasUnknownCompletionTimeAndKeepsItWhileEditing() throws {
        let legacy = PlannerTask(title: "Old completed task", completed: true)
        var archive = PlannerStore.Archive(); archive.tasks = [legacy]
        let bytes = try JSONEncoder().encode(archive)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var tasks = try XCTUnwrap(json["tasks"] as? [[String: Any]])
        tasks[0].removeValue(forKey: "completedAt"); json["tasks"] = tasks
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let store = PlannerStore(url: url)
        XCTAssertTrue(store.canWrite)
        var edited = try XCTUnwrap(store.archive.tasks.first)
        XCTAssertNil(edited.completedAt)
        edited.title = "Edited legacy task"
        XCTAssertTrue(store.saveTask(edited))
        XCTAssertNil(store.archive.tasks.first?.completedAt, "Do not invent an old completion time")
        let model = TodoHoverModel(store: store); model.begin()
        XCTAssertTrue(model.tasks.isEmpty)
        model.showingHistory = true
        XCTAssertEqual(model.tasks.count, 1)
    }

    func testDraftSurvivesCloseAndSaveFailureDoesNotCompleteOrClearIt() throws {
        var fail = false
        var activity: [Bool] = []
        let store = PlannerStore(url: url, write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url)
        })
        let model = TodoHoverModel(store: store, activityChanged: { activity.append($0) })
        model.begin(); model.draft = "  Keep draft  "
        model.end(); XCTAssertEqual(activity.last, true)
        model.begin(); XCTAssertEqual(model.draft, "  Keep draft  ")
        fail = true
        XCTAssertFalse(model.submit()); XCTAssertEqual(model.draft, "  Keep draft  ")
        XCTAssertTrue(store.archive.tasks.isEmpty)
        fail = false
        XCTAssertTrue(model.submit()); XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.lastAddedID, store.archive.tasks.last?.id)
        let id = try XCTUnwrap(model.tasks.first?.id)
        fail = true; model.toggle(id)
        XCTAssertFalse(try XCTUnwrap(model.tasks.first).completed)
        XCTAssertTrue(model.completedThisOpening.isEmpty)
        model.end(); XCTAssertEqual(activity.last, false)
        model.draft = String(repeating: "x", count: 501)
        XCTAssertFalse(model.submit()); XCTAssertNotNil(model.validationMessage)
        let invalid = model.draft
        model.draft = invalid
        XCTAssertNotNil(model.validationMessage, "An unchanged native binding write must preserve the error")
        model.draft = ""; XCTAssertNil(model.validationMessage)
        XCTAssertEqual(activity.last, false)
        model.draft = " \n\t "
        model.begin(); model.end()
        XCTAssertEqual(activity.last, false, "Invisible whitespace is not an unsaved task")
    }

    func testInlineRoutingKeyboardAndNativeHitBand() {
        XCTAssertEqual(HoverSlotRouter.effect(for: .tasks), .openPanel(.tasks))
        XCTAssertEqual(HoverToolRegistry.info(for: .tasks).kind, .inlinePanel)
        XCTAssertTrue(IslandHoverPanelMode.tasks.needsKeyboardFocus)
        XCTAssertTrue(IslandView.menuStaysOpen(.tasks, glance: false))
        let height = IslandView.hoverPanelHeight(for: .tasks)
        XCTAssertEqual(height, IslandDropModeControl.detachedPanelGap + TodoHoverView.contentHeight)
        for width: CGFloat in [310, 360, 500] {
            let pill = CGRect(x: 500, y: 600, width: width, height: 38)
            let zone = IslandHoverPanelHitZone(compactFrame: pill, bandHeight: height)
            XCTAssertEqual(zone.drawerFrame.width, width)
            XCTAssertFalse(IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: CGPoint(x: pill.midX, y: zone.drawerFrame.minY + 1), activeFrames: zone.activeFrames))
        }
    }

    func testNativeReturnActionAddsTaskWithoutShowingOrActivatingWindow() async throws {
        _ = NSApplication.shared
        let model = TodoHoverModel(store: PlannerStore(url: url)); model.begin()
        let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {}))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 310, height: 290),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(host).first { $0.placeholderString == "Add a task" })
        XCTAssertTrue(window.makeFirstResponder(field))
        field.stringValue = "Written with native Return"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(model.draft, "Written with native Return")
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(model.store.archive.tasks.map(\.title), ["Written with native Return"])
        XCTAssertEqual(model.draft, "")
        // Native Return must keep both the rejected text and its explanation.
        field.stringValue = String(repeating: "x", count: 501)
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertNotNil(model.validationMessage)
        XCTAssertEqual(model.draft.count, 501)
        XCTAssertEqual(model.store.archive.tasks.count, 1)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    func testTitleOnlyEditsAndCircleCompletesInBothHosts() async throws {
        for detached in [false, true] {
            let store = PlannerStore(url: directory.appendingPathComponent("list-\(detached).json"))
            let model = TodoHoverModel(store: store)
            model.begin()
            let root = PlannerTask(title: "Edit", status: "На приёмке · Проверить правку")
            XCTAssertTrue(store.saveTask(root))
            let step = try XCTUnwrap(store.addTasks(["Check the wrap"], under: root.id).first)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let controller = TodoFloatingController(model: model, defaults: defaults,
                                                    screenshotProtected: { false }, present: { _ in XCTFail() })
            if detached { model.detach() }
            let host = NSHostingView(rootView: TodoHoverView(model: model, floating: detached ? controller : nil, onBack: {})
                .environment(\.islandEdgeStyle, true))
            let frame = CGRect(x: -20000, y: -20000, width: 350, height: 290)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()

            // A fast first press can arrive before the island mouse monitor
            // turns off click-through. Exercise the native route into SwiftUI.
            let backing = detached ? nil : EdgeTasksPointerPanel(frame: window.frame)
            if let backing {
                backing.alphaValue = 0
                window.ignoresMouseEvents = true
                backing.follow(window, drawer: window.frame)
            }
            defer { backing?.dismiss(); backing?.close() }
            let target: NSWindow = backing ?? window

            func click(_ x: CGFloat, y: CGFloat = 104) async throws {
                // In the 350 pt panel both controls share the first title's baseline.
                let local = host.convert(CGPoint(x: x, y: y), to: nil)
                let point = target.convertPoint(fromScreen: window.convertPoint(toScreen: local))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    target.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(70))
            }
            XCTAssertEqual(model.listRows.map(\.id), [root.id])
            try await click(48)
            XCTAssertNil(model.opened)
            XCTAssertNil(model.picker)
            XCTAssertEqual(model.editor?.kind, .title(root.id))
            model.editor?.text = "Updated title"
            XCTAssertTrue(model.commitEditor())
            try await Task.sleep(for: .milliseconds(70))
            XCTAssertEqual(model.listRows.map(\.task.title), ["Updated title"])
            XCTAssertEqual(store.archive.tasks.map(\.id), [root.id, step.id])
            XCTAssertEqual(model.tasks.first?.status, root.status)
            XCTAssertEqual(model.compactSnapshot.counts[.review], 1)
            XCTAssertFalse(store.archive.tasks.contains(where: \.completed))
            try await click(22)
            XCTAssertTrue(store.archive.tasks.allSatisfy(\.completed))
            XCTAssertNil(model.compactSnapshot.counts[.review])
            model.showingHistory = true
            XCTAssertEqual(model.listRows.map(\.id), [root.id])
            XCTAssertEqual(store.archive.tasks.first?.status, root.status)
            XCTAssertNil(model.opened)
        }
    }

    func testTitleFeedbackLeavesSpaceBeyondTheTextTransparent() throws {
        func render(hovered: Bool = false, focused: Bool = false, pressed: Bool = false,
                    disabled: Bool = false) throws -> Data {
            let button = Button {} label: {
                TodoCompletionTitle(title: "Task", completed: false)
                    .frame(width: 224, height: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TodoTaskTitleStyle(completed: false, hovered: hovered, focused: focused))
            .environment(\.islandHoverNativePressed, pressed)
            .disabled(disabled)
            let image = try XCTUnwrap(ImageRenderer(content: button).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let trailing = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh / 2))
            XCTAssertEqual(trailing.alphaComponent, 0)
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          c.alphaComponent > 0.3 else { continue }
                    XCTAssertEqual(c.redComponent, c.greenComponent, accuracy: 0.01)
                    XCTAssertEqual(c.greenComponent, c.blueComponent, accuracy: 0.01)
                }
            }
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let idle = try render()
        let hover = try render(hovered: true)
        XCTAssertNotEqual(idle, hover)
        XCTAssertNotEqual(hover, try render(focused: true))
        XCTAssertNotEqual(hover, try render(hovered: true, pressed: true))
        XCTAssertNotEqual(idle, try render(disabled: true))
        XCTAssertEqual(try render(disabled: true), try render(hovered: true, disabled: true))
    }

    func testReviewCaptionAndCircleHover() throws {
        for label in ["На приёмке", "Готово к приёмке", "Ready for review", "ready_to_check"] {
            let task = PlannerTask(title: "Edit", status: label + " · Проверь строку")
            let preview = TodoTaskPreview(task: task, status: task.status, parent: nil)
            XCTAssertEqual(preview.displayStatus, "Ready for review · Проверь строку")
            XCTAssertEqual(preview.text, "Edit\nReady for review · Проверь строку")
        }
        let task = PlannerTask(title: "Edit", status: "На приёмке")
        XCTAssertEqual(TodoTaskPreview(task: task, status: task.status, parent: nil).displayStatus, "Ready for review")
        XCTAssertNil(TodoTaskPreview(task: task, status: "В работе · проверить", parent: nil).reviewCaption)
        XCTAssertNil(TodoTaskPreview(task: task, status: "готово", parent: nil).reviewCaption)
        func render(_ hovered: Bool, disabled: Bool = false) throws -> Data {
            let button = Button {} label: {
                Image(systemName: "circle").font(.system(size: 14)).frame(width: 16, height: 18)
            }
            .buttonStyle(TodoCheckStyle(completed: false, hovered: hovered, focused: false))
            .disabled(disabled)
            let renderer = ImageRenderer(content: button)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            for x in [3, bitmap.pixelsWide - 4] {
                for y in [3, bitmap.pixelsHigh - 4] {
                    XCTAssertEqual(bitmap.colorAt(x: x, y: y)?.alphaComponent, 0)
                }
            }
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        XCTAssertNotEqual(try render(false), try render(true))
        XCTAssertEqual(try render(false, disabled: true), try render(true, disabled: true))
    }

    func testWrappedTitleHoverBrightensOnlyExistingGlyphs() throws {
        func render(hovered: Bool, focused: Bool = false) throws -> NSBitmapImageRep {
            let button = Button {} label: {
                TodoCompletionTitle(title: "Move Tasks using any empty space", completed: false)
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 155, alignment: .leading)
            }
            .buttonStyle(TodoTaskTitleStyle(completed: false, hovered: hovered, focused: focused))
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: button).cgImage))
        }
        let idle = try render(hovered: false)
        XCTAssertGreaterThan(idle.pixelsHigh, 24)
        for focused in [false, true] {
            let hover = try render(hovered: true, focused: focused)
            XCTAssertEqual(hover.pixelsHigh, idle.pixelsHigh)
            XCTAssertEqual(hover.pixelsWide, idle.pixelsWide)
            var addedInk = 0, brighter = 0
            for y in 0..<idle.pixelsHigh {
                for x in 0..<idle.pixelsWide {
                    let before = try XCTUnwrap(idle.colorAt(x: x, y: y)).alphaComponent
                    let after = try XCTUnwrap(hover.colorAt(x: x, y: y)).alphaComponent
                    if before == 0 && after > 0.05 { addedInk += 1 }
                    if after > before + 0.05 { brighter += 1 }
                }
            }
            XCTAssertEqual(addedInk, 0, "Hover must not draw lines or a background")
            XCTAssertGreaterThan(brighter, 0)
        }
    }

    func testOffscreenTodoFixtures() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"] else {
            throw XCTSkip("Set WHYTap_TODO_RENDER_DIR for synthetic offscreen To Do fixtures")
        }
        _ = NSApplication.shared
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = PlannerStore(url: url)
        let model = TodoHoverModel(store: store); model.begin()
        for width: CGFloat in [310, 360, 500] {
            try await render(model, width: width, name: "empty", destination: destination)
        }
        for title in ["Купить кофе", "Review the launch checklist and confirm every calendar integration with the team before Friday", "Ответить на письмо", "Finish the draft"] {
            model.draft = title; XCTAssertTrue(model.submit())
        }
        let id = try XCTUnwrap(model.tasks.first?.id)
        model.toggle(id, now: Date(timeIntervalSince1970: 1_792_518_000))
        for width: CGFloat in [310, 360, 500] {
            try await render(model, width: width, name: "tasks", destination: destination)
            model.showingHistory = true
            try await render(model, width: width, name: "history", destination: destination)
            model.showingHistory = false
        }
        let cards = PlannerStore(url: directory.appendingPathComponent("cards.json"))
        for name in ["Whytap", "whycode", "Design"] { _ = try cards.createProject(name) }
        let cardsModel = TodoHoverModel(store: cards)
        let chart = PlannerTask(title: "Рост звёзд на GitHub", status: "На приёмке · Сверь график за неделю.", project: "Whytap")
        XCTAssertTrue(cards.saveTask(chart))
        _ = try cards.addTasks(["Проверить данные за сегодня"], under: chart.id)
        XCTAssertTrue(cards.saveTask(PlannerTask(title: "Подсказки в редакторе", status: "В работе", project: "whycode")))
        XCTAssertTrue(cards.saveTask(PlannerTask(title: "Выбрать шрифт", status: "Нужен выбор", project: "Design")))
        XCTAssertTrue(cards.saveTask(PlannerTask(title: "Заказать кофе")))
        XCTAssertTrue(cards.saveTask(PlannerTask(title: "Подготовить вопросы к созвону")))
        for width: CGFloat in [310, 360] {
            try await render(cardsModel, width: width, name: "cards", destination: destination)
        }
        model.draft = String(repeating: "long ", count: 110); XCTAssertFalse(model.submit())
        try await render(model, width: 310, name: "validation", destination: destination)
        try await render(model, width: 310, name: "long-list", destination: destination)
    }

    private func render(_ model: TodoHoverModel, width: CGFloat, name: String, destination: URL) async throws {
        // Each offscreen host is a separate opening, just as in the real drawer.
        let fixture = TodoHoverModel(store: model.store)
        fixture.begin()
        fixture.showingHistory = name == "history"
        fixture.draft = model.draft
        if name == "tasks", let completed = model.store.archive.tasks.first(where: \.completed) {
            fixture.toggle(completed.id)
            fixture.toggle(completed.id, now: completed.completedAt ?? Date())
        }
        if name == "validation" { XCTAssertFalse(fixture.submit()) }
        if name == "long-list" {
            for index in 1...12 {
                fixture.draft = "Existing task \(index)"; XCTAssertTrue(fixture.submit())
            }
        }
        let host = NSHostingView(rootView: TodoHoverView(model: fixture, onBack: {})
            .islandHoverGlassSurface()
            .environment(\.islandEdgeStyle, true)
            .environment(\.colorScheme, .dark))
        let size = NSSize(width: width, height: TodoHoverView.contentHeight)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: size); window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        if name == "long-list" {
            fixture.draft = "Newest task is visible after Return"
            XCTAssertTrue(fixture.submit())
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
        }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: destination.appendingPathComponent("\(name)-\(Int(width)).png"))
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }
}
