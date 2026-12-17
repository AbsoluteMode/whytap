import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Exercise the real two-button rows and their AppKit targets, without
/// posting input, opening anything or using the installed app's preferences.
@MainActor
final class IslandHoverMoreToolsTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var hovered: IslandHoverHitTargetID?
        @Published var tools: [HoverTool] = [.vocab, .filler, .inputLang, .hotkeys, .brightness, .translate,
                                            .quit, .screenshot, .help]
        var opened: [HoverTool] = []
    }

    private struct Fixture: View {
        @ObservedObject var model: Model
        let width: CGFloat
        let bridge: IslandHoverHitBridge

        var body: some View {
            let description = model.hovered.flatMap { target in
                target.tool.map { tool in
                    let info = HoverToolRegistry.info(for: tool)
                    return target.isPin ? "Add \(info.title) to Hover" : info.description
                }
            }
            VStack(spacing: 0) {
                IslandHoverMoreToolsStrip(expanded: true, description: description,
                                          bridge: bridge, hitContext: "more", action: {})
                    .frame(height: IslandHoverControlsLayout.descriptionHeight)
                IslandHoverMoreToolsSection(tools: model.tools, panelWidth: width, bridge: bridge,
                    hitContext: "more", mode: .fast, hovered: $model.hovered,
                    onActivate: { model.opened.append($0) })
            }
            .frame(width: width)
            .islandHoverGlassSurface()
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
        }
    }

    func testSplitTargetsInNativeGlass() throws {
        for width: CGFloat in [310, 326, 390] { try verify(width: width) }
    }

    private func verify(width: CGFloat) throws {
        let suite = "HoverMoreActions.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.notes, .caseVault, .tasks])
        let initial = store.slots
        let model = Model()
        let bridge = IslandHoverHitBridge()
        bridge.layoutStore = store
        bridge.setEnabled(true)
        bridge.setContext("more")
        let host = NSHostingView(rootView: Fixture(model: model, width: width, bridge: bridge))
        let height = IslandHoverControlsLayout.descriptionHeight
            + IslandHoverMoreToolsLayout.sectionHeight(toolCount: model.tools.count)
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            bridge.setEnabled(false)
            window.contentView = nil
            window.close()
        }
        let output = ProcessInfo.processInfo.environment["WHYTAP_MORE_TOOLS_RENDER_DIR"]
        func snapshot(_ name: String) throws {
            let end = Date().addingTimeInterval(output == nil ? 0.04 : 0.22)
            while Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
            }
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            guard let output else { return }
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("more-\(Int(width))-\(name).png"))
        }
        func frame(_ id: IslandHoverHitTargetID) throws -> CGRect {
            try XCTUnwrap(bridge.targetFrame(id, in: window))
        }
        func press(_ point: NSPoint, _ id: IslandHoverHitTargetID) {
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
            XCTAssertEqual(bridge.pressedID, id)
        }
        func release(_ point: NSPoint) {
            bridge.mouseUp(at: point, in: window, allowed: true)
            XCTAssertFalse(bridge.consumesPointerSequence)
            XCTAssertNil(bridge.pressedID)
        }
        try snapshot("idle")
        let column = IslandHoverControlsLayout.tileWidth(panelWidth: width)
        for tool in model.tools {
            let open = IslandHoverHitTargetID(surface: .moreTools, tool: tool)
            let pin = IslandHoverHitTargetID(pin: tool)
            let left = try frame(open), right = try frame(pin)
            XCTAssertEqual(left.maxX, right.minX, accuracy: 0.01)
            XCTAssertEqual(left.midY, right.midY, accuracy: 0.01)
            XCTAssertEqual(left.width + right.width, column, accuracy: 0.5)
            XCTAssertEqual(left.height, 30)
            XCTAssertGreaterThanOrEqual(right.width, 24)
            let icon = NSPoint(x: left.minX + 12, y: left.midY)
            let label = NSPoint(x: left.maxX - 18, y: left.midY)
            let plus = NSPoint(x: right.midX, y: right.midY)
            for point in [icon, label, plus] {
                let target = try XCTUnwrap(bridge.contextMenuTarget(at: point, in: window, allowed: true))
                XCTAssertEqual(IslandHoverToolMenu.items(for: target, slots: store.slots), [.bindHotkey(tool), .add(tool)])
            }
            for (start, end, id) in [(label, plus, open), (plus, label, pin)] {
                press(start, id)
                bridge.mouseDragged(at: end, in: window, allowed: true)
                XCTAssertNil(bridge.pressedID)
                release(start)
                XCTAssertFalse(bridge.isReordering)
            }
            XCTAssertEqual(store.slots, initial)
            XCTAssertTrue(model.opened.isEmpty)
            if tool == .quit {
                model.hovered = open
                try snapshot("open-hover")
                XCTAssertEqual(try frame(open), left)
                press(label, open)
                try snapshot("open-press")
                release(plus)
                model.hovered = pin
                try snapshot("add-hover")
                XCTAssertEqual(try frame(pin), right)
                press(plus, pin)
                try snapshot("add-press")
                release(label)
                model.hovered = nil
                XCTAssertTrue(model.opened.isEmpty)
                XCTAssertEqual(store.slots, initial)
            }
            for point in [icon, label, NSPoint(x: left.maxX - 0.5, y: left.midY)] {
                press(point, open)
                release(point)
                XCTAssertEqual(model.opened, [tool])
                model.opened.removeAll()
                XCTAssertEqual(store.slots, initial)
            }
            let edge = NSPoint(x: right.minX + 0.5, y: right.midY)
            press(edge, pin)
            release(edge)
            XCTAssertTrue(model.opened.isEmpty)
            XCTAssertEqual(store.slots, Array(initial.dropLast()) + [tool, .settings])
            store.replaceEditableSlots(with: Array(initial.dropLast()))
        }

        let oldAvailability = CalendarAvailability.testOverride
        defer { CalendarAvailability.testOverride = oldAvailability }
        CalendarAvailability.testOverride = false
        model.tools = [.dropMode, .inputLang, .outputLang, .calendar, .subtitles, .translate,
                       .meetingRecord, .monitor, .layoutSwitch]
        try snapshot("long")
        XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .calendar), in: window))
        let pinCalendar = try frame(.init(pin: .calendar))
        let disabled = NSPoint(x: pinCalendar.minX - 20, y: pinCalendar.midY)
        XCTAssertFalse(bridge.mouseDown(at: disabled, in: window, allowed: true))
        XCTAssertNotNil(bridge.targetFrame(.init(surface: .moreTools, tool: .outputLang), in: window))
        XCTAssertEqual(store.slots, initial)
        let plus = NSPoint(x: pinCalendar.midX, y: pinCalendar.midY)
        press(plus, .init(pin: .calendar))
        release(plus)
        XCTAssertTrue(model.opened.isEmpty)
        XCTAssertEqual(store.slots.suffix(2), [.calendar, .settings])
    }
}
