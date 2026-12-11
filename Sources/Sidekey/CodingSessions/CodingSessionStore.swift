import AppKit
import Foundation

// WHY: .project-docs/decisions/2026-12-11-coding-sessions-in-todo.md
/// The user's own coding sessions as rows above To-do: what works, what
/// finished and what waits for them. Off until switched on in Settings.
/// Nothing is stored except which finished turns the user dismissed here.
@MainActor
final class CodingSessionStore: ObservableObject {
    static let enabledKey = "codingSessions.enabled"
    static let dismissedKey = "codingSessions.dismissed"
    /// Sessions without activity for this long leave the list.
    static let window: TimeInterval = 24 * 60 * 60
    static let interval: TimeInterval = 5
    /// A session first seen already finished is announced only if it just ended.
    static let freshFinish: TimeInterval = 120

    static let shared = CodingSessionStore(
        defaults: .standard,
        scan: { since in
            ClaudeDesktopSessions.scan(since: since) + CodexSessions.scan(since: since)
        },
        notify: { await LocalNotificationHub.shared.receive($0) },
        frontmostBundleID: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        open: { NSWorkspace.shared.open($0) })

    /// What the list shows, most urgent first.
    @Published private(set) var sessions: [CodingSession] = []
    @Published private(set) var enabled: Bool

    private let defaults: UserDefaults
    private let scan: @Sendable (Date) async -> [CodingSession]
    private let notify: (LocalNotificationEvent) async -> Void
    private let frontmostBundleID: () -> String?
    private let open: (URL) -> Void
    private let now: () -> Date
    /// Session ID -> the turn and state seen on the previous pass.
    private var known: [String: String]?
    private var dismissed: [String: String]
    private var loop: Task<Void, Never>?

    init(defaults: UserDefaults,
         scan: @escaping @Sendable (Date) async -> [CodingSession],
         notify: @escaping (LocalNotificationEvent) async -> Void,
         frontmostBundleID: @escaping () -> String?,
         open: @escaping (URL) -> Void,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.scan = scan
        self.notify = notify
        self.frontmostBundleID = frontmostBundleID
        self.open = open
        self.now = now
        enabled = defaults.bool(forKey: Self.enabledKey)
        dismissed = defaults.dictionary(forKey: Self.dismissedKey) as? [String: String] ?? [:]
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        if value { start() } else { stop() }
    }

    /// Begins watching if the user switched it on. Safe to call again.
    func start() {
        guard enabled, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(Self.interval * 1_000_000_000))
            }
        }
    }

    private func stop() {
        loop?.cancel(); loop = nil
        known = nil
        sessions = []
    }

    /// One pass: read both tools, announce turns that ended since the last
    /// pass, and rebuild the list. The first pass announces nothing.
    func refresh() async {
        guard enabled else { return }
        let moment = now()
        let scan = self.scan
        let found = await Task.detached(priority: .utility) {
            await scan(moment.addingTimeInterval(-Self.window))
        }.value
        guard enabled, !Task.isCancelled else { return }

        var next: [String: String] = [:]
        for session in found { next[session.id] = session.turnMark + "|" + session.state.rawValue }
        if let known {
            let watched = watchedSession(in: found)
            for session in found where session.state != .working && !session.seen {
                let previous = known[session.id]
                guard previous != next[session.id],
                      previous != nil || moment.timeIntervalSince(session.updatedAt) <= Self.freshFinish,
                      dismissed[session.id] != session.turnMark,
                      session.id != watched else { continue }
                await notify(Self.notification(for: session, at: moment))
            }
        }
        known = next

        let live = Set(found.map(\.id))
        let stale = dismissed.keys.filter { !live.contains($0) }
        if !stale.isEmpty {
            stale.forEach { dismissed[$0] = nil }
            defaults.set(dismissed, forKey: Self.dismissedKey)
        }
        sessions = found.filter(isListed).sorted {
            $0.state.rank != $1.state.rank ? $0.state.rank < $1.state.rank : $0.updatedAt > $1.updatedAt
        }
    }

    /// The session the user has in front right now: its tool's app is
    /// frontmost and it is the one focused last there. Other sessions of the
    /// same app still announce themselves.
    private func watchedSession(in found: [CodingSession]) -> String? {
        guard let front = frontmostBundleID() else { return nil }
        return found.filter { $0.tool.bundleID == front && $0.focusedAt != nil }
            .max { $0.focusedAt! < $1.focusedAt! }?.id
    }

    /// Running work, open questions, and finished turns the user has not
    /// looked at yet, in the tool or here.
    private func isListed(_ session: CodingSession) -> Bool {
        if session.state == .working { return true }
        if dismissed[session.id] == session.turnMark { return false }
        return session.state == .needsYou || !session.seen
    }

    /// A click on a row: go to that session. A finished turn leaves the list,
    /// an open question stays until it is answered there.
    func activate(_ session: CodingSession) {
        if let link = session.link { open(link) }
        if session.state == .review || session.state == .done { dismiss(session) }
    }

    func dismiss(_ session: CodingSession) {
        guard session.state != .working else { return }
        dismissed[session.id] = session.turnMark
        defaults.set(dismissed, forKey: Self.dismissedKey)
        sessions.removeAll { $0.id == session.id }
    }

    static func notification(for session: CodingSession, at moment: Date) -> LocalNotificationEvent {
        LocalNotificationEvent(
            id: "coding-session:\(session.id):\(session.turnMark):\(session.state.rawValue)",
            source: "builtin.sessions", sourceName: session.tool.name,
            title: session.title,
            body: [session.state.label, session.detail].compactMap { $0 }.joined(separator: " · "),
            link: session.link, timestamp: moment,
            customDuration: session.state == .needsYou ? 12 : 8,
            customTint: session.state == .needsYou ? "#E8912D" : "#373A42",
            customLogo: session.tool.logo)
    }
}
