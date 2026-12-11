import SQLite3
import XCTest
@testable import Sidekey

/// The user's coding sessions as To-do shows them: read from what Claude
/// Desktop and Codex keep on disk, announced once per finished turn.
final class CodingSessionsTests: XCTestCase {
    private var directory: URL!
    private let now = Date(timeIntervalSince1970: 1_796_990_000)
    private func ms(_ secondsAgo: TimeInterval) -> Double { (now.timeIntervalSince1970 - secondsAgo) * 1000 }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("coding-sessions-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    // MARK: Claude Desktop

    private let sessionID = "local_4ad5990d-51bf-4159-a381-253d27427d23"

    private func claude(_ changes: [String: Any?] = [:]) -> Data {
        var record: [String: Any] = [
            "sessionId": sessionID, "cliSessionId": "a34d472a-2e56-4669-95ca-cf63086e0977",
            "cwd": "/Users/me/shop/.claude/worktrees/x", "originCwd": "/Users/me/shop",
            "title": "Fix the checkout total", "isArchived": false,
            "lastActivityAt": ms(600), "lastTurnEdgeAt": ms(600), "lastAssistantUuid": "turn-1",
            "postTurnSummaryFor": "turn-1",
            "postTurnSummary": ["status_category": "completed", "status_detail": "Total fixed, tests pass", "needs_action": ""],
        ]
        for (key, value) in changes { record[key] = value }
        return try! JSONSerialization.data(withJSONObject: record)
    }

    func testFinishedTurnIsDoneWithItsOutcomeAndOpensThatSession() throws {
        let session = try XCTUnwrap(ClaudeDesktopSessions.parse(claude(), now: now))
        XCTAssertEqual(session.state, .done)
        XCTAssertEqual(session.title, "Fix the checkout total")
        XCTAssertEqual(session.folder, "shop")
        XCTAssertEqual(session.detail, "Total fixed, tests pass")
        XCTAssertEqual(session.link?.absoluteString, "claude://code/continue?session=" + sessionID)
        XCTAssertEqual(session.turnMark, "turn-1")
        XCTAssertFalse(session.seen)
    }

    func testBlockedTurnNeedsTheUserAndShowsWhatItAsks() throws {
        let data = claude(["postTurnSummary": ["status_category": "blocked", "status_detail": "Waiting",
                                               "needs_action": "Which database do we migrate first?"]])
        let session = try XCTUnwrap(ClaudeDesktopSessions.parse(data, now: now))
        XCTAssertEqual(session.state, .needsYou)
        XCTAssertEqual(session.detail, "Which database do we migrate first?")
    }

    func testReviewReadyTurnWaitsForReview() throws {
        let data = claude(["postTurnSummary": ["status_category": "review_ready", "status_detail": "PR is up"]])
        XCTAssertEqual(ClaudeDesktopSessions.parse(data, now: now)?.state, .review)
    }

    func testOpenQuestionOfTheLastTurnWinsOverItsSummary() throws {
        let box: [String: Any] = ["afterUuid": "turn-1", "ask": "Empty the Trash for good?",
                                  "actions": [["label": "Yes"], ["label": "Not now"]]]
        let session = try XCTUnwrap(ClaudeDesktopSessions.parse(claude(["answerBox": box]), now: now))
        XCTAssertEqual(session.state, .needsYou)
        XCTAssertEqual(session.detail, "Empty the Trash for good?")
        // A question left from an earlier turn is not asked again.
        let old = claude(["answerBox": ["afterUuid": "turn-0", "ask": "Old question?"]])
        XCTAssertEqual(ClaudeDesktopSessions.parse(old, now: now)?.state, .done)
    }

    func testRunningTurnIsWorkingUntilItStopsReporting() {
        let running = claude(["turnOpenAt": ms(30), "lastActivityAt": ms(5), "postTurnSummary": nil])
        XCTAssertEqual(ClaudeDesktopSessions.parse(running, now: now)?.state, .working)
        let abandoned = claude(["turnOpenAt": ms(8000), "lastActivityAt": ms(7200)])
        XCTAssertNil(ClaudeDesktopSessions.parse(abandoned, now: now))
    }

    func testTurnThatJustEndedStaysWorkingUntilItsOutcomeIsWritten() {
        // The summary on disk still describes the previous turn.
        let justEnded = claude(["lastAssistantUuid": "turn-2", "lastTurnEdgeAt": ms(10), "lastActivityAt": ms(10)])
        XCTAssertEqual(ClaudeDesktopSessions.parse(justEnded, now: now)?.state, .working)
        let neverWritten = claude(["lastAssistantUuid": "turn-2", "lastTurnEdgeAt": ms(300), "lastActivityAt": ms(300)])
        let session = ClaudeDesktopSessions.parse(neverWritten, now: now)
        XCTAssertEqual(session?.state, .done)
        XCTAssertNil(session?.detail, "An outcome of another turn is never shown")
    }

    func testSessionsTheUserDidNotStartAreLeftOut() {
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["spawnedFrom": ["sessionId": "local_x", "title": "Orchestrator"]]), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["scheduledTaskId": "daily-report"]), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["isArchived": true]), now: now))
    }

    func testBrokenOrForeignRecordsAreIgnored() {
        XCTAssertNil(ClaudeDesktopSessions.parse(Data("not json".utf8), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(Data("[]".utf8), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["sessionId": "local_../../etc"]), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["title": "   "]), now: now))
        XCTAssertNil(ClaudeDesktopSessions.parse(claude(["lastActivityAt": "yesterday"]), now: now))
    }

    func testLookingAtTheSessionAfterItsTurnMarksItSeen() throws {
        XCTAssertTrue(try XCTUnwrap(ClaudeDesktopSessions.parse(claude(["lastFocusedAt": ms(60)]), now: now)).seen)
        XCTAssertFalse(try XCTUnwrap(ClaudeDesktopSessions.parse(claude(["lastFocusedAt": ms(900)]), now: now)).seen)
    }

    func testScanReadsOnlyRecentSessionFiles() throws {
        let folder = directory.appendingPathComponent("account/workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recent = folder.appendingPathComponent(sessionID + ".json")
        try claude().write(to: recent)
        let old = folder.appendingPathComponent("local_00000000-0000-0000-0000-000000000000.json")
        try claude(["sessionId": "local_00000000-0000-0000-0000-000000000000"]).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: old.path)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("notes.json"))

        let found = ClaudeDesktopSessions.scan(root: directory, since: Date().addingTimeInterval(-3600), now: now)
        XCTAssertEqual(found.map(\.nativeID), [sessionID])
        XCTAssertEqual(ClaudeDesktopSessions.scan(root: directory.appendingPathComponent("missing"), since: .distantPast), [])
    }

    // MARK: Codex

    private func event(_ type: String, turn: String, extra: [String: Any] = [:]) -> String {
        var payload: [String: Any] = ["type": type, "turn_id": turn]
        for (key, value) in extra { payload[key] = value }
        let line = try! JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": payload])
        return String(decoding: line, as: UTF8.self)
    }

    func testLastTurnBoundaryDecidesWhetherCodexWorks() {
        let finished = [event("task_started", turn: "t1"), #"{"type":"response_item","payload":{"text":"event_msg"}}"#,
                        event("task_complete", turn: "t1", extra: ["last_agent_message": "**Done.** Two files changed\nDetails"]),
                        event("token_count", turn: "t1"), "half a li"].joined(separator: "\n")
        XCTAssertEqual(CodexSessions.lastTurnEvent(in: Data(finished.utf8)),
                       .completed(turn: "t1", message: "**Done.** Two files changed\nDetails"))
        let running = finished + "\n" + event("task_started", turn: "t2")
        XCTAssertEqual(CodexSessions.lastTurnEvent(in: Data(running.utf8)), .started(turn: "t2"))
        XCTAssertEqual(CodexSessions.lastTurnEvent(in: Data(event("turn_aborted", turn: "t3").utf8)), .aborted(turn: "t3"))
        XCTAssertNil(CodexSessions.lastTurnEvent(in: Data("garbage\n{}\n".utf8)))
        XCTAssertNil(CodexSessions.lastTurnEvent(in: Data()))
    }

    func testFinishedCodexTurnIsReadyForReviewUntilReadInCodex() throws {
        let row = CodexSessions.Row(id: "01a264fb-fa3a-7230-a06d-846cc3e9a4dd", title: "Check the VPN server",
                                    cwd: "/Users/me/infra", rolloutPath: "/x", updatedAt: now.addingTimeInterval(-60), unread: true)
        let session = try XCTUnwrap(CodexSessions.session(
            row: row, end: .completed(turn: "t1", message: "**Done.** Two files changed\nDetails"),
            fileModified: now.addingTimeInterval(-60), now: now))
        XCTAssertEqual(session.state, .review)
        XCTAssertEqual(session.detail, "Done. Two files changed")
        XCTAssertEqual(session.link?.absoluteString, "codex://threads/01a264fb-fa3a-7230-a06d-846cc3e9a4dd")
        XCTAssertFalse(session.seen)
        var read = row; read.unread = false
        XCTAssertEqual(CodexSessions.session(row: read, end: .completed(turn: "t1", message: nil),
                                             fileModified: now, now: now)?.seen, true)
    }

    func testCodexRunningTurnAndItsLimits() {
        let row = CodexSessions.Row(id: "thread-1", title: "Refactor", cwd: nil, rolloutPath: "/x",
                                    updatedAt: now.addingTimeInterval(-10), unread: false)
        XCTAssertEqual(CodexSessions.session(row: row, end: .started(turn: "t"), fileModified: now.addingTimeInterval(-10), now: now)?.state, .working)
        var stale = row; stale.updatedAt = now.addingTimeInterval(-9000)
        XCTAssertNil(CodexSessions.session(row: stale, end: .started(turn: "t"), fileModified: now.addingTimeInterval(-9000), now: now))
        var odd = row; odd.id = "new?prompt=rm"
        XCTAssertNil(CodexSessions.session(row: odd, end: .aborted(turn: "t"), fileModified: now, now: now))
        var untitled = row; untitled.title = nil
        XCTAssertNil(CodexSessions.session(row: untitled, end: .aborted(turn: "t"), fileModified: now, now: now))
    }

    private func makeCodexHome(threads: [[String: Any?]], legacy: Bool = false) throws -> URL {
        let home = directory.appendingPathComponent("codex-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        try Data().write(to: home.appendingPathComponent("state_3.sqlite"))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = legacy
            ? "CREATE TABLE threads (id TEXT, title TEXT, cwd TEXT, rollout_path TEXT, archived INTEGER, source TEXT);"
            : """
              CREATE TABLE threads (id TEXT, name TEXT, title TEXT, cwd TEXT, rollout_path TEXT, updated_at_ms INTEGER,
                archived INTEGER, source TEXT, thread_source TEXT, originator TEXT,
                attached_thread_parent_id TEXT, agent_path TEXT);
              CREATE TABLE thread_read_receipts (thread_id TEXT PRIMARY KEY, first_unread_turn TEXT);
              """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        guard !legacy else { return home }
        for thread in threads {
            let id = thread["id"] as! String
            let path = home.appendingPathComponent("sessions/\(id).jsonl")
            try Data((thread["events"] as? String ?? event("task_complete", turn: "t1")).utf8).write(to: path)
            func quoted(_ key: String, _ fallback: String?) -> String {
                let value = thread.keys.contains(key) ? thread[key] as? String : fallback
                return value.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" } ?? "NULL"
            }
            let sql = """
                INSERT INTO threads VALUES ('\(id)', \(quoted("name", nil)), 'first message', '/Users/me/app',
                  \(quoted("rollout", path.path)), \(Int64(Date().timeIntervalSince1970 * 1000)),
                  \(thread["archived"] as? Int ?? 0), \(quoted("source", "vscode")), \(quoted("thread_source", "user")),
                  \(quoted("originator", "Codex Desktop")), \(quoted("parent", nil)), \(quoted("agent_path", nil)));
                """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql)
            if thread["unread"] as? Bool == true {
                sqlite3_exec(db, "INSERT INTO thread_read_receipts VALUES ('\(id)', 't1');", nil, nil, nil)
            }
        }
        return home
    }

    func testOnlyThreadsTheUserStartedInCodexAreListed() throws {
        let home = try makeCodexHome(threads: [
            ["id": "mine", "name": "Tune the landing page", "unread": true],
            ["id": "untitled-name", "name": ""],
            ["id": "subagent", "source": #"{"subagent":{"thread_spawn":{"parent_thread_id":"mine"}}}"#, "thread_source": "subagent"],
            ["id": "headless", "source": "exec", "originator": "codex_exec"],
            ["id": "from-claude", "thread_source": nil, "originator": "Claude Code"],
            ["id": "linked", "originator": "claude_codex_link"],
            ["id": "automation", "thread_source": "automation"],
            ["id": "attached", "parent": "mine"],
            ["id": "spawned-path", "agent_path": "/root/todo"],
            ["id": "archived", "archived": 1],
            ["id": "elsewhere", "rollout": "/etc/passwd"],
            ["id": "no-turns", "events": "{}\n"],
        ])
        let found = CodexSessions.scan(home: home, since: Date().addingTimeInterval(-3600))
        XCTAssertEqual(Set(found.map(\.nativeID)), ["mine", "untitled-name"])
        let mine = try XCTUnwrap(found.first { $0.nativeID == "mine" })
        XCTAssertEqual(mine.title, "Tune the landing page")
        XCTAssertEqual(mine.folder, "app")
        XCTAssertEqual(mine.state, .review)
        XCTAssertFalse(mine.seen)
        XCTAssertEqual(found.first { $0.nativeID == "untitled-name" }?.title, "first message")
        XCTAssertEqual(CodexSessions.scan(home: home, since: Date().addingTimeInterval(3600)), [])
    }

    func testUnknownCodexIndexYieldsNothing() throws {
        XCTAssertEqual(CodexSessions.scan(home: try makeCodexHome(threads: [], legacy: true), since: .distantPast), [])
        XCTAssertEqual(CodexSessions.scan(home: directory.appendingPathComponent("no-codex"), since: .distantPast), [])
        XCTAssertEqual(CodexSessions.stateDatabase(in: try makeCodexHome(threads: []))?.lastPathComponent, "state_5.sqlite")
    }
}

