import SwiftUI
import os.log

// MARK: - Row / section view models

/// A single meeting row as the SwiftUI list renders it. Decoupled from
/// `MeetingMetaWithLocalState` so the view layer stays trivial and testable.
struct MeetingListRowItem: Identifiable, Equatable {
    let id: UUID
    let title: String
    /// Start time in the overview, or the appropriate time/date in History.
    let dateLabel: String
    let progressStatus: MeetingProgressStatus
    var durationLabel: String?
    var isNoSpeech = false
}

/// One local calendar day among the newest five recordings.
struct RecentMeetingDay: Identifiable, Equatable {
    let id: Date
    let month: String
    let day: String
    let year: String?
    let rows: [MeetingListRowItem]
}

/// A date-bucketed section: an uppercase header + its meeting rows.
struct MeetingListSectionItem: Identifiable, Equatable {
    let id: String
    let header: String
    let rows: [MeetingListRowItem]
}

// MARK: - Model

/// Loads meetings from the injected source, buckets them via
/// `MeetingsDateGrouping`, and publishes the result for `MeetingListView`.
/// Replaces the old `NSTableView` data plumbing — same source protocol,
/// native SwiftUI rendering.
@MainActor
final class MeetingListModel: ObservableObject {
    enum Page: Equatable { case overview, history }
    enum LoadState: Equatable { case loading, loaded, failed }

    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "list")

    @Published private(set) var sections: [MeetingListSectionItem] = []
    static let overviewLimit = 5
    @Published private(set) var recentDays: [RecentMeetingDay] = []
    var recentRows: [MeetingListRowItem] { recentDays.flatMap(\.rows) }
    @Published private(set) var page: Page = .overview
    @Published private(set) var loadState: LoadState = .loading
    @Published private(set) var focusRequest: UInt64 = 0
    @Published var selectedId: UUID?

    /// Flat newest-first list, exposed for callers that need the raw metas
    /// (e.g. resolving a title by id). Mirrors the old controller's `meetings`.
    private(set) var meetings: [MeetingMetaWithLocalState] = []

    private let source: MeetingsSidebarSource
    private let nowProvider: () -> Date
    private var loadTask: Task<Void, Error>?

    /// Start time for rows with a separate day heading.
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    /// "Jun 3" for older buckets, where time-only would drop the day.
    private let dayMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    init(
        source: MeetingsSidebarSource,
        nowProvider: @escaping () -> Date = { Date() }
    ) {
        self.source = source
        self.nowProvider = nowProvider
    }

    var newestMeetingId: UUID? {
        meetings.max { $0.startedAt < $1.startedAt }?.id
    }

    func refresh() {
        loadTask?.cancel()
        loadState = .loading
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fetched = try await self.source.loadList()
                if Task.isCancelled { return }
                self.apply(fetched)
                self.loadState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                os_log(
                    "meeting list load failed",
                    log: Self.log, type: .error
                )
                // Keep the last readable list on a transient failure.
                self.loadState = .failed
            }
        }
    }

    /// Test seam — await the in-flight load without sleeping.
    func awaitLoad() async throws {
        if let task = loadTask { _ = try await task.value }
    }

    func select(_ id: UUID?) {
        selectedId = id
    }

    func showOverview() { page = .overview }
    func showHistory() { page = .history }
    func restoreFocus() { focusRequest &+= 1 }

    private func apply(_ fetched: [MeetingMetaWithLocalState]) {
        meetings = fetched.sorted {
            if $0.startedAt == $1.startedAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.startedAt > $1.startedAt
        }
        let now = nowProvider()
        // WHY: docs/DESIGN.md — the overview is a bounded entry point; History
        // retains the complete list and the existing date groups.
        let calendar = Calendar.current
        let days = Dictionary(grouping: meetings.prefix(Self.overviewLimit)) {
            calendar.startOfDay(for: $0.startedAt)
        }
        recentDays = days.sorted { $0.key > $1.key }.map { date, entries in
            RecentMeetingDay(
                id: date,
                month: date.formatted(.dateTime.month(.abbreviated)),
                day: date.formatted(.dateTime.day()),
                year: calendar.isDate(date, equalTo: now, toGranularity: .year)
                    ? nil : date.formatted(.dateTime.year()),
                rows: entries.map { meta in
                    MeetingListRowItem(
                        id: meta.id,
                        title: (meta.title?.isEmpty == false) ? meta.title! : "Untitled",
                        dateLabel: timeFormatter.string(from: meta.startedAt),
                        progressStatus: meta.progressStatus,
                        durationLabel: Self.durationLabel(seconds: meta.durationSeconds),
                        isNoSpeech: meta.isNoSpeech
                    )
                }
            )
        }
        // Diagnostic: proves the refresh actually reached the @Published
        // mutation (vs. a cancelled/abandoned load Task). Pairs with the
        // store's "store list returned (count:)" line so a future
        // "notes didn't appear" report can be traced end-to-end.
        os_log(
            "meeting list applied (count: %{public}d)",
            log: Self.log, type: .info,
            fetched.count
        )
        let grouped = MeetingsDateGrouping.groupAndSort(meetings, now: now)
        sections = grouped.map { section in
            let header = MeetingsDateGrouping.headerLabel(for: section.bucket)
            let rows = section.meetings.map { meta -> MeetingListRowItem in
                let title = (meta.title?.isEmpty == false) ? meta.title! : "Untitled"
                return MeetingListRowItem(
                    id: meta.id,
                    title: title,
                    dateLabel: label(for: meta.startedAt, bucket: section.bucket),
                    progressStatus: meta.progressStatus
                )
            }
            return MeetingListSectionItem(id: header, header: header, rows: rows)
        }
    }

    static func durationLabel(seconds: Int) -> String? {
        guard seconds > 0 else { return nil }
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(seconds).formatted(
            .units(allowed: units, width: .abbreviated, fractionalPart: .hide(rounded: .down))
        )
    }

    private func label(for date: Date, bucket: MeetingsDateBucket) -> String {
        switch bucket {
        case .today, .yesterday:
            return timeFormatter.string(from: date)
        case .thisWeek, .month:
            return dayMonthFormatter.string(from: date)
        }
    }
}


