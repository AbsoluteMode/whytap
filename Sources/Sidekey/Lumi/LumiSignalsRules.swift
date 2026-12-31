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

        var key: String? {
            guard children.count >= 2, open.isEmpty, let latestCompletion else { return nil }
            return "checklist/\(id)/\(latestCompletion.timeIntervalSince1970)"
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
    }

    var events: [Event] = []
    var checklists: [Checklist] = []

    var conflicts: [Conflict] {
        let meetings = events.filter { $0.canAlert && $0.end > $0.start }.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        var result: [Conflict] = []
        // Match the original one-overlap-per-slot key in the chat archive.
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
            guard let list = checklists.first(where: { $0.id == id }), list.key == signal.key else {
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
