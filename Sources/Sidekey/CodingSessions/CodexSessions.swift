import Foundation
import SQLite3

// WHY: .project-docs/decisions/2026-12-11-coding-sessions-in-todo.md
/// Reads Codex's own thread index and the end of a thread's event file.
/// Read-only: Whytap never writes there and keeps none of it on disk.
enum CodexSessions {
    static var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    static let staleWorkingAfter: TimeInterval = 60 * 60
    static let tailBytes = 512 * 1024
    /// Threads started by a program, not typed by the user.
    static let programmaticOriginators: Set<String> = [
        "codex_exec", "Claude Code", "claude_codex_link", "queue_start_probe",
    ]

    struct Row: Equatable {
        var id: String
        var title: String?
        var cwd: String?
        var rolloutPath: String
        var updatedAt: Date
        var unread: Bool
    }

    enum TurnEnd: Equatable {
        case started(turn: String)
        case completed(turn: String, message: String?)
        case aborted(turn: String)
    }

    static func scan(home: URL = home, since: Date, now: Date = Date(),
                     fileManager: FileManager = .default) -> [CodingSession] {
        guard let database = stateDatabase(in: home, fileManager) else { return [] }
        let sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true).standardizedFileURL.path + "/"
        return rows(database: database, since: since).compactMap { row in
            let file = URL(fileURLWithPath: row.rolloutPath).standardizedFileURL
            // Only Codex's own event files; the index is data, not a path to trust.
            guard file.path.hasPrefix(sessionsRoot),
                  let end = lastTurnEvent(in: tail(of: file)) else { return nil }
            return session(row: row, end: end, fileModified: modified(file) ?? row.updatedAt, now: now)
        }
    }

    static func session(row: Row, end: TurnEnd, fileModified: Date, now: Date) -> CodingSession? {
        guard row.id.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$", options: .regularExpression) != nil,
              let title = CodingSession.trimmed(row.title, limit: 120) else { return nil }
        let state: CodingSessionState
        var detail: String?
        let turn: String
        switch end {
        case .started(let id):
            guard now.timeIntervalSince(fileModified) <= staleWorkingAfter else { return nil }
            state = .working; turn = id
        case .completed(let id, let message):
            // Codex records no "asks the user" mark: a finished turn is a result to look at.
            state = .review; turn = id
            detail = CodingSession.trimmed(message.map(plain), limit: 200)
        case .aborted(let id):
            state = .done; turn = id; detail = "Stopped"
        }
        return CodingSession(tool: .codex, nativeID: row.id, title: title,
                            folder: CodingSession.folderName(row.cwd), state: state, detail: detail,
                            link: URL(string: "codex://threads/" + row.id), turnMark: turn,
                            updatedAt: max(row.updatedAt, fileModified),
                            seen: state == .working ? false : !row.unread)
    }

    /// Markdown emphasis reads as noise in one status line.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }

    /// The newest `state_<n>.sqlite`; the number grows with Codex's schema.
    static func stateDatabase(in home: URL, _ fileManager: FileManager = .default) -> URL? {
        let files = (try? fileManager.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> (Int, URL)? in
            let name = url.lastPathComponent
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst(6).dropLast(7)) else { return nil }
            return (version, url)
        }.max { $0.0 < $1.0 }?.1
    }

    /// Top-level threads the user started: not subagents, not `codex exec`,
    /// not automations, not threads another tool opened. An index with other
    /// columns (an older or newer Codex) yields nothing rather than a guess.
    static func rows(database: URL, since: Date) -> [Row] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else { sqlite3_close(handle); return [] }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 250)
        let sql = """
            SELECT t.id, COALESCE(NULLIF(t.name, ''), t.title), t.cwd, t.rollout_path, t.updated_at_ms,
                   r.first_unread_turn, t.originator
            FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id = t.id
            WHERE t.archived = 0 AND t.updated_at_ms >= ?1
              AND t.source IN ('vscode', 'cli') AND t.thread_source = 'user'
              AND t.attached_thread_parent_id IS NULL AND t.agent_path IS NULL
            ORDER BY t.updated_at_ms DESC LIMIT 200
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970 * 1000))
        var result: [Row] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = text(statement, 0), let path = text(statement, 3) else { continue }
            if let originator = text(statement, 6), programmaticOriginators.contains(originator) { continue }
            result.append(Row(id: id, title: text(statement, 1), cwd: text(statement, 2), rolloutPath: path,
                              updatedAt: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 4)) / 1000),
                              unread: sqlite3_column_type(statement, 5) != SQLITE_NULL))
        }
        return result
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private static func modified(_ file: URL) -> Date? {
        try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func tail(of file: URL, bytes: Int = tailBytes) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return (try? handle.readToEnd()) ?? Data()
    }

    /// The last turn boundary in the end of an event file.
    static func lastTurnEvent(in data: Data) -> TurnEnd? {
        for line in data.split(separator: 10).reversed() {
            // Cheap pre-check: most lines are model output, not turn events.
            guard line.count <= 262_144,
                  line.range(of: Data("\"event_msg\"".utf8)) != nil,
                  let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  let turn = payload["turn_id"] as? String, !turn.isEmpty else { continue }
            switch payload["type"] as? String {
            case "task_started": return .started(turn: turn)
            case "task_complete": return .completed(turn: turn, message: payload["last_agent_message"] as? String)
            case "turn_aborted": return .aborted(turn: turn)
            default: continue
            }
        }
        return nil
    }
}
