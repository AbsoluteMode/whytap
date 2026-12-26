import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class TodoFloatingPanelTests: XCTestCase {
    private let desktop = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var defaults: UserDefaults { UserDefaults(suiteName: directory.lastPathComponent)! }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: directory.lastPathComponent)
        try? FileManager.default.removeItem(at: directory)
    }

    private func render(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(90))
        let host = try XCTUnwrap(window.contentView?.superview)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isKeyWindow || window.isVisible)
        XCTAssertEqual(host.bounds.size, window.frame.size)
        let floating = window is TodoFloatingPanel
        if floating {
            XCTAssertFalse(window.hasShadow || window.isOpaque)
            XCTAssertEqual(window.backgroundColor.alphaComponent, 0)
            for view in [host, try XCTUnwrap(window.contentView)] {
                let layer = try XCTUnwrap(view.layer)
                XCTAssertEqual(layer.cornerRadius, IslandDropModeControl.detachedPanelCornerRadius)
                XCTAssertEqual(layer.cornerCurve, .continuous)
                XCTAssertFalse(layer.isOpaque)
                XCTAssertTrue(layer.masksToBounds)
                XCTAssertEqual(layer.bounds.size, window.frame.size)
            }
        }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let corners = [0, bitmap.pixelsWide - 1].flatMap { x in
            [0, bitmap.pixelsHigh - 1].map { y in bitmap.colorAt(x: x, y: y)?.alphaComponent ?? -1 }
        }
        if floating { XCTAssertEqual(corners, [0, 0, 0, 0]) }
        let output = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"]
        if let layer = host.layer, floating {
            // Simulate an opaque frame backing separately from the native PNG.
            // Test the actual outer layer, with all four native edges intact.
            let backing = CALayer()
            backing.frame = layer.bounds
            backing.backgroundColor = NSColor.black.cgColor
            layer.insertSublayer(backing, at: 0)
            defer { backing.removeFromSuperlayer() }
            let w = Int(layer.bounds.width), h = Int(layer.bounds.height)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            layer.render(in: ctx)
            let data = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * w + x) * 4 + 3] }
            let samples = [alpha(0, 0), alpha(w - 1, 0), alpha(0, h - 1), alpha(w - 1, h - 1), alpha(w / 2, h / 2)]
            if output != nil { print("FRAME PROBE", name, samples) }
            XCTAssertEqual(samples, [0, 0, 0, 0, 255])
        }
        guard let out = output else { return }
        print("FRAME", name, host.bounds, corners, "shadow", window.hasShadow, "clip", host.layer?.cornerRadius ?? -1)
        for (background, suffix) in [(0.13, ""), (0.76, "-light")] {
            // An invisible window has no WindowServer backdrop behind its glass.
            // Composite the native snapshot onto a known test desktop.
            let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide,
                pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            canvas.size = host.bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: canvas))
            NSColor(white: background, alpha: 1).setFill()
            host.bounds.fill()
            let image = NSImage(size: host.bounds.size)
            image.addRepresentation(bitmap)
            image.draw(in: host.bounds, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            let png = try XCTUnwrap(canvas.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + suffix + ".png"))
        }
    }

    func testProjectsInBothHostsWithNativeReturnAndLongNames() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: directory.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store)
        model.begin()
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        let source = NSPanel(contentRect: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        source.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: TodoHoverView(model: model, controller: controller, onBack: {})
            .background(Color(white: 0.13)).environment(\.colorScheme, .dark))
        source.contentView = host
        defer { controller.dock(); source.contentView = nil; source.close() }
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        func submit(_ value: String, in window: NSWindow) async throws {
            let field = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.isEditable })
            XCTAssertTrue(window.makeFirstResponder(field))
            field.stringValue = value
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertTrue(field.sendAction(field.action, to: field.target))
            try await Task.sleep(for: .milliseconds(50))
            window.makeFirstResponder(nil)
        }
        model.showProjects(.filter)
        try await render(source, "projects-first")
        try await submit("Whytap", in: source)
        XCTAssertEqual(model.filter, .named("Whytap"))
        try await render(source, "projects-empty")
        try await submit("Проверить новый экран", in: source)
        let id = try XCTUnwrap(model.tasks.first?.id)
        XCTAssertEqual(model.tasks.first?.project, "Whytap")
        model.showProjects(.filter)
        model.projectDraft = "Подготовка материалов для декабрьской встречи"
        model.createProject()
        for title in ["Согласовать текст", "Проверить правки в макете", "Подготовить отчёт", "Разослать участникам"] {
            model.draft = title
            XCTAssertTrue(model.submit())
        }
        let long = model.filter
        try await render(source, "projects-long")
        model.showProjects(.filter)
        try await render(source, "projects-chooser")
        model.chooseProject(.all)
        try await render(source, "projects-all")
        model.chooseProject(.named("Whytap"))
        controller.detach(from: source.frame, moving: false, leaveIsland: { model.end() })
        source.contentView = nil
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertEqual(panel.title, "Tasks")
        try await render(panel, "projects-detached-one")
        let one = panel.frame
        model.showProjects(.filter)
        try await render(panel, "projects-detached-chooser")
        model.chooseProject(long)
        try await render(panel, "projects-detached-long")
        XCTAssertEqual(panel.frame.maxY, one.maxY)
        XCTAssertGreaterThanOrEqual(panel.frame.height, one.height)
        model.chooseProject(.named("Whytap"))
        try await render(panel, "projects-detached-back")
        XCTAssertEqual(panel.frame.height, one.height, accuracy: 1)
        model.toggleOpened(id)
        try await render(panel, "projects-expanded")
        model.showProjects(.move(id))
        try await render(panel, "projects-move")
        try await submit("Обзор", in: panel)
        XCTAssertTrue(model.tasks.isEmpty)
        model.chooseProject(.named("Обзор"))
        XCTAssertEqual(model.tasks.map(\.id), [id])
        try await render(panel, "projects-after-move")
        model.toggle(id)
        try await render(panel, "projects-after-complete")
        model.showingHistory = true
        try await render(panel, "projects-history")
        XCTAssertLessThanOrEqual(panel.frame.height, one.height)
        model.showingHistory = false
        try await render(panel, "projects-after-history")
        XCTAssertEqual(panel.frame.height, one.height, accuracy: 1)
    }

    func testOneDragMovesTheLiveListAndReturnsTheEditorWithoutActivation() async throws {
        _ = NSApplication.shared
        var activity: [Bool] = []
        let store = PlannerStore(url: directory.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store) { activity.append($0) }
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.setSurface(.navigation)
        bridge.setContext("tasks")
        var displays = [desktop]
        var presentations = 0
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { displays },
                                                present: { _ in presentations += 1 })
        model.begin()
        let parent = try XCTUnwrap(store.addTasks(["Prepare the release notes", "Check screenshots on a small display",
                                                    "Send the draft for feedback"]).first?.id)
        _ = try store.addTasks(["Compare English and Russian copy", "Confirm the version"], under: parent)
        model.beginEditing(.status(parent))
        model.editor?.text = "Waiting for screenshots"
        XCTAssertTrue(model.commitEditor())
        model.toggleOpened(parent)
        model.draft = "Check the final build"
        var dismissals = 0
        let observation = bridge.dismissals.sink {
            dismissals += 1
            model.end()
            bridge.setEnabled(false)
        }
        defer { observation.cancel() }
        let content = TodoHoverView(model: model, controller: controller, onBack: {
            bridge.dismissForTodoDetach()
        }).environment(\.islandHoverNavigation, IslandHoverNavigationContext(bridge: bridge, context: "tasks"))
            .islandHoverHitRegion(bridge: bridge, surface: .navigation)
            .islandHoverGlassSurface()
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        let source = NSPanel(contentRect: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        source.isReleasedWhenClosed = false
        source.contentView = host
        host.frame = CGRect(origin: .zero, size: source.frame.size)
        defer { controller.dock(); source.contentView = nil; source.close() }
        try await render(source, "island-310")
        let marker = try XCTUnwrap(bridge.todoDrag.marker)
        let rect = marker.convert(marker.bounds, to: nil)
        XCTAssertFalse(bridge.mouseDown(at: CGPoint(x: 125, y: 190), in: source, allowed: true))
        XCTAssertFalse(bridge.mouseDown(at: CGPoint(x: 125, y: 103), in: source, allowed: true))
        XCTAssertFalse(bridge.todoDrag.begin(CGPoint(x: 28, y: 265), in: source), "Back")
        XCTAssertFalse(bridge.todoDrag.begin(CGPoint(x: 125, y: 224), in: source), "Text entry")
        XCTAssertTrue(bridge.todoDrag.begin(CGPoint(x: 125, y: 208), in: source), "Gap below entry")
        bridge.todoDrag.finish()
        XCTAssertGreaterThan(rect.width, 100)
        XCTAssertEqual(rect.minX, 52, accuracy: 1)
        let historyHit = bridge.mouseDown(at: CGPoint(x: 251, y: 265), in: source, allowed: true)
        XCTAssertFalse(historyHit, "title drag active: \(bridge.todoDrag.active), rect: \(rect)")
        let origin = CGPoint(x: rect.midX, y: rect.midY)
        XCTAssertTrue(bridge.mouseDown(at: origin, in: source, allowed: true))
        bridge.mouseDragged(at: CGPoint(x: origin.x+2, y: origin.y), in: source, allowed: true)
        bridge.mouseUp(at: origin, in: source, allowed: true)
        XCTAssertNil(controller.panel)
        XCTAssertTrue(bridge.mouseDown(at: origin, in: source, allowed: true))
        bridge.cancelPress()
        let point = CGPoint(x: origin.x + 180, y: origin.y - 100)
        bridge.mouseDragged(at: point, in: source, allowed: true)
        XCTAssertNil(controller.panel)
        XCTAssertTrue(bridge.mouseDown(at: origin, in: source, allowed: true))
        bridge.mouseDragged(at: point, in: source, allowed: true)
        XCTAssertEqual(dismissals, 1)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertTrue(bridge.blocksPillAfterTodoDrag)
        bridge.updateTodoDragExit(insidePill: false)
        XCTAssertTrue(bridge.blocksPillAfterTodoDrag)
        XCTAssertTrue(bridge.consumesPointerSequence)
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(model.visible && model.detached)
        XCTAssertEqual(model.opened, parent)
        XCTAssertEqual(model.draft, "Check the final build")
        XCTAssertFalse(activity.contains(false))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.styleMask.contains([.nonactivatingPanel, .resizable]))
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]))
        XCTAssertFalse(panel.hidesOnDeactivate || panel.canBecomeMain)
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertEqual(panel.frame.minX, source.frame.minX + 180, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, source.frame.maxY - 100, accuracy: 1)
        source.contentView = nil
        let end = CGPoint(x: origin.x + 380, y: origin.y - 160)
        bridge.mouseDragged(at: end, in: source, allowed: false)
        bridge.mouseUp(at: end, in: source, allowed: false)
        XCTAssertFalse(bridge.consumesPointerSequence)
        bridge.updateTodoDragExit(insidePill: true)
        XCTAssertTrue(bridge.blocksPillAfterTodoDrag)
        bridge.updateTodoDragExit(insidePill: false)
        bridge.updateTodoDragExit(insidePill: true)
        XCTAssertFalse(bridge.blocksPillAfterTodoDrag)
        XCTAssertEqual(panel.frame.minX, source.frame.minX + 380, accuracy: 1)
        XCTAssertEqual(presentations, 1)
        XCTAssertTrue(controller.reveal())
        XCTAssertTrue(controller.panel === panel)
        try await render(panel, "floating-310")
        XCTAssertFalse(panel.drag.begin(CGPoint(x: 24, y: 265), in: panel))
        XCTAssertFalse(panel.drag.begin(CGPoint(x: 255, y: 265), in: panel))
        XCTAssertFalse(panel.drag.begin(CGPoint(x: 180, y: 220), in: panel))
        XCTAssertTrue(panel.drag.begin(CGPoint(x: 248, y: panel.frame.height - 42), in: panel),
                      "Free space below the header")
        panel.drag.finish()
        let start = panel.frame
        func send(_ type: NSEvent.EventType, _ at: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        let title = try XCTUnwrap(panel.drag.marker)
        let frame = title.convert(title.bounds, to: nil)
        let grab = CGPoint(x: frame.midX, y: frame.midY)
        XCTAssertEqual(frame.minX, 68, accuracy: 1)
        try send(.leftMouseDown, grab)
        XCTAssertTrue(panel.drag.active)
        try await render(panel, "pressed-310")
        XCTAssertEqual(title.convert(title.bounds, to: nil), frame)
        try send(.leftMouseDragged, CGPoint(x: grab.x + 41, y: grab.y - 31))
        try send(.leftMouseUp, grab)
        XCTAssertEqual(panel.frame.minX, start.minX + 41, accuracy: 1)
        XCTAssertEqual(panel.frame.minY, start.minY - 31, accuracy: 1)
        XCTAssertFalse(panel.isKeyWindow || panel.isVisible)
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: panel))
        panel.setContentSize(CGSize(width: 380, height: 246))
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        XCTAssertEqual(panel.frame.height, 246)
        try await render(panel, "floating-380")
        model.beginEditing(.title(parent))
        model.editor?.text = "Keep this unfinished edit"
        try await render(panel, "editing-380")
        let saved = panel.frame
        panel.performClose(nil)
        XCTAssertEqual(dismissals, 1)
        XCTAssertFalse(controller.reveal())
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertNil(controller.panel)
        XCTAssertFalse(model.visible || model.detached)
        XCTAssertEqual(activity.last, true)
        model.begin()
        XCTAssertEqual(model.editor?.text, "Keep this unfinished edit")
        XCTAssertEqual(model.opened, parent)
        XCTAssertEqual(model.draft, "Check the final build")
        model.editor = nil
        model.showingHistory = true
        controller.detach(from: source.frame, moving: false, leaveIsland: { model.end() })
        let again = try XCTUnwrap(controller.panel)
        XCTAssertEqual(again.frame.minX, saved.minX)
        XCTAssertEqual(again.frame.maxY, saved.maxY)
        XCTAssertEqual(again.frame.width, saved.width)
        XCTAssertLessThan(again.frame.height, saved.height)
        let preferred = try XCTUnwrap(defaults.string(forKey: TodoFloatingController.frameKey))
        XCTAssertEqual(NSRectFromString(preferred), saved)
        XCTAssertTrue(model.showingHistory)
        displays = [desktop.offsetBy(dx: 1600, dy: -100)]
        controller.settle()
        XCTAssertTrue(displays[0].contains(again.frame))
        controller.dock()
        model.begin()
        XCTAssertTrue(model.showingHistory)
        model.draft = ""
        model.end()
        XCTAssertEqual(activity.last, false)
    }

    func testDetachedListFitsWrappedRowsAndReflowsAfterWidthChanges() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: directory.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store)
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        model.begin()
        let rows = try store.addTasks((1...4).map { "Sample \($0). Compare the two versions and record the differences in the test report." })
        let initial = CGRect(x: -21800, y: -21400, width: 351, height: 365)
        defaults.set(NSStringFromRect(initial), forKey: TodoFloatingController.frameKey)
        controller.detach(from: initial, moving: true, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        panel.setCursor = { _ in }
        XCTAssertEqual(panel.frame.height, 283, accuracy: 1, "Fit before the first presentation")
        try await render(panel, "floating-four-351")
        XCTAssertEqual(panel.frame.height, 98 + 4 * 44 + 3 * 3, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, initial.maxY)
        controller.move(to: initial.offsetBy(dx: 30, dy: -7))
        controller.settle()
        let compact = panel.frame
        XCTAssertEqual(compact.height, 283, accuracy: 1)
        XCTAssertEqual(compact.maxY, initial.maxY - 7)

        func send(_ type: NSEvent.EventType, _ at: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        // The top and bottom grips both stop at the content, with no snap back.
        for (start, end) in [(compact.height - 6, compact.height + 70), (6.0, -70.0)] {
            try send(.leftMouseDown, CGPoint(x: 120, y: start))
            try send(.leftMouseDragged, CGPoint(x: 120, y: end))
            XCTAssertEqual(panel.frame, compact)
            try send(.leftMouseUp, CGPoint(x: 120, y: end))
            XCTAssertEqual(panel.frame, compact)
        }
        try send(.leftMouseDown, CGPoint(x: compact.width - 6, y: 120))
        try send(.leftMouseDragged, CGPoint(x: 620, y: 120))
        try await render(panel, "floating-resizing")
        XCTAssertEqual(panel.frame.height, compact.height)
        try send(.leftMouseUp, CGPoint(x: panel.frame.width - 6, y: 120))
        try await render(panel, "floating-four-wide")
        XCTAssertEqual(panel.frame.width, 626)
        XCTAssertEqual(panel.frame.height, 98 + 4 * 32 + 3 * 3, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, compact.maxY)
        for row in rows.dropFirst() { XCTAssertTrue(store.deleteTask(row.id)) }
        try await render(panel, "floating-one")
        XCTAssertEqual(panel.frame.height, 130, accuracy: 1)
        XCTAssertEqual(panel.frame.width, 626)
        model.draft = String(repeating: "a", count: 501)
        XCTAssertFalse(model.submit())
        try await render(panel, "floating-one-validation")
        XCTAssertGreaterThan(panel.frame.height, 160)
        model.draft = ""
        model.toggleOpened(rows[0].id)
        try await render(panel, "floating-one-expanded")
        XCTAssertGreaterThan(panel.frame.height, 130)
        model.toggleOpened(rows[0].id)
        model.showingHistory = true
        try await render(panel, "floating-empty-history")
        XCTAssertLessThan(panel.frame.height, 150)
        XCTAssertEqual(panel.frame.maxY, compact.maxY)
        model.showingHistory = false
        _ = try store.addTasks((1...40).map { "Test item \($0)" })
        try await render(panel, "floating-long")
        XCTAssertEqual(panel.frame.height, initial.height)
        XCTAssertEqual(panel.frame.maxY, compact.maxY)
        XCTAssertLessThan(model.materialized.count, model.rows.count)
        try send(.leftMouseDown, CGPoint(x: 150, y: 6))
        try send(.leftMouseUp, CGPoint(x: 150, y: 156))
        try await render(panel, "floating-short-viewport")
        XCTAssertEqual(panel.frame.height, initial.height - 150)
        XCTAssertEqual(panel.frame.maxY, compact.maxY)
        model.showingHistory = true
        try await render(panel, "floating-empty-history-again")
        XCTAssertLessThan(panel.frame.height, 150)
        controller.dock()
        model.begin()
        model.showingHistory = false
        controller.detach(from: initial, moving: false, leaveIsland: { model.end() })
        let restored = try XCTUnwrap(controller.panel)
        try await render(restored, "floating-manual-restored")
        XCTAssertEqual(restored.frame.width, 626)
        XCTAssertEqual(restored.frame.height, initial.height - 150)
        XCTAssertEqual(restored.frame.maxY, compact.maxY)
    }

    func testBackgroundResizeTrackingUsesTheGripWithoutInterceptingContent() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: directory.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store)
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        model.begin()
        _ = try store.addTasks(["Check the layout at the narrowest size", "Review today's changes",
                                "Compare the two versions", "Send the draft for feedback"])
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 351, height: 365),
                          moving: false, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        let hint = panel.resizeHint
        let frame = panel.frame
        var cursors: [NSCursor] = []
        panel.setCursor = { cursors.append($0) }
        try await render(panel, "floating-grip-idle")
        XCTAssertTrue(hint.window === panel)
        XCTAssertEqual(hint.bounds.size, frame.size)
        XCTAssertNil(hint.hitTest(CGPoint(x: 4, y: 80)))
        XCTAssertTrue(panel.contentView?.trackingAreas.contains {
            $0.owner === hint && $0.options.contains([.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited])
        } == true)
        func event(_ type: NSEvent.EventType, _ at: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let side = CGPoint(x: frame.width - 7, y: frame.height / 2)
        hint.mouseEntered(with: try event(.mouseMoved, side))
        XCTAssertEqual(hint.handle, .right)
        XCTAssertEqual(cursors.last, TodoResizeHandle.right.cursor)
        try await render(panel, "floating-grip-side")
        let corner = CGPoint(x: frame.width - 8, y: 9)
        hint.mouseMoved(with: try event(.mouseMoved, corner))
        XCTAssertEqual(hint.handle, [.bottom, .right])
        try await render(panel, "floating-grip-corner")
        panel.sendEvent(try event(.leftMouseDown, corner))
        XCTAssertTrue(hint.pressed)
        hint.mouseExited(with: try event(.mouseMoved, corner))
        XCTAssertEqual(hint.handle, [.bottom, .right])
        try await render(panel, "floating-grip-pressed")
        panel.sendEvent(try event(.leftMouseUp, corner))
        XCTAssertFalse(hint.pressed)
        hint.mouseMoved(with: try event(.mouseMoved, CGPoint(x: frame.width - 12, y: 22)))
        XCTAssertNil(hint.handle)
        XCTAssertEqual(panel.frame, frame)
        hint.mouseMoved(with: try event(.mouseMoved, side))
        hint.mouseExited(with: try event(.mouseMoved, side))
        XCTAssertNil(hint.handle)
    }

    func testCloseClickLeavesOtherIslandToolsOpen() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -21800, y: -21400, width: 310, height: 290)
        let source = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        source.isReleasedWhenClosed = false
        let panel = TodoFloatingPanel(frame: frame)
        defer { panel.orderOut(nil); source.close() }
        // A deferred window has no number for AppKit to resolve event.window.
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(panel) else { return XCTFail("No isolated window") }
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertEqual(panel.alphaValue, 0)
        let otherTool = IslandHoverMenuDismissObserver.Coordinator()
        let otherView = NSView(frame: source.frame)
        source.contentView = otherView
        otherTool.view = otherView
        let closeClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 28, y: 265),
            modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertTrue(closeClick.window === panel)
        XCTAssertFalse(otherTool.shouldDismiss(closeClick, at: .zero))
    }

    func testNativeFieldReturnAndResizeWithoutMakingPanelKey() async throws {
        _ = NSApplication.shared
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("planner.json")))
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        model.begin()
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                          moving: false, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        try await render(panel, "floating-empty-310")
        XCTAssertLessThan(panel.frame.height, 180)
        XCTAssertEqual(panel.frame.height, panel.maxSize.height)
        let field = try panel.taskEntryField()
        XCTAssertGreaterThanOrEqual(field.bounds.width, panel.frame.width - 48)
        XCTAssertTrue(panel.makeFirstResponder(field))
        field.stringValue = "Capture notes"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(model.draft, "Capture notes")
        try await render(panel, "input-310")
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(model.tasks.map(\.title), ["Capture notes"])
        XCTAssertTrue(model.draft.isEmpty)
        let task = try XCTUnwrap(model.tasks.first)
        model.toggle(task.id)
        model.showingHistory = true
        try await render(panel, "floating-history-310")
        let marker = try XCTUnwrap(panel.drag.marker)
        let rect = marker.convert(marker.bounds, to: nil)
        XCTAssertEqual(rect.minX, 40, accuracy: 1)
        XCTAssertTrue(panel.drag.begin(CGPoint(x: rect.minX + 2, y: rect.midY), in: panel))
        try await render(panel, "history-pressed-310")
        XCTAssertEqual(marker.convert(marker.bounds, to: nil), rect)
        panel.drag.finish()
        XCTAssertEqual(model.rows.map(\.id), [task.id])
        controller.dock()
        model.begin()
        XCTAssertTrue(model.showingHistory)
        XCTAssertEqual(model.completedThisOpening, [task.id])
    }

    func testBlankSpaceDetachesAndMovesWithoutCapturingControls() async throws {
        _ = NSApplication.shared
        let store = PlannerStore(url: directory.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store)
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.setSurface(.navigation)
        bridge.setContext("tasks")
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
                                                screens: { [screen] }, present: { _ in })
        model.begin()
        model.draft = "Do not submit"
        let view = TodoHoverView(model: model, controller: controller, onBack: { model.end() })
            .environment(\.islandHoverNavigation, IslandHoverNavigationContext(bridge: bridge, context: "tasks"))
            .islandHoverHitRegion(bridge: bridge, surface: .navigation)
            .islandHoverGlassSurface()
            .environment(\.colorScheme, .dark)
        let source = NSPanel(contentRect: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        source.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        source.contentView = host
        host.frame = CGRect(origin: .zero, size: source.frame.size)
        defer { controller.dock(); source.contentView = nil; source.close() }
        try await render(source, "tasks-empty")
        let origin = CGPoint(x: 125, y: 33)
        XCTAssertTrue(bridge.mouseDown(at: origin, in: source, allowed: true))
        let end = CGPoint(x: origin.x + 82, y: origin.y - 44)
        bridge.mouseDragged(at: end, in: source, allowed: true)
        bridge.mouseUp(at: end, in: source, allowed: true)
        let panel = try XCTUnwrap(controller.panel)
        try await render(panel, "tasks-moved")
        XCTAssertTrue(panel.frame.contains(source.convertPoint(toScreen: end)))
        XCTAssertFalse(panel.drag.begin(CGPoint(x: 300, y: 155), in: source))
        let start = panel.frame
        let down = CGPoint(x: 125, y: start.height - 98)
        XCTAssertTrue(panel.drag.begin(down, in: panel), "Empty list")
        panel.drag.move(CGPoint(x: down.x + 32, y: down.y - 20), in: panel)
        panel.drag.finish(at: down, in: panel)
        XCTAssertEqual(panel.frame.origin, CGPoint(x: start.minX + 32, y: start.minY - 20))
        _ = try store.addTasks(["Sketch", "Test"])
        try await render(panel, "tasks-two-rows")
        let surface = try XCTUnwrap(panel.drag.background)
        let rows = surface.parts.compactMap { $0.0 == .row ? $0.1 : nil }.sorted { $0.minY < $1.minY }
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertFalse(panel.drag.begin(surface.convert(CGPoint(x: row.midX, y: row.midY), to: nil), in: panel))
        }
        let first = try XCTUnwrap(rows.first)
        XCTAssertTrue(panel.drag.begin(surface.convert(CGPoint(x: first.midX, y: first.maxY + 1), to: nil), in: panel))
        panel.drag.finish()
        _ = try store.addTasks((0..<30).map { "Step \($0)" })
        try await render(panel, "tasks-scroll")
        for y in stride(from: 15, to: panel.frame.height - 90, by: 2) {
            XCTAssertFalse(panel.drag.begin(CGPoint(x: panel.frame.width - 16, y: y), in: panel), "Scroller")
        }
        XCTAssertFalse(panel.isKeyWindow || panel.isVisible)
        XCTAssertEqual(model.draft, "Do not submit")
    }

    func testHandoffProtectsUnsavedEditsWithoutAnIdlePulse() throws {
        var activity: [Bool] = []
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("planner.json"))) {
            activity.append($0)
        }
        model.begin()
        model.detach()
        model.end()
        XCTAssertFalse(activity.contains(false))
        model.returnToIsland()
        XCTAssertFalse(model.visible)
        XCTAssertEqual(activity.last, false)
        model.begin()
        let task = try XCTUnwrap(model.store.addTasks(["Original title"]).first)
        model.beginEditing(.title(task.id))
        model.editor?.text = "Unsaved change"
        model.detach()
        model.end()
        model.returnToIsland()
        XCTAssertFalse(model.visible)
        XCTAssertTrue(activity.last == true)
        model.begin()
        XCTAssertEqual(model.editor?.text, "Unsaved change")
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(model.tasks.first?.title, "Unsaved change")
        model.end()
        XCTAssertEqual(activity.last, false)
    }

    func testGeometryAcrossDisplays() {
        let other = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let left = CGRect(x: -1200, y: -210, width: 1200, height: 920)
        let frame = CGRect(x: -100, y: 300, width: 400, height: 350)
        XCTAssertEqual(TodoPanelGeometry.fitted(frame, screens: [other, left], pointer: CGPoint(x: -50,y: 600)).maxX, 0)
        XCTAssertEqual(TodoPanelGeometry.fitted(frame, screens: [other]).minX, 0)
        XCTAssertEqual(TodoPanelGeometry.fitted(desktop, screens: [other]).height, 900)
        XCTAssertEqual(TodoPanelGeometry.fitted(.zero, screens: [other]).size, TodoPanelGeometry.minimum)
    }
}

extension TodoFloatingPanel {
    func taskEntryField(file: StaticString = #filePath, line: UInt = #line) throws -> NSTextField {
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let inputs = fields(try XCTUnwrap(contentView, file: file, line: line)).filter(\.isEditable)
        XCTAssertEqual(inputs.count, 1, file: file, line: line)
        let input = try XCTUnwrap(inputs.first, file: file, line: line)
        let prompt = IslandScreenResolver.currentDescriptor().edge == nil
            ? "Add a task, press Enter" : "Type a task and press Return"
        XCTAssertEqual(input.placeholderString, prompt, file: file, line: line)
        return input
    }
}
