import SQLite3
import XCTest
@testable import Sidekey

final class CaseHarnessTests: XCTestCase {
    private let marker = "Fictional-Case-Example"
    private let prefix = "Library/Application Support/Code/User"
    private let start = Date(timeIntervalSinceNow: -10)
    private var home: URL!

    override func setUpWithError() throws {
        let path = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(path) }
        home = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try FileManager.default.removeItem(at: home) }
    }

    private func vault(_ values: [String]) -> CaseVaultPayload {
        var vault = CaseVaultPayload()
        for (index, value) in values.enumerated() {
            let id = UUID()
            vault.secrets.append(CaseSecret(id: id, name: "FIXTURE_\(index)", projectID: CaseProject.generalID,
                description: "", copyCount: 0, lastCopiedAt: nil, createdAt: start, updatedAt: start))
            vault.values.append(CaseSecretValue(secretID: id, value: value))
        }
        return vault
    }

    @discardableResult
    private func write(_ path: String, _ text: String) throws -> URL {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func reader(_ source: CaseHistorySource, since: Date? = nil) -> CaseHistoryReader {
        CaseHistoryReader(home: home, source: source, matcher: CaseHistoryMatcher(vault([marker])),
                          launchedAt: since ?? start)
    }

    func testStandardLocationsMessagesAndTools() throws {
        let iso = Date().ISO8601Format()
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let brain = "/brain/chat/.system_generated/logs/"
        let cases: [(CaseHistorySource, String, String)] = [
            (.cursor, ".cursor/projects/work/agent-transcripts/session/session.jsonl",
             #"{"role":"user","message":{"content":[{"type":"text","text":"\#(marker)"}]}}"#),
            (.cursor, ".cursor/projects/work/agent-transcripts/flat.jsonl",
             #"{"timestamp":"\#(iso)","message":{"role":"assistant","content":"\#(marker)"}}"#),
            (.antigravity, ".gemini/antigravity-cli\(brain)transcript_full.jsonl",
             #"{"created_at":"\#(iso)","source":"MODEL","type":"GENERIC","content":"stdout \#(marker)"}"#),
            (.antigravity, ".gemini/antigravity-ide\(brain)transcript.jsonl",
             #"{"created_at":"\#(iso)","source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\#(marker)</USER_REQUEST>"}"#),
            (.antigravity, ".gemini/antigravity\(brain)transcript_full.jsonl",
             #"{"created_at":"\#(iso)","source":"MODEL","type":"PLANNER_RESPONSE","content":"\#(marker)"}"#),
            (.gemini, ".gemini/tmp/demo/chats/session-1.jsonl",
             #"{"timestamp":"\#(iso)","type":"gemini","toolCalls":[{"result":[{"functionResponse":{"response":{"output":"\#(marker)"}}}]}]}"#),
            (.gemini, ".gemini/tmp/demo/chats/session-2.json",
             #"{"messages":[{"timestamp":"\#(iso)","type":"user","content":[{"text":"\#(marker)"}]}]}"#),
            (.copilot, ".copilot/session-state/demo/events.jsonl",
             #"{"timestamp":"\#(iso)","type":"tool.execution_complete","data":{"result":{"content":"\#(marker)"}}}"#),
            (.copilot, ".copilot/session-state/second/events.jsonl",
             #"{"timestamp":"\#(iso)","type":"assistant.message","data":{"content":"\#(marker)"}}"#),
            (.vscode, "\(prefix)/workspaceStorage/id/chatSessions/demo.json",
             #"{"requests":[{"timestamp":\#(ms),"message":{"text":"\#(marker)"}}]}"#),
            (.vscode, "\(prefix)/globalStorage/emptyWindowChatSessions/demo.jsonl",
             #"{"kind":0,"v":{"requests":[{"timestamp":\#(ms),"response":[{"value":"\#(marker)"}]}]}}"#),
            (.cline, ".cline/data/tasks/task/api_conversation_history.json",
             #"[{"ts":\#(ms),"role":"user","content":[{"type":"tool_result","content":"\#(marker)"}]}]"#),
            (.cline, "\(prefix)/globalStorage/saoudrizwan.claude-dev/tasks/task/api_conversation_history.json",
             #"[{"ts":\#(ms),"role":"assistant","content":"\#(marker)"}]"#),
            (.roo, "\(prefix)/globalStorage/rooveterinaryinc.roo-cline/tasks/task/api_conversation_history.json",
             #"[{"ts":\#(ms),"role":"user","content":"\#(marker)"}]"#),
            (.pi, ".pi/agent/sessions/--demo--/session.jsonl",
             #"{"timestamp":"\#(iso)","type":"message","message":{"role":"toolResult","content":[{"type":"text","text":"\#(marker)"}]}}"#)
        ]
        for (source, path, line) in cases {
            let file = try write(path, line + "\n")
            let scanner = reader(source)
            let first = scanner.scan(from: [:])
            XCTAssertEqual(first.matches.count, 1, path)
            XCTAssertTrue(scanner.scan(from: first.positions).matches.isEmpty, path)
            let saved = String(decoding: try JSONEncoder().encode(first.positions), as: UTF8.self)
            XCTAssertFalse(saved.contains(marker) || saved.contains(path))
            try FileManager.default.removeItem(at: file)
        }
    }

    func testCursorIgnoresOldHistoryAndPausedAppendsButFindsFreshSplitLine() throws {
        let line = #"{"role":"assistant","message":{"content":[{"type":"text","text":"\#(marker)"}]}}"#
        let file = try write(".cursor/projects/work/agent-transcripts/chat/chat.jsonl", line + "\n")
        let scan = reader(.cursor, since: Date())
        let old = scan.scan(from: [:])
        XCTAssertTrue(old.matches.isEmpty)
        XCTAssertEqual(old.positions.count, 1)
        try append(line + "\n", to: file)
        let resumed = reader(.cursor, since: Date())
        try append("{}\n", to: file)
        let paused = resumed.scan(from: old.positions)
        XCTAssertTrue(paused.matches.isEmpty)
        try append(line, to: file)
        let partial = resumed.scan(from: paused.positions)
        XCTAssertTrue(partial.matches.isEmpty)
        try append("\n", to: file)
        let fresh = resumed.scan(from: partial.positions)
        XCTAssertEqual(fresh.matches.count, 1)
        let restored = try JSONDecoder().decode(CaseHistoryReader.Positions.self,
                                                from: JSONEncoder().encode(partial.positions))
        XCTAssertTrue(resumed.scan(from: restored).matches.isEmpty)
    }

    func testSourcesCanAppearLaterAndDoNotFollowLinkedDirectories() throws {
        let session = ".gemini/antigravity-cli/brain/demo"
        let scanner = reader(.antigravity)
        let missing = scanner.scan(from: [:])
        XCTAssertEqual(missing.status, .unavailable)
        let line = #"{"source":"MODEL","type":"GENERIC","content":"\#(marker)","created_at":"\#(Date().ISO8601Format())"}"# + "\n"
        try write("elsewhere/logs/transcript_full.jsonl", line)
        let link = home.appendingPathComponent(session + "/.system_generated")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home.appendingPathComponent("elsewhere"))
        let linked = scanner.scan(from: missing.positions)
        XCTAssertTrue(linked.matches.isEmpty)
        try write(".gemini/antigravity-ide/brain/new/.system_generated/logs/transcript_full.jsonl", line)
        XCTAssertEqual(scanner.scan(from: linked.positions).matches.count, 1)
    }

    func testSameSizeSnapshotRewritePicksUpOnlyFreshMessages() throws {
        let scanner = reader(.cline)
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let path = ".cline/data/tasks/task/api_conversation_history.json"
        let message = #"[{"ts":\#(ms),"role":"user","content":"\#(marker)"}]"#
        let file = try write(path, message.replacingOccurrences(of: marker, with: marker.lowercased()))
        let first = scanner.scan(from: [:])
        XCTAssertTrue(first.matches.isEmpty)
        try write(path, message)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 1)], ofItemAtPath: file.path)
        XCTAssertEqual(scanner.scan(from: first.positions).matches.count, 1)
    }

    func testEditorResponsePatchesUseTheirOwnRequestTime() throws {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let file = try write("\(prefix)/workspaceStorage/space/chatSessions/id.jsonl", """
        {"kind":0,"v":{"requests":[{"timestamp":1000}]}}
        {"kind":2,"k":["requests"],"v":[{"timestamp":\(ms)}]}
        {"kind":2,"k":["requests",0,"response"],"v":[{"value":"\(marker)"}]}
        {"kind":1,"k":["requests",1,"result"],"v":{"value":"\(marker)"}}

        """)
        let scanner = reader(.vscode)
        let first = scanner.scan(from: [:])
        XCTAssertTrue(first.matches.isEmpty)
        try append(#"{"kind":2,"k":["requests",1,"response"],"v":[{"value":"\#(marker)"}]}"# + "\n", to: file)
        XCTAssertEqual(scanner.scan(from: first.positions).matches.count, 1)
    }

    func testNoSideChannelsOrHistoricalBackfill() throws {
        let iso = Date().ISO8601Format()
        let path = ".gemini/antigravity/brain/id/.system_generated/logs/"
        let row = #"{"created_at":"\#(iso)","source":"MODEL","type":"GENERIC","content":"\#(marker)"}"#
        try write(path + "other.jsonl", row + "\n")
        try write(".gemini/antigravity-backup/brain/id/.system_generated/logs/transcript.jsonl", row + "\n")
        try write(path + "transcript.jsonl", """
        {"source":"MODEL","type":"GENERIC","content":"\(marker)"}
        {"created_at":"2000-01-02T03:04:05Z","source":"MODEL","type":"GENERIC","content":"\(marker)"}
        {"created_at":"\(iso)","source":"MODEL","type":"PLANNER_RESPONSE","thinking":"\(marker)","tool_calls":[{"args":"\(marker)"}]}
        {"created_at":"\(iso)","source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>hello</USER_REQUEST><ADDITIONAL_METADATA>\(marker)</ADDITIONAL_METADATA>"}

        """)
        let outside = try write("elsewhere/transcript_full.jsonl", row + "\n")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(path + "transcript_full.jsonl"), withDestinationURL: outside)
        XCTAssertTrue(reader(.antigravity).scan(from: [:]).matches.isEmpty)
        try write(".gemini/tmp/demo/chats/session-x.jsonl",
                  #"{"type":"gemini","timestamp":"\#(iso)","content":[{"thought":true,"text":"\#(marker)"}],"toolCalls":[{"args":"\#(marker)"}]}"# + "\n")
        try write(".copilot/session-state/x/events.jsonl",
                  #"{"type":"tool.execution_start","timestamp":"\#(iso)","data":{"arguments":"\#(marker)"}}"# + "\n")
        try write(".cursor/projects/work/agent-transcripts/demo.jsonl",
                  #"{"role":"user","timestamp":"bad","message":{"content":"\#(marker)"}}"# + "\n")
        for source in [CaseHistorySource.gemini, .copilot, .cursor] {
            XCTAssertTrue(reader(source).scan(from: [:]).matches.isEmpty)
        }
    }

    private func database(_ work: (OpaquePointer, URL, Int) throws -> Void) throws {
        let file = try write(".local/share/opencode/opencode.db", "")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        try work(try XCTUnwrap(db), file, Int(Date().timeIntervalSince1970 * 1000))
    }

    func testOpenCodeSeesWALUpdatesInPlaceAndRejectsStaleAndNonChatParts() throws {
        try database { db, file, ms in
            XCTAssertEqual(sqlite3_exec(db, """
                PRAGMA journal_mode=WAL;
                PRAGMA wal_autocheckpoint=0;
                CREATE TABLE part(time_created INTEGER,time_updated INTEGER,data TEXT);
                INSERT INTO part VALUES (1,1,'{"type":"text","text":"\(marker)"}');
                INSERT INTO part VALUES (\(ms),\(ms),'{"type":"reasoning","text":"\(marker)"}');
                INSERT INTO part VALUES (\(ms),\(ms),'{"type":"text","text":"\(marker)","synthetic":true}');
                INSERT INTO part VALUES (\(ms),\(ms),'{"type":"tool","state":{"input":"\(marker)"}}');
                """, nil, nil, nil), SQLITE_OK)
            let scan = reader(.opencode)
            let quiet = scan.scan(from: [:])
            XCTAssertEqual(quiet.status, .watching)
            XCTAssertTrue(quiet.matches.isEmpty)
            XCTAssertEqual(sqlite3_exec(db, """
                UPDATE part SET data='{"type":"tool","state":{"status":"completed","output":"\(marker)"}}'
                WHERE rowid=4;
                """, nil, nil, nil), SQLITE_OK)
            let wal = URL(fileURLWithPath: file.path + "-wal")
            let before = try Data(contentsOf: wal)
            let result = scan.scan(from: quiet.positions)
            XCTAssertEqual(result.matches.count, 1)
            XCTAssertEqual(try Data(contentsOf: wal), before)
            XCTAssertTrue(scan.scan(from: result.positions).matches.isEmpty)
        }
    }

    func testOpenCodeClosedDatabaseSplitSchemaAndLinkedSidecar() throws {
        let file = home.appendingPathComponent(".local/share/opencode/opencode.db")
        let values = [marker, "Example-Tool-Content", "Example-Reply-Content"]
        try database { db, _, ms in
            // macOS keeps sidecars by default. Exercise a closed store
            // whose writer actually removes them at its last close.
            var persist: Int32 = 0
            XCTAssertEqual(sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db, """
                PRAGMA journal_mode=WAL;
                CREATE TABLE session_message(time_created INTEGER,type TEXT,data TEXT);
                CREATE TABLE session_part(time_created INTEGER,time_updated INTEGER,data TEXT);
                INSERT INTO session_message VALUES (\(ms),'user','{"text":"\(values[0])"}');
                INSERT INTO session_part VALUES (\(ms),\(ms),'{"type":"tool","state":{"content":[{"type":"text","text":"\(values[1])"}]}}');
                INSERT INTO session_part VALUES (\(ms),\(ms),'{"type":"text","text":"\(values[2])"}');
                """, nil, nil, nil), SQLITE_OK)
        }
        let scan = CaseHistoryReader(home: home, source: .opencode, matcher: CaseHistoryMatcher(vault(values)), launchedAt: start)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + "-wal"))
        let before = try Data(contentsOf: file)
        XCTAssertEqual(scan.scan(from: [:]).matches.count, 3)
        XCTAssertEqual(try Data(contentsOf: file), before)
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["opencode.db"])
        try FileManager.default.createSymbolicLink(atPath: file.path + "-wal", withDestinationPath: file.path)
        XCTAssertEqual(scan.scan(from: [:]).status, .unavailable)
        XCTAssertTrue(scan.scan(from: [:]).matches.isEmpty)
    }

    @MainActor
    func testAutomaticUnlockWithoutClientsSendsOnePrivateNoticePerKeyAcrossSources() async throws {
        let values = ["Example-Cursor-Value", "Example-Gravity-Value", "Example-OpenCode-Value"]
        let payload = vault(values)
        let check = CaseHistoryCheck(home: home, launchedAt: start, interval: .milliseconds(20))
        let session = UUID()
        let iso = Date().ISO8601Format()
        try write(".cursor/projects/work/agent-transcripts/c/c.jsonl",
                  #"{"role":"user","message":{"content":"\#(values[0])"}}"# + "\n")
        try write(".gemini/antigravity-ide/brain/id/.system_generated/logs/transcript.jsonl",
                  #"{"created_at":"\#(iso)","source":"MODEL","type":"GENERIC","content":"\#(values[0]) \#(values[1])"}"# + "\n")
        try database { db, _, ms in
            XCTAssertEqual(sqlite3_exec(db, """
                CREATE TABLE part(time_created INTEGER,time_updated INTEGER,data TEXT);
                INSERT INTO part VALUES (\(ms),\(ms),'{"type":"text","text":"\(values[2])"}');
                """, nil, nil, nil), SQLITE_OK)
        }
        XCTAssertTrue(check.notifications.isEmpty)
        check.unlocked(session, payload: payload)
        for _ in 0..<150 where check.notifications.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(check.notifications.map(\.source), [.cursor, .antigravity, .opencode])
        XCTAssertEqual(check.notifications.map(\.keyID), payload.secrets.map(\.id))
        XCTAssertEqual(check.notice?.source, .cursor)
        XCTAssertFalse(values.contains { String(describing: check.notifications).contains($0) })
        check.locked(session)
        XCTAssertTrue(check.notifications.isEmpty)
        XCTAssertNil(check.notice)
    }
}
