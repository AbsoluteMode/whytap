import Foundation

/// A reference for a reply, not a saved copy of the calendar or task tree.
struct LumiSignal: Codable, Sendable, Equatable {
    let key: String
    let text: String
    let conflictAt: Date?
    let taskID: UUID?

    init(key: String, text: String, conflictAt: Date? = nil, taskID: UUID? = nil) {
        self.key = key
        self.text = text
        self.conflictAt = conflictAt
        self.taskID = taskID
    }
}

struct LumiSchedule: Sendable {
    struct Event: Sendable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        /// All-day and tentative events can rule out a free slot without
        /// warranting an interruption about a double booking.
        var canAlert = true
    }

    struct Checklist: Sendable {
        let id: UUID
        let title: String
        let children: Set<UUID>
        let open: Set<UUID>
        let latestCompletion: Date?

        var signal: LumiSignal? {
            guard children.count >= 2, open.isEmpty, let latestCompletion else { return nil }
            let key = "checklist/\(id)/\(latestCompletion.timeIntervalSince1970)"
            return LumiSignal(key: key, text: "All \(children.count) subtasks for “\(label(title))” are done. The main task is still in progress.",
                              taskID: id)
        }
    }

    struct Conflict {
        let first: Event
        let second: Event
        var start: Date { second.start }
        var end: Date { max(first.end, second.end) }
        var key: String {
            let ids = [first.id, second.id].sorted().joined(separator: "/")
            return "overlap/\(ids)/\(start.timeIntervalSince1970)"
        }

        func signal(now: Date, calendar: Calendar) -> LumiSignal {
            let day = calendar.isDate(start, inSameDayAs: now) ? "today" : "tomorrow"
            let when = time(start, calendar: calendar)
            let text = "“\(label(first.title))” and “\(label(second.title))” overlap \(day) at \(when)."
            return LumiSignal(key: key, text: text, conflictAt: start)
        }
    }

    /// A new calendar or a different visibility setting starts a new baseline.
    var calendars: Set<String> = []
    var events: [Event] = []
    var checklists: [Checklist] = []

    var conflicts: [Conflict] {
        let meetings = events.filter { $0.canAlert && $0.end > $0.start }.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        var result: [Conflict] = []
        // One actionable interruption per time slot, even if a sync presents
        // multiple copies of a meeting or three meetings collide.
        var reported = Set<Date>()
        for (index, first) in meetings.enumerated() {
            for second in meetings.dropFirst(index + 1) {
                if second.start >= first.end { break }
                guard !reported.contains(second.start), first.id != second.id,
                      first.title.caseInsensitiveCompare(second.title) != .orderedSame else { continue }
                result.append(Conflict(first: first, second: second))
                reported.insert(second.start)
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    func answer(about signal: LumiSignal, availability: Bool, now: Date, calendar: Calendar) -> String {
        if let id = signal.taskID {
            guard let list = checklists.first(where: { $0.id == id }), list.signal?.key == signal.key else {
                return "That checklist has changed since I last checked."
            }
            return "I checked Tasks. All \(list.children.count) subtasks are complete and “\(Self.label(list.title))” is still marked In progress."
        }
        guard let conflict = conflicts.first(where: { $0.key == signal.key }),
              let day = calendar.dateInterval(of: .day, for: conflict.start) else {
            return "I can’t verify that overlap on the calendars I can see now."
        }
        guard availability else {
            let start = Self.time(conflict.start, calendar: calendar)
            let end = Self.time(min(conflict.first.end, conflict.second.end), calendar: calendar)
            return "I checked Calendar. The two events overlap from \(start) to \(end)."
        }

        // Recompute the union of occupied intervals. A third meeting may
        // have arrived since the original message, even during the overlap.
        var cursor = max(now, conflict.end)
        let minimum: TimeInterval = 15 * 60
        for event in events.sorted(by: { $0.start < $1.start }) where event.end > cursor && event.start < day.end {
            if event.start.timeIntervalSince(cursor) >= minimum {
                return "On this Mac, I see an opening from \(Self.time(cursor, calendar: calendar)) to \(Self.time(event.start, calendar: calendar))."
            }
            cursor = max(cursor, event.end)
        }
        if day.end.timeIntervalSince(cursor) >= minimum {
            return "On this Mac, I see no other events after \(Self.time(cursor, calendar: calendar)) that day."
        }
        return "I don’t see another 15-minute opening that day."
    }

    private static func label(_ text: String) -> String {
        let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if clean.isEmpty { return "Untitled" }
        return clean.count <= 65 ? clean : String(clean.prefix(64)) + "…"
    }

    private static func time(_ date: Date, calendar: Calendar) -> String {
        String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
}

/// Only keys and task IDs survive between checks. Rejected deliveries keep
/// their place until the next read, never the old message or its evidence.
struct LumiSignalChanges {
    private var coverageEnd: Date?
    private var calendars: Set<String> = []
    private var occupiedSlots = Set<Date>()
    private var knownEvents = Set<String>()
    private var outstanding: [UUID: Set<UUID>] = [:]
    private var deferred = Set<String>()
    private var seenBeforeScan = Set<String>()

    mutating func observed(_ keys: Set<String>) {
        seenBeforeScan.formUnion(keys)
    }

    mutating func update(_ schedule: LumiSchedule, through end: Date, now: Date,
                         calendar: Calendar) -> [LumiSignal] {
        let overlaps = schedule.conflicts
        var candidates: [LumiSignal] = []
        if let coverageEnd, calendars == schedule.calendars {
            for conflict in overlaps where conflict.start < coverageEnd && conflict.start > now.addingTimeInterval(120) {
                // New feeds and batch imports may populate in waves. Require a
                // previously observed commitment. A mirrored event with a new
                // identifier cannot make an existing overlap newly important.
                guard knownEvents.contains(conflict.first.id) || knownEvents.contains(conflict.second.id),
                      !occupiedSlots.contains(conflict.start) || deferred.contains(conflict.key) else { continue }
                candidates.append(conflict.signal(now: now, calendar: calendar))
            }
        }
        for list in schedule.checklists {
            guard let signal = list.signal, !seenBeforeScan.contains(signal.key), let date = list.latestCompletion,
                  (0...1800).contains(now.timeIntervalSince(date)) else { continue }
            let previous = outstanding[list.id] ?? []
            // Deleting or moving the remaining child is not completing it.
            if deferred.contains(signal.key) || (!previous.isEmpty && previous.isSubset(of: list.children)) {
                candidates.append(signal)
            }
        }
        coverageEnd = end
        calendars = schedule.calendars
        occupiedSlots = Set(overlaps.map(\.start))
        knownEvents = Set(schedule.events.map(\.id))
        outstanding = schedule.checklists.reduce(into: [:]) { $0[$1.id] = $1.open }
        deferred = Set(candidates.map(\.key))
        seenBeforeScan.removeAll()
        return candidates
    }

    mutating func delivered(_ key: String) {
        deferred.remove(key)
    }
}
