import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeMeetingTests: XCTestCase {
    func testRecordingHidesOnlyRecordAndKeepsTheOriginalToolKeys() throws {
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
                    XCTAssertFalse(layout.tools.contains(.meetingRecord))
                    XCTAssertFalse(layout.targets.contains(.tool(.meetingRecord)))
                    XCTAssertNil(layout.labels[.meetingRecord])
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
                    XCTAssertEqual(layout.rect(.tool(.meetingRecord), open: true), .zero)
                }
                XCTAssertEqual(seen, Set(slots.filter { $0 != .meetingRecord }))
                let restored = EdgeFanLayout(anchor: anchor, slots: slots, bindings: shortcuts)
                XCTAssertEqual(restored, initial)
                if slots.contains(.meetingRecord) {
                    XCTAssertEqual(restored.labels[.meetingRecord]?.shortcut, bindings.meetingRecordShortcut)
                }
            }
        }
    }

    func testSearchCannotOfferAnotherRecordDuringAMeeting() {
        var search = EdgeFanSearch(savedOffset: 2)
        search.setQuery("перевод", recording: true)
        let page = EdgeFanWindow(selection: [.calendar], recording: true, offset: 0, matches: search.matches)
        XCTAssertEqual(page.tools.first, .outputLang)
        XCTAssertEqual(search.selected, .outputLang)
        _ = search.step(1, in: page)
        XCTAssertNotEqual(search.selected, .meetingRecord)
        search.setQuery("record", recording: true)
        XCTAssertNil(search.selected)
        XCTAssertEqual(search.matches, [])
        search.setQuery("record")
        XCTAssertEqual(search.selected, .meetingRecord)
        let stale = EdgeFanLayout(anchor: .init(side: .right, fraction: 0.4), slots: [],
                                  recording: true, search: search)
        XCTAssertTrue(stale.tools.isEmpty)
        XCTAssertNotNil(stale.emptyResult)
    }

    func testDictationPublishesOneBoundedHistoryPerTickOnlyToItsMeter() {
        let state = AppState()
        var changes = 0
        var snapshots = [[Float]]()
        let app = state.objectWillChange.sink { changes += 1 }
        let meter = state.dictationMeter.$levels.sink { snapshots.append($0) }
        defer { app.cancel(); meter.cancel() }
        let levels = (1...64).map { Float($0) / 64 }
        levels.forEach(state.pushAudioLevel)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(snapshots.count, levels.count + 1)
        for (length, sample) in snapshots.enumerated() {
            XCTAssertEqual(sample, Array(levels.prefix(length).suffix(AudioMeter.bufferSize)))
        }
        state.clearAudioLevels()
        XCTAssertTrue(state.audioLevels.isEmpty)
        XCTAssertEqual(snapshots.last, [])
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
