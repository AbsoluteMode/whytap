import Foundation

/// Checks are independent of interactive Agent turns and never open a model,
/// a microphone, a connector or a permission sheet.
@MainActor
final class LumiSignals {
    typealias Read = @MainActor (DateInterval) async -> LumiSchedule?
    typealias Watch = @MainActor (@escaping @MainActor (Set<String>) -> Void) -> () -> Void

    private let read: Read
    private let watch: Watch
    private let now: () -> Date
    private var changes = LumiSignalChanges()
    private var operation: Task<Void, Never>?
    private var cancelWatch: (() -> Void)?
    private var run: UUID?

    init(read: @escaping Read, watch: @escaping Watch, now: @escaping () -> Date = Date.init) {
        self.read = read
        self.watch = watch
        self.now = now
    }

    deinit {
        operation?.cancel()
        cancelWatch?()
    }

    func start(deliver: @escaping @MainActor (LumiSignal) -> Bool) {
        stop()
        let id = UUID()
        run = id
        cancelWatch = watch { [weak self] visible in
            guard let self, self.run == id else { return }
            self.changes.observed(visible)
            self.schedule(id, delay: true, deliver: deliver)
        }
        schedule(id, delay: false, deliver: deliver)
    }

    func stop() {
        run = nil
        operation?.cancel()
        operation = nil
        cancelWatch?()
        cancelWatch = nil
        changes = LumiSignalChanges()
    }

    private func schedule(_ id: UUID, delay: Bool, deliver: @escaping @MainActor (LumiSignal) -> Bool) {
        operation?.cancel()
        operation = Task { [weak self] in
            if delay {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
            guard !Task.isCancelled, let self, self.run == id else { return }
            let calendar = Calendar.current
            let start = calendar.startOfDay(for: self.now())
            guard let end = calendar.date(byAdding: .day, value: 2, to: start),
                  let fresh = await self.read(DateInterval(start: start, end: end)),
                  !Task.isCancelled, self.run == id else { return }
            // Offer at most one message per check. A busy controller returns
            // false. The next tick retries only if the evidence still holds.
            let candidates = self.changes.update(fresh, through: end, now: self.now(), calendar: calendar)
            if let signal = candidates.first, deliver(signal), self.run == id {
                self.changes.delivered(signal.key)
            }
        }
    }

    /// Only a small set of unambiguous replies bypasses the chat model.
    /// In particular a request to move a meeting must never enter this path.
    func reply(to text: String, about signal: LumiSignal) async -> String? {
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
        let calendar = Calendar.current
        guard let id = run, !Task.isCancelled,
              let day = calendar.dateInterval(of: .day, for: signal.conflictAt ?? now()) else { return nil }
        if day.end <= now() { return "That day has already passed." }
        let fresh = await read(day)
        guard !Task.isCancelled, run == id else { return nil }
        guard let fresh else { return "I couldn’t check that again just now." }
        if let prefix = meetingPrefix {
            let requested = String(words.dropFirst(prefix.count))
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
        return fresh.answer(about: signal, availability: availability, now: now(), calendar: calendar)
    }

    private static let afterMeeting = [
        "when am i free after ", "когда я свободен после ", "а когда я свободен после ",
        "когда я свободна после ", "а когда я свободна после ", "когда свободно после ", "а когда свободно после "
    ]
}
