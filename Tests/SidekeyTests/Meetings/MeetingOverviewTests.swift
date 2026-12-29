import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class MeetingOverviewTests: XCTestCase {
    final class Source: MeetingsSidebarSource {
        var meetings: [MeetingMetaWithLocalState] = []
        var shouldFail = false
        func loadList() async throws -> [MeetingMetaWithLocalState] {
            if shouldFail { throw CocoaError(.fileReadUnknown) }
            return meetings
        }
    }

    private let now = Date(timeIntervalSince1970: 1_792_490_400)

    private func meeting(_ index: Int, status: MeetingProgressStatus = .ready, title: String? = nil) -> MeetingMetaWithLocalState {
        let date = now.addingTimeInterval(-Double(index) * 3600)
        return MeetingMetaWithLocalState(
            id: UUID(), startedAt: date, endedAt: date.addingTimeInterval(900),
            durationSeconds: 900, title: title ?? "Meeting \(index)", syncStatus: .new,
            serverVersion: 1, createdAt: date.addingTimeInterval(901), progressStatus: status
        )
    }

    func testOverviewShowsNewestFiveWhileHistoryKeepsEveryMeeting() async throws {
        let source = Source()
        let meetings = (0..<8).map { meeting($0, status: $0 == 0 ? .updating : .ready) }
        source.meetings = meetings.reversed()
        let model = MeetingListModel(source: source, nowProvider: { self.now })
        model.refresh()
        try await model.awaitLoad()
        XCTAssertEqual(model.recentRows.map(\.id), meetings.prefix(5).map(\.id))
        XCTAssertEqual(model.recentRows.first?.progressStatus, .updating)
        XCTAssertEqual(model.sections.flatMap(\.rows).count, 8)
        XCTAssertEqual(model.page, .overview)
        model.showHistory()
        XCTAssertEqual(model.sections.flatMap(\.rows).count, 8)
        model.showOverview()
        XCTAssertEqual(model.recentRows.count, 5)
    }

    private func recording(_ start: Date, title: String, seconds: Int, silent: Bool = false) -> MeetingMetaWithLocalState {
        MeetingMetaWithLocalState(
            id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(Double(seconds)),
            durationSeconds: seconds, title: title, syncStatus: .new, serverVersion: 1,
            createdAt: start, isNoSpeech: silent
        )
    }

    func testOverviewGroupsOnlyTheNewestFiveByLocalDayAndKeepsOlderYearsDistinct() async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let lastYear = try XCTUnwrap(calendar.date(byAdding: .year, value: -1, to: today))
        let source = Source()
        let newest = recording(today.addingTimeInterval(60), title: "Morning", seconds: 2520)
        let atMidnight = recording(today, title: "No speech detected", seconds: 48, silent: true)
        let beforeMidnight = recording(today.addingTimeInterval(-1), title: "Late", seconds: 0)
        let older = recording(lastYear, title: "Older", seconds: 3600)
        let last = recording(lastYear.addingTimeInterval(-60), title: "Last", seconds: 90)
        let outside = recording(lastYear.addingTimeInterval(-120), title: "Only in History", seconds: 60)
        source.meetings = [outside, last, beforeMidnight, older, atMidnight, newest]
        let model = MeetingListModel(source: source, nowProvider: { self.now })
        model.refresh()
        try await model.awaitLoad()

        XCTAssertEqual(model.recentDays.map(\.id), [today, calendar.startOfDay(for: beforeMidnight.startedAt),
                                                   lastYear, calendar.startOfDay(for: last.startedAt)])
        XCTAssertEqual(model.recentDays.map { $0.rows.map(\.id) },
                       [[newest.id, atMidnight.id], [beforeMidnight.id], [older.id], [last.id]])
        XCTAssertNil(model.recentDays.first?.year)
        XCTAssertEqual(model.recentDays.last?.year, last.startedAt.formatted(.dateTime.year()))
        XCTAssertEqual(model.recentRows.map(\.isNoSpeech), [false, true, false, false, false])
        XCTAssertEqual(model.recentRows.map(\.dateLabel), [newest, atMidnight, beforeMidnight, older, last].map {
            DateFormatter.localizedString(from: $0.startedAt, dateStyle: .none, timeStyle: .short)
        })
        XCTAssertEqual(model.recentRows.map(\.durationLabel), [
            Duration.seconds(2520).formatted(.units(allowed: [.minutes], width: .abbreviated)),
            Duration.seconds(48).formatted(.units(allowed: [.seconds], width: .abbreviated)),
            nil,
            Duration.seconds(3600).formatted(.units(allowed: [.hours], width: .abbreviated)),
            Duration.seconds(60).formatted(.units(allowed: [.minutes], width: .abbreviated))
        ])
        XCTAssertTrue(model.sections.flatMap(\.rows).contains { $0.id == outside.id })
    }

    func testFailedRefreshKeepsReadableMeetingsAndAllowsRetry() async throws {
        let source = Source()
        source.meetings = [meeting(0)]
        let model = MeetingListModel(source: source)
        model.refresh()
        try await model.awaitLoad()
        let previous = model.recentRows
        source.shouldFail = true
        model.refresh()
        try await model.awaitLoad()
        XCTAssertEqual(model.loadState, .failed)
        XCTAssertEqual(model.recentRows, previous)
        source.shouldFail = false
        source.meetings = []
        model.refresh()
        try await model.awaitLoad()
        XCTAssertEqual(model.loadState, .loaded)
        XCTAssertTrue(model.recentRows.isEmpty)
        XCTAssertTrue(model.sections.isEmpty)
    }

    func testInitialFailureIsDistinctFromAnEmptyLoadedStore() async throws {
        let source = Source()
        source.shouldFail = true
        let model = MeetingListModel(source: source)
        model.refresh()
        try await model.awaitLoad()
        XCTAssertEqual(model.loadState, .failed)
        XCTAssertTrue(model.meetings.isEmpty)
        source.shouldFail = false
        model.refresh()
        try await model.awaitLoad()
        XCTAssertEqual(model.loadState, .loaded)
    }

    func testHistorySelectionReturnsToHistoryAndNotesHomeResetsOverview() async {
        let source = Source()
        source.meetings = [meeting(0)]
        let controller = makeController(source)
        controller.showHistoryScreen()
        controller.sidebarDidSelectMeeting(id: source.meetings[0].id)
        controller.returnToMeetingList()
        XCTAssertEqual(controller.listPage, .history)
        controller.showListScreen()
        XCTAssertEqual(controller.listPage, .overview)
    }

    func testDirectNoteLinkReturnsToOverviewAfterEarlierHistoryVisit() async {
        let source = Source()
        source.meetings = [meeting(0)]
        let controller = makeController(source)
        controller.showHistoryScreen()
        controller.selectMeeting(id: source.meetings[0].id)
        XCTAssertEqual(controller.listPage, .overview)
        // Back must also invalidate the queued detail load.
        controller.returnToMeetingList()
        await Task.yield()
        XCTAssertEqual(controller.listPage, .overview)
    }

    func testSettingsBackLinkOnlyAppearsAtTheMeetingOverview() async throws {
        let source = Source()
        let item = meeting(0)
        source.meetings = [item]
        let controller = makeController(source)
        let bar = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NotesTopBar }.first)
        let back = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSHostingView<SettingsBackButton> }.first)
        let divider = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSBox }.first)
        func pressBack(to title: String) {
            XCTAssertFalse(bar.isHidden)
            XCTAssertFalse(divider.isHidden)
            XCTAssertEqual(back.rootView.title, title)
            back.rootView.action()
            XCTAssertTrue(bar.isHidden)
            XCTAssertTrue(divider.isHidden)
        }
        let selection = SettingsWindowSelection()
        selection.notesControllerProvider = { controller }
        selection.select(.notes)
        XCTAssertEqual(selection.backLink?.title, "Meeting Notes")
        XCTAssertTrue(bar.isHidden)
        XCTAssertTrue(divider.isHidden)

        controller.sidebarDidSelectMeeting(id: item.id)
        XCTAssertNil(selection.backLink)
        pressBack(to: "Meetings")
        XCTAssertEqual(selection.backLink?.title, "Meeting Notes")

        controller.showHistoryScreen()
        XCTAssertNil(selection.backLink, "History has its own Meetings button")
        controller.sidebarDidSelectMeeting(id: item.id)
        XCTAssertNil(selection.backLink)
        pressBack(to: "History")
        XCTAssertEqual(controller.listPage, .history)
        XCTAssertNil(selection.backLink)

        controller.selectMeeting(id: item.id)
        XCTAssertNil(selection.backLink, "A direct link shows only the editor bar even before the list loads")
        pressBack(to: "Meetings")
        await Task.yield()
        XCTAssertEqual(controller.listPage, .overview)
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(selection.backLink?.title, "Meeting Notes")
        selection.goBack()
        XCTAssertEqual(selection.shownFeature, .meetings)
    }

    private func makeController(_ source: Source) -> MeetingsContentController {
        MeetingsContentController(source: source, markdownProvider: { _ in "# Example" },
            transcriptProvider: { _ in nil }, bundleURL: nil, bundleAccessRoot: nil)
    }

    /// Synthetic native rendering only. Never launches an app or shows a window.
    func testOffscreenOverviewHistoryAndLoadStates() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEETINGS_RENDER_DIR"] else {
            throw XCTSkip("Set MEETINGS_RENDER_DIR for native layout inspection")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = Source()
        source.meetings = (0..<12).map {
            meeting($0, status: $0 == 0 ? .updating : ($0 == 1 ? .failed : .ready),
                title: $0 == 2 ? "Обсуждение функционала и удобства конструктора форм: очень длинное название встречи для проверки переноса" : nil)
        }
        let model = MeetingListModel(source: source, nowProvider: { self.now })
        model.refresh()
        try await model.awaitLoad()
        for width in [600, 800] {
            try render(model, width: width, to: folder.appendingPathComponent("overview-\(width).png"))
            model.showHistory()
            try render(model, width: width, to: folder.appendingPathComponent("history-\(width).png"))
            model.showOverview()
        }
        model.select(source.meetings[1].id)
        try render(model, width: 600, to: folder.appendingPathComponent("selected-failure.png"))
        model.select(source.meetings[0].id)
        try render(model, width: 600, to: folder.appendingPathComponent("selected-updating.png"))
        model.select(nil)
        source.shouldFail = true
        model.refresh()
        try await model.awaitLoad()
        try render(model, width: 600, to: folder.appendingPathComponent("refresh-error.png"))
        source.shouldFail = false
        source.meetings = []
        model.refresh()
        try await model.awaitLoad()
        try render(model, width: 600, to: folder.appendingPathComponent("empty.png"))
        source.shouldFail = true
        model.refresh()
        try await model.awaitLoad()
        try render(model, width: 600, to: folder.appendingPathComponent("load-error.png"))
    }

    func testOffscreenRecentDaysWithSettingsNavigation() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEETINGS_RENDER_DIR"] else {
            throw XCTSkip("Set MEETINGS_RENDER_DIR for native layout inspection")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = Source()
        let calendar = Calendar.current
        let base = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14)))
        func at(_ days: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: DateComponents(day: -days, hour: hour, minute: minute), to: base))
        }
        source.meetings = try [
            recording(at(0, 16, 40), title: "Презентация проекта", seconds: 2520),
            recording(at(0, 13, 15), title: "Встреча без названия", seconds: 1080),
            recording(at(0, 9, 30), title: "No speech detected", seconds: 48, silent: true),
            recording(at(2, 17, 5), title: "No speech detected", seconds: 32, silent: true),
            recording(at(3, 11, 20), title: "Короткий разговор о планах на неделю", seconds: 360)
        ]
        let model = MeetingListModel(source: source, nowProvider: { base })
        model.refresh()
        try await model.awaitLoad()
        for width in [739, 1059] {
            try render(model, width: width, to: folder.appendingPathComponent("recent-days-\(width).png"),
                       settings: true)
        }
    }

    private func render(_ model: MeetingListModel, width: Int, to url: URL, settings: Bool = false) throws {
        for scheme in [ColorScheme.light, .dark] {
            let size = NSSize(width: width, height: settings ? 520 : 600)
            let appearanceName = scheme == .light ? "light" : "dark"
            let targetURL = url.deletingLastPathComponent().appendingPathComponent(
                url.deletingPathExtension().lastPathComponent + "-" + appearanceName + ".png")
            let view = VStack(alignment: .leading, spacing: 0) {
                if settings {
                    SettingsBackBar(title: "Meeting Notes", action: {})
                }
                MeetingListView(model: model, onSelect: { _ in })
            }
                .frame(width: size.width, height: size.height)
                .background(MacSettingsTheme.bgContent)
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: targetURL)
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(window.isKeyWindow)
        }
    }
}
