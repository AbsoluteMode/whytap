import Foundation

// WHY: .project-docs/decisions/2026-12-11-coding-sessions-in-todo.md
/// Reads the session records Claude Desktop keeps for its Code tab. Read-only:
/// Whytap never writes there and never reads the conversation itself.
enum ClaudeDesktopSessions {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("claude-code-sessions", isDirectory: true)
    }

    /// A running turn without any activity for this long is a crashed or
    /// abandoned one; it is left out instead of shown as working forever.
    static let staleWorkingAfter: TimeInterval = 60 * 60
    /// The app writes the turn's summary a few seconds after the turn ends.
    static let summaryGrace: TimeInterval = 45
    static let maxFileBytes = 8 * 1024 * 1024

    static func scan(root: URL = root, since: Date, now: Date = Date(),
                     fileManager: FileManager = .default) -> [CodingSession] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        var result: [CodingSession] = []
        // <account>/<workspace>/local_<uuid>.json
        for account in children(of: root, fileManager) {
            for workspace in children(of: account, fileManager) {
                for file in children(of: workspace, fileManager, keys: keys) {
                    let name = file.lastPathComponent
                    guard name.hasPrefix("local_"), name.hasSuffix(".json"),
                          let values = try? file.resourceValues(forKeys: Set(keys)),
                          values.isRegularFile == true,
                          let modified = values.contentModificationDate, modified >= since,
                          (values.fileSize ?? 0) <= maxFileBytes,
                          let data = try? Data(contentsOf: file),
                          let session = parse(data, now: now) else { continue }
                    result.append(session)
                }
            }
        }
        return result
    }

    private static func children(of url: URL, _ fileManager: FileManager,
                                 keys: [URLResourceKey] = [.isDirectoryKey]) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                              options: [.skipsHiddenFiles])) ?? []
    }

    /// One record. Nil for anything that is not a session the user started
    /// and still has open: archived, started by another session, a scheduled
    /// run, or a turn that stopped reporting.
    static func parse(_ data: Data, now: Date = Date()) -> CodingSession? {
        guard let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessionID = record["sessionId"] as? String,
              sessionID.range(of: "^local_[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
                              options: .regularExpression) != nil,
              record["isArchived"] as? Bool != true,
              // Started by another session (an orchestrator, a side task) or on a schedule.
              isAbsent(record["spawnedFrom"]), isAbsent(record["scheduledTaskId"]),
              let title = CodingSession.trimmed(record["title"] as? String, limit: 120),
              let activity = date(record["lastActivityAt"]) else { return nil }

        let edge = date(record["lastTurnEdgeAt"]) ?? activity
        let lastAssistant = record["lastAssistantUuid"] as? String
        let summary = record["postTurnSummary"] as? [String: Any]
        let summaryIsCurrent = summary != nil
            && (lastAssistant == nil || record["postTurnSummaryFor"] as? String == lastAssistant)

        var state: CodingSessionState
        var detail: String?
        if !isAbsent(record["turnOpenAt"]) {
            guard now.timeIntervalSince(activity) <= staleWorkingAfter else { return nil }
            state = .working
        } else if !summaryIsCurrent, now.timeIntervalSince(edge) <= summaryGrace {
            // The turn just ended; its outcome is not written yet.
            state = .working
        } else {
            state = .done
            if summaryIsCurrent, let summary {
                let statusDetail = CodingSession.trimmed(summary["status_detail"] as? String, limit: 200)
                switch summary["status_category"] as? String {
                case "blocked":
                    state = .needsYou
                    detail = CodingSession.trimmed(summary["needs_action"] as? String, limit: 200) ?? statusDetail
                case "review_ready":
                    state = .review
                    detail = statusDetail
                default:
                    detail = statusDetail
                }
            }
            // The question the session ended its turn with, if it is still open.
            if let box = record["answerBox"] as? [String: Any],
               lastAssistant == nil || box["afterUuid"] as? String == lastAssistant,
               let ask = CodingSession.trimmed(box["ask"] as? String, limit: 200) {
                state = .needsYou
                detail = ask
            }
        }

        let focused = date(record["lastFocusedAt"])
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [URLQueryItem(name: "session", value: sessionID)]
        return CodingSession(
            tool: .claudeCode, nativeID: sessionID, title: title,
            folder: CodingSession.folderName(record["originCwd"] as? String ?? record["cwd"] as? String),
            state: state, detail: detail, link: components.url,
            turnMark: lastAssistant ?? String(Int(edge.timeIntervalSince1970 * 1000)),
            updatedAt: max(activity, edge),
            seen: focused.map { $0 >= edge } ?? false,
            focusedAt: focused)
    }

    private static func isAbsent(_ value: Any?) -> Bool { value == nil || value is NSNull }

    /// Milliseconds since 1970, as the app writes its times.
    private static func date(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber, !(value is Bool) else { return nil }
        let milliseconds = number.doubleValue
        guard milliseconds.isFinite, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }
}
