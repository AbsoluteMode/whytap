import Foundation
import WhytapCaseKit

@MainActor
enum AgentDayView {
    struct Snapshot {
        let event: PlannerEvent
        let revision: String
    }

    static func interval(_ args: AgentFields, calendar: Calendar = .current, now: Date = Date()) throws -> DateInterval {
        var day = now
        if args["date"] != nil {
            let raw = try args.string("date", max: 10)
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = calendar.timeZone
            parser.dateFormat = "yyyy-MM-dd"
            parser.isLenient = false
            guard let parsed = parser.date(from: raw), parser.string(from: parsed) == raw else { throw AgentWorkError.invalid }
            day = parsed
        }
        guard let interval = calendar.dateInterval(of: .day, for: day) else { throw AgentWorkError.invalid }
        return interval
    }

    static func read(_ turn: AgentWorkTurn, _ args: AgentFields) async throws -> AgentWorkResult {
        try args.check(["date", "id"])
        let range = try interval(args)
        let selected = try args["id"].map { _ in try args.string("id", max: 1024) }
        let remote = try await CalendarConnections.shared.agentEvents(in: range)
        try turn.validate()
        return try agenda(turn, range: range, selected: selected, remote: remote.events, partial: remote.partial, store: .shared)
    }

    static func agenda(_ turn: AgentWorkTurn, range: DateInterval, selected: String?, remote: [CalendarFeedEvent],
                       partial: Bool, store: PlannerStore) throws -> AgentWorkResult {
        store.refreshFromDisk()
        let local = store.archive.events.map { CalendarFeedEvent(id: $0.id.uuidString, feedID: "local", event: $0) }
        let items = CalendarEventMerger.merge(local + remote).filter {
            $0.event.occurs(on: range.start) && (selected == nil || $0.id == selected)
        }.sorted { $0.event.start < $1.event.start }
        if selected != nil && items.count != 1 { throw AgentWorkError.expired }
        let rows = items.prefix(40).map { row -> AppControlValue in
            let event = row.event
            var fields = describe(event, id: row.id, details: selected != nil)
            if row.feedID == "local", store.canWrite {
                let snapshot = remember(event, turn: turn)
                fields["revision"] = .string(snapshot.revision)
            }
            fields["editable"] = .bool(fields["revision"] != nil)
            return .object(fields)
        }
        return .init(data: ["events": .array(rows), "more": .bool(items.count > rows.count),
                            "partial": .bool(partial || !store.canWrite), "timeZone": .string(TimeZone.current.identifier)])
    }

    private static func describe(_ event: PlannerEvent, id: String, details: Bool) -> AgentFields {
        let clock = ISO8601DateFormatter()
        clock.timeZone = .current
        var result: AgentFields = ["id": .string(id), "title": .string(String(event.title.prefix(500))),
                                   "start": .string(clock.string(from: event.start)), "end": .string(clock.string(from: event.end)),
                                   "allDay": .bool(event.allDay)]
        if details {
            result["location"] = .string(String(event.location.prefix(1000)))
            result["notes"] = .string(String(CalendarEventText.plain(event.notes).prefix(5000)))
        }
        return result
    }

    private static func remember(_ event: PlannerEvent, turn: AgentWorkTurn) -> Snapshot {
        if let previous = turn.store.events[event.id], previous.event == event { return previous }
        if turn.store.events.count >= 120, let key = turn.store.events.keys.first { turn.store.events.removeValue(forKey: key) }
        let snapshot = Snapshot(event: event, revision: String(UUID().uuidString.prefix(12)))
        turn.store.events[event.id] = snapshot
        return snapshot
    }

    static func save(_ turn: AgentWorkTurn, _ args: AgentFields, store: PlannerStore) throws -> AgentWorkResult {
        guard CalendarAvailability.isOpen else { throw AgentWorkError.unavailable }
        try args.check(["id", "revision", "title", "start", "end", "location", "notes", "allDay"])
        let expected: PlannerEvent?
        let clock = ISO8601DateFormatter()
        func time(_ key: String) throws -> Date {
            guard let date = clock.date(from: try args.string(key, max: 48)) else { throw AgentWorkError.invalid }
            return date
        }
        var event: PlannerEvent
        if args["id"] != nil {
            guard let id = UUID(uuidString: try args.string("id")), let snapshot = turn.store.events[id],
                  args["revision"] == .string(snapshot.revision) else { throw AgentWorkError.stale }
            expected = snapshot.event
            event = snapshot.event
        } else {
            guard args["revision"] == nil else { throw AgentWorkError.invalid }
            expected = nil
            event = PlannerEvent(title: try args.string("title", max: 2000), start: try time("start"), end: try time("end"))
        }
        if args["title"] != nil { event.title = try args.string("title", max: 2000).trimmingCharacters(in: .whitespacesAndNewlines) }
        if args["start"] != nil { event.start = try time("start") }
        if args["end"] != nil { event.end = try time("end") }
        if let value = args["allDay"] {
            guard let flag = value.bool else { throw AgentWorkError.invalid }
            event.allDay = flag
        }
        if let value = args["notes"] {
            guard let text = value.string else { throw AgentWorkError.invalid }
            event.notes = text
        }
        if let value = args["location"] {
            guard let text = value.string else { throw AgentWorkError.invalid }
            event.location = text
        }
        if let reason = PlannerStore.validationMessage(for: event) { throw AgentWorkError.issue("invalid_event", reason) }
        try turn.validate()
        try store.saveAgentEvent(event, replacing: expected)
        var data = describe(event, id: event.id.uuidString, details: false)
        data["revision"] = .string(remember(event, turn: turn).revision)
        data["scope"] = .string("Local Whytap calendar only. No invitations sent.")
        data["changed"] = .bool(event != expected)
        turn.store.references["event"] = event.id.uuidString
        turn.store.current = event.id.uuidString
        return .init(data: data, performed: event != expected)
    }
}
