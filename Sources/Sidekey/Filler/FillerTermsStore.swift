import Foundation

/// Local, on-device storage for Filler word terms. Never leaves
/// the device — the list is a sensitive speech profile (see
/// docs/specs/filler.md). Backed by UserDefaults; synchronous read in
/// the drop hot-path needs no separate cache.
struct FillerTermsStore {
    static let maxTermCount = 100
    static let maxTermLength = 50

    enum Rejection: Equatable { case empty, tooLong, duplicate, tooMany }
    enum AddResult: Equatable { case added, rejected(Rejection) }

    /// Posted after every write so every open editor (island, Toolbox) shows
    /// a term added or removed in another one.
    static let didChangeNotification = Notification.Name("sidekey.filler.didChange")

    private let defaults: UserDefaults
    // legacy key name kept across the Replace→Filler rename so saved lists survive
    private let key = "sidekey.replace.terms"
    /// Terms cut only between pauses ("Завтра, короче, едем"), learned from
    /// the user's own deletions. A list of its own, outside backup and sync:
    /// a Mac or version that does not know it leaves the word in, instead of
    /// cutting it inside sentences too.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    private let betweenPausesKey = "sidekey.filler.betweenPauses.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Every term, for the editors. What Drop cuts where: `everywhere` and
    /// `betweenPauses`.
    func terms() -> [String] { betweenPauses() + everywhere() }

    func everywhere() -> [String] { defaults.stringArray(forKey: key) ?? [] }

    func betweenPauses() -> [String] {
        let whole = everywhere()
        return (defaults.stringArray(forKey: betweenPausesKey) ?? [])
            .filter { term in !whole.contains { $0.caseInsensitiveCompare(term) == .orderedSame } }
    }

    /// The editor's rules for one term against `current`. Pure: callers that
    /// check a batch before adding (application controls) use it too.
    static func validate(_ raw: String, against current: [String]) -> AddResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected(.empty) }
        guard trimmed.count <= maxTermLength else { return .rejected(.tooLong) }
        guard !current.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return .rejected(.duplicate)
        }
        guard current.count < maxTermCount else { return .rejected(.tooMany) }
        return .added
    }

    @discardableResult
    func add(_ raw: String, betweenPauses: Bool = false) -> AddResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = Self.validate(trimmed, against: terms())
        guard result == .added else { return result }
        if betweenPauses { defaults.set(self.betweenPauses() + [trimmed], forKey: betweenPausesKey) }
        else { defaults.set(everywhere() + [trimmed], forKey: key) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        return .added
    }

    func remove(_ term: String) {
        let other = { (saved: String) in saved.caseInsensitiveCompare(term) != .orderedSame }
        let pauses = betweenPauses()
        defaults.set(everywhere().filter(other), forKey: key)
        if !pauses.isEmpty { defaults.set(pauses.filter(other), forKey: betweenPausesKey) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
}
