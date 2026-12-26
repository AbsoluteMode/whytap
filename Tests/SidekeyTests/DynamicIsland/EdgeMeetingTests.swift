import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeMeetingTests: XCTestCase {
    func testStopLeadsEveryPageAndKeepsTheOriginalToolKeys() throws {
        let saved: [HoverTool] = [.notes, .calendar, .monitor, .clipboard, .inputLang, .tasks, .help]
        var bindings = HotkeyConfiguration.defaults
        bindings.toolShortcuts = [.notes: .combo(.optionOne), .clipboard: .combo(.optionTwo)]
        let shortcuts = bindings.edgeBindings()
        let registered = ToolHotkeyBinding.resolve(bindings.toolShortcuts)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let anchor = EdgeAnchor(side: side, fraction: 0.72)
            for slots in [[], saved, saved + [.meetingRecord], [.meetingRecord] + saved] {
                let initial = EdgeFanLayout(anchor: anchor, slots: slots, bindings: shortcuts)
                let search = EdgeFanSearch(savedOffset: 0)
                var seen = Set<HoverTool>()
                for offset in 0...slots.count {
                    let layout = EdgeFanLayout(anchor: anchor, slots: slots, recording: true,
                                               bindings: shortcuts, offset: offset, search: search)
                    XCTAssertEqual(layout.tools.first, .meetingRecord)
                    XCTAssertEqual(layout.tools.filter { $0 == .meetingRecord }.count, 1)
                    XCTAssertEqual(layout.window.selection, slots)
                    XCTAssertFalse(layout.window.canMove(.meetingRecord))
                    seen.formUnion(layout.tools)
                    for binding in registered where layout.tools.contains(binding.tool) {
                        let shortcut = try XCTUnwrap(layout.labels[binding.tool]?.shortcut)
                        let routed = try XCTUnwrap(registered.first { $0.shortcut == shortcut })
                        XCTAssertEqual(routed.tool, binding.tool)
                        XCTAssertEqual(HoverSlotRouter.effect(for: routed.tool),
                                       binding.tool == .notes ? .openNotes : .openPanel(.history))
                    }
                    XCTAssertEqual(layout.labels[.meetingRecord]?.shortcut, bindings.meetingRecordShortcut)
                    let row = layout.rect(.tool(.meetingRecord), open: true)
                    XCTAssertEqual(layout.target(at: CGPoint(x: row.midX, y: row.midY), open: true), .tool(.meetingRecord))
                    if !side.horizontal {
                        XCTAssertGreaterThan(layout.rect(.search, open: true).minY, row.maxY)
                        for tool in layout.tools.dropFirst() {
                            XCTAssertLessThan(layout.rect(.tool(tool), open: true).maxY, row.minY)
                        }
                    }
                }
                XCTAssertEqual(seen, Set(slots + [.meetingRecord]))
                XCTAssertEqual(EdgeFanLayout(anchor: anchor, slots: slots, bindings: shortcuts), initial)
            }
        }
    }

    func testSearchDoesNotSelectStopForAnUnrelatedQuery() {
        var search = EdgeFanSearch(savedOffset: 2)
        search.setQuery("перевод")
        let page = EdgeFanWindow(selection: [.calendar], recording: true, offset: 0, matches: search.matches)
        XCTAssertEqual(page.tools.first, .meetingRecord)
        XCTAssertEqual(search.selected, .outputLang)
        _ = search.step(1, in: page)
        XCTAssertNotEqual(search.selected, .meetingRecord)
        search.setQuery("xxyyzz")
        XCTAssertNil(search.selected)
        XCTAssertEqual(EdgeFanWindow(selection: [], recording: true, offset: 2, matches: search.matches).tools,
                       [.meetingRecord])
    }

    func testMeterUsesTheRecordersRollingHistoryAndLeavesSilenceFlat() {
        let state = AppState()
        let silence = EdgeMeetingMeter.samples([])
        XCTAssertEqual(silence, Array(repeating: 0, count: 8))
        state.updateMeetingRecordingState(audioLevel: 0, duration: 1, paused: false)
        XCTAssertEqual(EdgeMeetingMeter.samples(state.meetingRecordingLevels), silence)
        state.updateMeetingRecordingState(audioLevel: 1, duration: 2, paused: false)
        XCTAssertEqual(EdgeMeetingMeter.samples(state.meetingRecordingLevels).last, 1)
        state.updateMeetingRecordingState(audioLevel: 1, duration: 2, paused: true)
        XCTAssertEqual(EdgeMeetingMeter.samples(state.meetingRecordingLevels).last, 0)
        state.clearMeetingRecordingState()
        XCTAssertEqual(EdgeMeetingMeter.samples(state.meetingRecordingLevels), silence)
    }
}