/// What the user gets from the list: one notice per finished turn, a click
/// that goes to the session, and nothing while the feature is off.
@MainActor
final class CodingSessionStoreTests: XCTestCase {
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [CodingSession] = []
        var sessions: [CodingSession] {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private var defaults: UserDefaults!
    private var suite: String!
    private var feed: Feed!
    private var notices: [LocalNotificationEvent] = []
    private var opened: [URL] = []
    private var frontmost: String?
    private let now = Date(timeIntervalSince1970: 1_796_990_000)

    override func setUp() async throws {
        suite = "coding-sessions-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        feed = Feed(); notices = []; opened = []; frontmost = nil
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(enabled: Bool = true) -> CodingSessionStore {
        defaults.set(enabled, forKey: CodingSessionStore.enabledKey)
        let feed = self.feed!
        return CodingSessionStore(defaults: defaults, scan: { _ in feed.sessions },
                                 notify: { [unowned self] in self.notices.append($0) },
                                 frontmostBundleID: { [unowned self] in self.frontmost },
                                 open: { [unowned self] in self.opened.append($0) },
                                 now: { [now] in now })
    }

    private func session(_ id: String, _ state: CodingSessionState, tool: CodingSessionTool = .claudeCode,
                         turn: String = "t1", detail: String? = nil, seen: Bool = false,
                         age: TimeInterval = 30, focusedAt: Date? = nil) -> CodingSession {
        CodingSession(tool: tool, nativeID: id, title: "Session \(id)", folder: "shop", state: state, detail: detail,
                     link: URL(string: tool == .codex ? "codex://threads/\(id)" : "claude://code/continue?session=\(id)"),
                     turnMark: turn, updatedAt: now.addingTimeInterval(-age), seen: seen, focusedAt: focusedAt)
    }

    func testFinishedTurnIsAnnouncedOnceAndWhatWasAlreadyThereIsNot() async {
        let store = makeStore()
        feed.sessions = [session("a", .working), session("old", .review)]
        await store.refresh()
        XCTAssertTrue(notices.isEmpty, "Opening Whytap never replays earlier turns")
        XCTAssertEqual(store.sessions.map(\.nativeID), ["old", "a"])

        feed.sessions = [session("a", .needsYou, detail: "Deploy to production?"), session("old", .review)]
        await store.refresh()
        await store.refresh()
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.title, "Session a")
        XCTAssertEqual(notices.first?.body, "Needs you · Deploy to production?")
        XCTAssertEqual(notices.first?.sourceName, "Claude Code")
        XCTAssertEqual(notices.first?.customLogo, "claude-code")
        XCTAssertEqual(notices.first?.link?.absoluteString, "claude://code/continue?session=a")
        XCTAssertEqual(store.sessions.map(\.nativeID), ["a", "old"], "What waits for the user comes first")

        // The next turn of the same session is a new event.
        feed.sessions = [session("a", .working, turn: "t2")]
        await store.refresh()
        feed.sessions = [session("a", .review, tool: .claudeCode, turn: "t2")]
        await store.refresh()
        XCTAssertEqual(notices.count, 2)
        XCTAssertNotEqual(notices[0].id, notices[1].id)
    }

    func testNoNoticeForATurnTheUserAlreadySawOrIsWatching() async {
        let store = makeStore()
        feed.sessions = [session("seen", .working), session("watched", .working), session("other", .working),
                         session("codex", .working, tool: .codex)]
        await store.refresh()
        frontmost = CodingSessionTool.claudeCode.bundleID
        feed.sessions = [session("seen", .review, seen: true),
                         session("watched", .review, focusedAt: now.addingTimeInterval(-500)),
                         session("other", .review, focusedAt: now.addingTimeInterval(-5000)),
                         session("codex", .review, tool: .codex)]
        await store.refresh()
        XCTAssertEqual(Set(notices.map(\.title)), ["Session other", "Session codex"],
                       "Another session of the app in front still announces itself")
        XCTAssertFalse(store.sessions.contains { $0.nativeID == "seen" }, "A result read in the tool leaves the list")
    }

    func testSessionFirstSeenFinishedIsAnnouncedOnlyWhenItJustEnded() async {
        let store = makeStore()
        await store.refresh()
        feed.sessions = [session("fresh", .review, age: 20), session("stale", .review, age: 4000)]
        await store.refresh()
        XCTAssertEqual(notices.map(\.title), ["Session fresh"])
    }

    func testClickOpensTheSessionAndFinishedOnesLeaveTheList() async {
        let store = makeStore()
        feed.sessions = [session("q", .needsYou), session("r", .review, tool: .codex), session("w", .working)]
        await store.refresh()

        store.activate(store.sessions.first { $0.nativeID == "r" }!)
        store.activate(store.sessions.first { $0.nativeID == "q" }!)
        XCTAssertEqual(opened.map(\.absoluteString), ["codex://threads/r", "claude://code/continue?session=q"])
        XCTAssertEqual(store.sessions.map(\.nativeID), ["q", "w"], "An open question stays until it is answered")

        // Dismissal survives a restart and ends with the session's next turn.
        let again = makeStore()
        await again.refresh()
        XCTAssertEqual(again.sessions.map(\.nativeID), ["q", "w"])
        feed.sessions = [session("r", .review, tool: .codex, turn: "t2")]
        await again.refresh()
        XCTAssertEqual(again.sessions.map(\.nativeID), ["r"])

        again.dismiss(again.sessions[0])
        XCTAssertTrue(again.sessions.isEmpty)
        feed.sessions = [session("w", .working)]
        await again.refresh()
        again.dismiss(again.sessions[0])
        XCTAssertEqual(again.sessions.map(\.nativeID), ["w"], "Running work cannot be hidden")
    }

    func testSwitchedOffNothingIsReadOrShown() async {
        let store = makeStore(enabled: false)
        feed.sessions = [session("a", .needsYou)]
        await store.refresh()
        XCTAssertTrue(store.sessions.isEmpty)

        store.setEnabled(true)
        XCTAssertTrue(defaults.bool(forKey: CodingSessionStore.enabledKey))
        await store.refresh()
        XCTAssertEqual(store.sessions.count, 1)
        store.setEnabled(false)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(notices.isEmpty)
    }
}
