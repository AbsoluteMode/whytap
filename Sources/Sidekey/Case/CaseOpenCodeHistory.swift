import Darwin
import Foundation
import SQLite3

extension CaseHistoryReader {
    /// OpenCode updates a part in place while streaming. An insert-only
    /// checkpoint would miss the final text or tool result. Read the bounded
    /// recent rows again when either the database or its WAL changes.
    func scanOpenCode(from previous: Result, cutoff: Date, budget: Int) -> Result {
        var result = previous
        result.status = .unavailable
        let path = home.appendingPathComponent(CaseHistorySource.openCodeStore).path
        var stamps: Positions = [:]
        var hasWAL = false
        var hasSHM = false
        var active = false
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let fd = open(path + suffix, Self.flags)
            guard fd >= 0 else {
                if !suffix.isEmpty, errno == ENOENT { continue }
                return result
            }
            defer { close(fd) }
            var info = stat()
            var volume = statfs()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, fstatfs(fd, &volume) == 0,
                  volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return result }
            if suffix == "-journal" { return result } // Never trigger recovery.
            if suffix == "-shm" { hasSHM = true; continue }
            if suffix == "-wal" { hasWAL = true }
            let modified = info.st_mtimespec
            if Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9 >= cutoff.timeIntervalSince1970 {
                active = true
            }
            let id = "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
            stamps[id] = CaseHistoryCursor(size: info.st_size, offset: 0,
                modified: Int64(modified.tv_sec) &* 1_000_000_000 &+ Int64(modified.tv_nsec))
        }
        guard active, stamps != previous.positions else { result.status = .waiting; return result }
        guard !hasWAL || hasSHM, !Task.isCancelled else { return result }

        // Without live sidecars use an immutable snapshot for this single
        // pass, so opening a closed WAL database cannot create files.
        let location = hasWAL ? path : URL(fileURLWithPath: path).absoluteString + "?immutable=1"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_URI
        let opened = sqlite3_open_v2(location, &db, flags, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK, sqlite3_db_readonly(db, "main") == 1,
              sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN", nil, nil, nil) == SQLITE_OK
        else { return result }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(budget))
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        var schema: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
            SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('part','session_part','session_message')
            """, -1, &schema, nil) == SQLITE_OK else { return result }
        defer { sqlite3_finalize(schema) }
        var tables = Set<String>()
        while sqlite3_step(schema) == SQLITE_ROW {
            if let name = sqlite3_column_text(schema, 0) { tables.insert(String(cString: name)) }
        }
        guard !tables.isEmpty else { return result }
        var remaining = budget
        var limited = false
        // Only constant table names. The newer split schema keeps prompts
        // in session_message and assistant text and tool output in session_part.
        for table in ["session_message", "session_part", "part"] where tables.contains(table) {
            let prompt = table == "session_message"
            let time = prompt ? "time_created" : "max(time_created, time_updated)"
            let kind = prompt ? "type" : "NULL"
            let filter = prompt ? "AND type IN ('user','shell')" : ""
            let sql = """
                SELECT \(time), \(kind), data FROM \(table)
                WHERE rowid > (SELECT max(rowid) FROM \(table)) - 4096
                AND \(time) >= ?1 AND length(CAST(data AS BLOB)) <= ?2 \(filter)
                ORDER BY rowid DESC
                """
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return result }
            defer { sqlite3_finalize(query) }
            sqlite3_bind_double(query, 1, cutoff.timeIntervalSince1970 * 1000)
            sqlite3_bind_int(query, 2, Int32(Self.catchUp))
            while !Task.isCancelled {
                let step = sqlite3_step(query)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { return result }
                let length = Int(sqlite3_column_bytes(query, 2))
                guard length <= remaining else { limited = true; break }
                remaining -= length
                guard let bytes = sqlite3_column_blob(query, 2) else { continue }
                let time = Date(timeIntervalSince1970: sqlite3_column_double(query, 0) / 1000)
                autoreleasepool {
                    guard var row = try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: length))
                            as? [String: Any] else { return }
                    if prompt, let role = sqlite3_column_text(query, 1) { row["type"] = String(cString: role) }
                    inspect(row, file: table, fallback: time, result: &result)
                }
            }
            guard !Task.isCancelled else { return previous }
        }
        result.positions = stamps
        result.status = limited ? .limited : .watching
        return result
    }
}