// MARK: - Overview and history

/// One shared source and selection for the overview and the full archive.
@MainActor
struct MeetingListView: View {
    @ObservedObject var model: MeetingListModel
    let onSelect: (UUID) -> Void
    var onDelete: ((UUID) -> Void)? = nil

    private enum Focus: Hashable { case navigation, meeting(UUID) }
    @FocusState private var focus: Focus?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
                .padding(.horizontal, 24)
                .padding(.top, model.page == .overview ? SettingsBackButton.titleSpacing : SettingsBackButton.topInset)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.loadState == .failed {
                        loadFailure
                    }
                    if model.meetings.isEmpty {
                        emptyState
                    } else if model.page == .overview {
                        recentMeetings
                    } else {
                        history
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.focusRequest) { _, _ in
            if let id = model.selectedId,
               model.page == .history || model.recentRows.contains(where: { $0.id == id }) {
                focus = .meeting(id)
            } else {
                focus = .navigation
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SettingsBackButton.titleSpacing) {
            if model.page == .history {
                SettingsBackButton(title: "Meetings") {
                    model.showOverview()
                    focus = .navigation
                }
                .focused($focus, equals: .navigation)
                .accessibilityIdentifier("meetings.history.back")
            }
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.page == .overview ? "Recent meetings" : "History")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    if model.page == .history {
                        Text("All meeting notes")
                            .font(.system(size: 12))
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                Spacer(minLength: 0)
                if model.page == .overview {
                    Button {
                        model.showHistory()
                        focus = .navigation
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(MacSettingsTheme.text)
                    }
                    .buttonStyle(MacButtonInteractionStyle(background: MacSettingsTheme.segBg,
                                                           focused: focus == .navigation, cornerRadius: 8))
                    .focused($focus, equals: .navigation)
                    .accessibilityIdentifier("meetings.overview.history")
                }
            }
        }
    }

    private var recentMeetings: some View {
        // A shared width keeps the titles aligned even with a localized AM/PM suffix.
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let timeWidth = model.recentRows.reduce(CGFloat(43)) { width, row in
            max(width, ceil((row.dateLabel as NSString).size(withAttributes: [.font: font]).width))
        }
        return VStack(spacing: 16) {
            ForEach(model.recentDays) { day in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 1) {
                        Text(day.month.uppercased(with: .current))
                            .font(.system(size: 11.5, weight: .semibold))
                            .tracking(0.7)
                            .foregroundStyle(MacSettingsTheme.text2)
                        Text(day.day)
                            .font(.system(size: 26, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(MacSettingsTheme.text)
                        if let year = day.year {
                            Text(year).font(.system(size: 11)).foregroundStyle(MacSettingsTheme.text2)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minWidth: 34, minHeight: 60)
                    .frame(width: 56, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(day.id.formatted(date: .long, time: .omitted))
                    .accessibilityAddTraits(.isHeader)
                    rows(day.rows, timeWidth: timeWidth)
                }
            }
        }
    }

    private var history: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(model.sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(section.header)
                    rows(section.rows)
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(MacSettingsTheme.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ items: [MeetingListRowItem], timeWidth: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { row in
                MeetingListRow(
                    item: row,
                    timeWidth: timeWidth,
                    isFocused: focus == .meeting(row.id),
                    isSelected: row.id == model.selectedId,
                    onTap: { onSelect(row.id) }
                )
                .focused($focus, equals: .meeting(row.id))
                .contextMenu {
                    if let onDelete, row.progressStatus.canBeDeleted {
                        Button("Delete…", role: .destructive) { onDelete(row.id) }
                    }
                }
                if row.id != items.last?.id {
                    Rectangle()
                        .fill(MacSettingsTheme.sep)
                        .frame(height: timeWidth == nil ? 1 : 0.5)
                        .padding(.leading, timeWidth.map { $0 + 32 } ?? 40)
                        .padding(.trailing, timeWidth == nil ? 0 : 16)
                        .accessibilityHidden(true)
                }
            }
        }
        .background(MacSettingsTheme.bgCard,
            in: RoundedRectangle(cornerRadius: timeWidth == nil ? 10 : 14, style: .continuous))
    }

    private var loadFailure: some View {
        HStack(spacing: 12) {
            Label("Meetings couldn’t be loaded.", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(MacSettingsTheme.text)
            Spacer(minLength: 0)
            MacButton(title: "Retry") { model.refresh() }
        }
        .accessibilityElement(children: .contain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if model.loadState == .loading {
                ProgressView()
                    .controlSize(.small)
                Text("Loading meetings…")
            } else if model.loadState == .loaded {
                Image(systemName: "note.text")
                    .font(.system(size: 24))
                    .accessibilityHidden(true)
                Text("No meetings yet")
                    .font(.system(size: 13, weight: .medium))
                Text("Your notes will appear here after your first recording.")
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(MacSettingsTheme.text2)
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

private struct MeetingListRow: View {
    let item: MeetingListRowItem
    let timeWidth: CGFloat?
    let isFocused: Bool
    let isSelected: Bool
    let onTap: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    private var isRecent: Bool { timeWidth != nil }
    private var secondaryText: Color {
        isSelected || hovering ? MacSettingsTheme.text : MacSettingsTheme.text2
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: isRecent ? 14 : 11) {
                if let timeWidth {
                    Text(item.dateLabel)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(secondaryText)
                        .fixedSize()
                        .frame(width: timeWidth, alignment: .leading)
                } else {
                    Image(systemName: "note.text")
                        .font(.system(size: 13))
                        .foregroundStyle(secondaryText)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if item.isNoSpeech {
                            Image(systemName: "mic.slash")
                                .font(.system(size: 13))
                                .foregroundStyle(secondaryText)
                                .accessibilityHidden(true)
                        }
                        Text(item.title)
                            .font(.system(size: isRecent ? 14 : 13, weight: item.isNoSpeech ? .regular : .medium))
                            .foregroundStyle(item.isNoSpeech ? secondaryText : MacSettingsTheme.text)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if item.progressStatus != .ready {
                        Text(item.progressStatus.displayLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(item.progressStatus == .failed && !isSelected && !hovering
                                ? MacSettingsTheme.red : secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let detail = isRecent ? item.durationLabel : item.dateLabel {
                    Text(detail)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(secondaryText)
                        .fixedSize()
                }
                if isRecent {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, isRecent ? 18 : 14)
            .padding(.vertical, isRecent ? 10 : 13)
            .frame(maxWidth: .infinity, minHeight: isRecent ? 60 : 54, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(
            background: isSelected ? MacSettingsTheme.selection : .clear,
            focused: isFocused,
            cornerRadius: 7
        ))
        .onHover { hovering = isEnabled && $0 }
        .opacity(isEnabled ? 1 : 0.45)
        .help(item.title)
        .accessibilityIdentifier("meetings.row.\(item.id.uuidString)")
    }
}
