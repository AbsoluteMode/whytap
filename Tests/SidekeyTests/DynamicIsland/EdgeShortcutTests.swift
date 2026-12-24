import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeShortcutTests: XCTestCase {
    func testSelectionFollowsToolboxUntilEditedAndSurvivesReopening() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        XCTAssertEqual(store.edgeTools, store.slots)
        let tools: [HoverTool] = [.notes, .clipboard, .dropMode, .caseVault, .layoutSwitch, .monitor]
        store.replaceEditableSlots(with: tools)
        XCTAssertEqual(store.edgeTools, tools + [.settings])
        store.toggleEdgeTool(.settings)
        XCTAssertEqual(store.edgeTools, tools)
        XCTAssertEqual(store.slots, tools + [.settings])
        XCTAssertEqual(HoverLayoutStore(defaults: defaults).edgeTools, tools)
        store.toggleEdgeTool(.settings)
        XCTAssertNil(store.edgeSelection)
        let original = store.slots
        for tool in store.edgeTools { store.toggleEdgeTool(tool) }
        let reopened = HoverLayoutStore(defaults: defaults)
        XCTAssertTrue(reopened.edgeTools.isEmpty)
        reopened.toggleEdgeTool(.brightness)
        store.reloadFromDefaults()
        XCTAssertEqual(store.edgeTools, [.brightness])
        XCTAssertEqual(store.slots, original)
        let choices = EdgeShortcutPicker.choices(store.edgeTools)
        XCTAssertEqual(choices.first, .brightness)
        XCTAssertEqual(choices.count, HoverTool.allCases.count)
        XCTAssertEqual(Set(choices), Set(HoverTool.allCases))
    }

    func testPillFitsTheLabelAndOnlyTheHoveredTargetGrows() throws {
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        let simple = EdgeFanLayout(anchor: anchor, slots: [.notes, .inputLang])
        let hint = EdgeFanLayout(anchor: anchor, slots: [.notes, .inputLang], bindings: [.notes: .combo(.optionTwo)])
        let compact = simple.rect(.tool(.notes), open: true)
        XCTAssertLessThan(compact.width, simple.rect(.tool(.inputLang), open: true).width)
        XCTAssertLessThan(compact.width, 90)
        XCTAssertEqual(compact.height, 32)
        XCTAssertEqual(hint.rect(.tool(.notes), open: true).width - compact.width,
                       EdgeShortcutLabel.gap + EdgeShortcutKeys.width(.combo(.optionTwo)))
        let enlarged = simple.rect(.tool(.notes), open: true, magnified: true)
        XCTAssertEqual(enlarged.maxX, compact.maxX, accuracy: 0.001)
        XCTAssertGreaterThan(enlarged.width, compact.width)
        let overhang = CGPoint(x: enlarged.minX + 1, y: enlarged.midY)
        XCTAssertNil(simple.target(at: overhang, open: true))
        XCTAssertEqual(simple.target(at: overhang, open: true, magnified: .tool(.notes)), .tool(.notes))
        let empty = EdgeFanLayout(anchor: anchor, slots: [], selected: [])
        XCTAssertEqual(empty.targets, [.orb, .search, .add])
        XCTAssertEqual(empty.rect(.add, open: false), .zero)
    }

    func testEverySelectionSizeAndMaximumHoveredBoundsFitTheWorkArea() throws {
        let all = HoverTool.allCases
        let shortcut = try XCTUnwrap(AppControlHotkeys.shortcut(from: "command+option+shift+d"))
        let bindings = Dictionary(uniqueKeysWithValues: all.map { ($0, shortcut) })
        for area in [CGRect(x: -1480, y: -430, width: 1440, height: 812),
                     CGRect(x: 1440, y: -50, width: 800, height: 600)] {
            for side in [IslandPosition.left, .right, .bottom, .top] {
                for fraction: CGFloat in [0, 0.10, 0.35, 0.50, 0.81, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    for n in 0...all.count {
                        let selected = Array(all.prefix(n))
                        let layout = EdgeFanLayout(anchor: anchor, slots: [], recording: n % 2 == 1, in: area,
                                                   selected: selected, mode: .smart, bindings: bindings)
                        let frame = anchor.fanFrame(in: area, size: layout.size)
                        XCTAssertTrue(area.contains(frame))
                        XCTAssertEqual(layout.targets.last, .add)
                        XCTAssertEqual(layout.window.selection, selected)
                        XCTAssertLessThanOrEqual(layout.tools.count, 5)
                        if n % 2 == 1 { XCTAssertFalse(layout.window.allTools.contains(.meetingRecord)) }
                        let accessible = (0...layout.window.maxOffset).flatMap { layout.window.tools(at: $0) }
                        XCTAssertEqual(Set(accessible), Set(layout.window.allTools))
                        let sizes = layout.targets.map { layout.rect($0, open: true, magnified: true) }
                        for (i, rect) in sizes.enumerated() {
                            let detail = "\(side) \(fraction) n=\(n) at \(i), \(rect)"
                            XCTAssertTrue(layout.menuBounds.contains(rect), detail)
                            XCTAssertTrue(frame.contains(rect.offsetBy(dx: frame.minX, dy: frame.minY)), detail)
                            XCTAssertFalse(sizes.prefix(i).contains(where: rect.intersects), detail)
                        }
                    }
                }
            }
        }
    }
}
