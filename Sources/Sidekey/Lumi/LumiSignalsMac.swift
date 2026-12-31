import EventKit
import Foundation

extension LumiSignals {
    convenience init() {
        let reader = LumiEventReader()
        self.init(read: { interval, taskID in
            guard !Task.isCancelled else { return nil }
            let planner = PlannerStore.shared
            guard planner.canWrite else { return nil }
            if let taskID {
                let tasks = planner.archive.tasks
                guard let task = tasks.first(where: { $0.id == taskID }),
                      task.parentID == nil, !task.completed,
                      TodoCompactStatus.classify(task.status) == .work else { return LumiSchedule() }
                let children = tasks.filter { $0.parentID == taskID }
                return LumiSchedule(checklists: [.init(id: task.id, title: task.title,
                    children: Set(children.map(\.id)), open: Set(children.filter { !$0.completed }.map(\.id)),
                    latestCompletion: children.compactMap(\.completedAt).max())])
            }
            let access = LumiCalendarAccess()
            guard access.local else { return nil }
            var result = LumiSchedule()
            if access.apple {
                guard let apple = await reader.read(interval, excluding: access.hidden),
                      !Task.isCancelled, access == LumiCalendarAccess() else { return nil }
                result = apple
            }
            for event in planner.archive.events where event.start < interval.end && event.end > interval.start {
                result.events.append(.init(id: event.id.uuidString, title: event.title,
                                           start: event.start, end: event.end, canAlert: !event.allDay))
            }
            return result
        })
    }
}

/// Recheck the selected calendars and live authorization on both sides of
/// EventKit I/O. Direct-account connections are never refreshed here.
private struct LumiCalendarAccess: Equatable {
    let apple: Bool
    let local: Bool
    let hidden: Set<String>

    @MainActor init() {
        let connections = CalendarConnections.shared
        hidden = connections.hiddenFeeds
        apple = CalendarAvailability.isOpen && connections.appleEnabled
            && AppleCalendarAccess.canRead(AppleCalendarAccess.eventKit.status())
        local = CalendarAvailability.isOpen
    }
}

/// EventKit's synchronous enumeration stays off the main actor. Keep the
/// hover calendar's visible interval and cached events untouched. Only query
/// ticked calendars and never ask for access, notes, URLs or contact names.
private actor LumiEventReader {
    private var store: EKEventStore?

    func read(_ interval: DateInterval, excluding hidden: Set<String>) -> LumiSchedule? {
        guard !Task.isCancelled, AppleCalendarAccess.canRead(EKEventStore.authorizationStatus(for: .event)) else { return nil }
        let store = self.store ?? EKEventStore()
        self.store = store
        let calendars = store.calendars(for: .event).filter { !hidden.contains("apple:" + $0.calendarIdentifier) }
        var result = LumiSchedule()
        // An empty list would ask EventKit for every calendar.
        guard !calendars.isEmpty, !Task.isCancelled else { return result }
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
        for event in store.events(matching: predicate) {
            guard !Task.isCancelled else { return nil }
            guard event.status != .canceled, event.availability != .free,
                  let start = event.startDate as Date?, let end = event.endDate as Date?, end > start,
                  let uid = (event.calendarItemExternalIdentifier as String?) ?? (event.calendarItemIdentifier as String?),
                  !uid.isEmpty else { continue }
            let me = event.attendees?.first(where: \.isCurrentUser)
            guard me?.participantStatus != .declined else { continue }
            let confirmed = me?.participantStatus == .accepted || event.organizer?.isCurrentUser == true
                || (me == nil && event.organizer == nil)
            let canAlert = confirmed && !event.isAllDay && event.status != .tentative && event.availability != .tentative
            result.events.append(.init(id: MCPHash.sha256(uid), title: event.title ?? "Untitled event",
                                       start: start, end: end, canAlert: canAlert))
        }
        return result
    }
}
