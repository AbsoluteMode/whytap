import Foundation

/// Only an explicit follow-up to an archived local message reads its
/// original source. No observers, polling, permission prompts or model calls.
@MainActor
final class LumiSignals {
    typealias Read = @MainActor (DateInterval, UUID?) async -> LumiSchedule?
    private let read: Read
    private let now: () -> Date

    init(read: @escaping Read, now: @escaping () -> Date = Date.init) {
        self.read = read
        self.now = now
    }

    struct Query {
        let signal: LumiSignal
        let availability: Bool
        let requestedMeeting: String?
    }

    /// Only a small set of unambiguous replies bypasses the chat model.
    /// In particular a request to move a meeting must never enter this path.
    static func query(to text: String, about signal: LumiSignal) -> Query? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        let availability: Bool
        var meetingPrefix: String?
        switch words {
        case "after", "after that", "and after", "what about after", "what about afterwards",
             "when am i free", "when am i free after that", "when is the next opening", "when s the next opening",
             "а после", "после", "а потом", "когда свободно", "а когда свободно", "когда я свободен", "когда я свободна":
            guard signal.conflictAt != nil else { return nil }
            availability = true
        case "why", "source", "how do you know", "where did you see that", "where did you get that",
             "почему", "откуда", "откуда знаешь", "откуда ты знаешь", "а откуда ты знаешь":
            guard signal.taskID != nil || signal.conflictAt != nil else { return nil }
            availability = false
        default:
            // Asking about availability after a named meeting is still a
            // local calendar follow-up. Never send its name as a fallback.
            guard signal.conflictAt != nil, let prefix = Self.afterMeeting.first(where: words.hasPrefix) else { return nil }
            meetingPrefix = prefix
            availability = true
        }
        return Query(signal: signal, availability: availability,
                     requestedMeeting: meetingPrefix.map { String(words.dropFirst($0.count)) })
    }

    func reply(_ query: Query) async -> String? {
        let signal = query.signal
        let calendar = Calendar.current
        guard !Task.isCancelled,
              let day = calendar.dateInterval(of: .day, for: signal.conflictAt ?? now()) else { return nil }
        if day.end <= now() { return "That day has already passed." }
        let fresh = await read(day, signal.taskID)
        guard !Task.isCancelled else { return nil }
        guard let fresh else { return "I couldn’t check that again just now." }
        if let requested = query.requestedMeeting {
            let stated = ["встречи с ", "встречи ", "the meeting with ", "meeting with ", "the "]
            let name = stated.first(where: requested.hasPrefix).map { String(requested.dropFirst($0.count)) } ?? requested
            guard !name.isEmpty, let overlap = fresh.conflicts.first(where: { $0.key == signal.key }),
                  [overlap.first, overlap.second].contains(where: { event in
                      let title = event.title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
                      return " \(title) ".contains(" \(name) ")
                  }) else {
                return "I couldn’t match that meeting to this overlap."
            }
        }
        return fresh.answer(about: signal, availability: query.availability, now: now(), calendar: calendar)
    }

    private static let afterMeeting = [
        "when am i free after ", "когда я свободен после ", "а когда я свободен после ",
        "когда я свободна после ", "а когда я свободна после ", "когда свободно после ", "а когда свободно после "
    ]
}
