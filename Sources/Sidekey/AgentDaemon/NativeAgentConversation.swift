import Foundation

/// Only completed answers (text and returned card descriptions/destinations)
/// survive a turn. Raw tool arguments/results, screenshots and reasoning do not.
struct NativeAgentConversation: Codable {
    struct Pair: Codable { let user: String; let assistant: String }
    var id: String
    var route: String
    var updatedAt: Date
    var pairs: [Pair]
    /// Sources this conversation read. Its later requests keep the
    /// after-source restrictions, since its history carries their text.
    /// WHY: .project-docs/decisions/2026-11-26-agent-sources.md (Taint)
    var sourceReads: [String]?
    static let fileName = "native-conversation.json"
    static let maximumCharacters = 12_000

    static func load(directory: URL, resumeID: String?, route: String, now: Date = Date()) -> Self {
        let url = directory.appendingPathComponent(fileName)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 100_000,
           let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Self.self, from: data),
           stored.id == resumeID, stored.route == route, now.timeIntervalSince(stored.updatedAt) >= 0,
           now.timeIntervalSince(stored.updatedAt) < AgentSessionStore.resumeWindow {
            var bounded = stored
            bounded.trim()
            return bounded
        }
        return Self(id: UUID().uuidString, route: route, updatedAt: now, pairs: [])
    }

    mutating func append(user: String, assistant: String, directory: URL, now: Date = Date()) throws {
        pairs.append(Pair(user: user, assistant: assistant)); updatedAt = now
        trim()
        let data = try JSONEncoder().encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// What a turn that ended in an error leaves for the next one. Only the
    /// user's own words and an app-owned line, never tool output.
    static func unfinished(acted: Bool) -> String {
        "That request did not finish: the app showed an error instead of an answer. "
            + (acted ? "Some steps may have taken effect. I will check the current state before acting, and never repeat a send."
                     : "No action was taken.")
    }

    private mutating func trim() {
        // A long selection or answer used to evict even the newest pair,
        // leaving a follow-up with no context. Retain a bounded head and tail
        // of both sides, reserving half the budget for subsequent exchanges.
        // The actual user request follows selected evidence.
        // WHY: .project-docs/decisions/2026-10-22-native-agent.md (Follow-up context)
        let pairLimit = Self.maximumCharacters / 2
        if let latest = pairs.last, latest.user.count + latest.assistant.count > pairLimit {
            let userLimit = min(latest.user.count, pairLimit / 2)
            pairs[pairs.count - 1] = Pair(user: Self.shortened(latest.user, limit: userLimit),
                assistant: Self.shortened(latest.assistant, limit: pairLimit - userLimit))
        }
        while pairs.count > 6 || pairs.reduce(0, { $0 + $1.user.count + $1.assistant.count }) > Self.maximumCharacters {
            pairs.removeFirst()
        }
    }

    private static func shortened(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let marker = "\n[Shortened for recent context]\n"
        let available = limit - marker.count
        let prefixCount = available / 2
        return String(text.prefix(prefixCount)) + marker + String(text.suffix(available - prefixCount))
    }
}

/// In Live, a follow-up such as "try again" needs to know what failed. A turn
/// that read a connected source is left out. Outside Live nothing is saved.
// WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
@MainActor
final class NativeAgentTurnMemo {
    private var conversation: NativeAgentConversation?
    private var directory: URL?
    private var state: () -> (sourced: Bool, acted: Bool) = { (false, false) }
    /// The turn ended normally but its action could not be confirmed.
    var unconfirmed = false

    func begin(_ conversation: NativeAgentConversation, directory: URL, state: @escaping () -> (sourced: Bool, acted: Bool)) {
        self.conversation = conversation
        self.directory = directory
        self.state = state
    }

    /// The conversation to resume, or nil when nothing was saved.
    func save(_ prompt: String, live: AgentLiveTurn?) -> String? {
        guard let live, !Task.isCancelled, var conversation, let directory else { return nil }
        self.conversation = nil
        let (sourced, acted) = state()
        guard !sourced, conversation.sourceReads?.isEmpty != false,
              (try? conversation.append(user: prompt + live.consumed,
                                        assistant: NativeAgentConversation.unfinished(acted: acted), directory: directory)) != nil
        else { return nil }
        return conversation.id
    }
}
