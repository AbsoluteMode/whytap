import Foundation
import SQLite3
import os.log

/// Local sync-status flag mirrored into the SQLite `sync_status` column.
/// Mirrors the spec's CHECK constraint exactly so adding a new state on
/// either side immediately surfaces as a compile error here.
enum MeetingSyncStatus: String, Sendable {
    case new
    case read
    case pendingSync = "pending_sync"
    case failed
}

/// Persisted processing lifecycle shown independently from edit sync state.
/// `uploading` is kept only so rows written by older builds still decode;
/// nothing writes it anymore.
enum MeetingProgressStatus: String, Sendable, Codable, Equatable {
    case waitingToReconnect = "waiting_to_reconnect"
    case uploading
    case updating
    case transcribing
    case generatingProtocol = "generating_protocol"
    case ready
    case failed

    var displayLabel: String {
        switch self {
        case .waitingToReconnect: return "Waiting to reconnect"
        case .uploading: return "Processing"
        case .updating: return "Updating…"
        case .transcribing: return "Transcribing"
        case .generatingProtocol: return "Preparing protocol"
        case .ready: return "Ready"
        case .failed: return "Failed"
        }
    }

    /// A finished meeting (ready or failed) can be deleted. One that is still
    /// waiting, uploading or being transcribed cannot: its processor would
    /// store the row again when it finishes.
    var canBeDeleted: Bool {
        switch self {
        case .ready, .failed:
            return true
        case .waitingToReconnect, .uploading, .transcribing, .generatingProtocol, .updating:
            return false
        }
    }
}

/// Flat row type for the meetings list: the recording timestamps plus the
/// local-only state — a `syncStatus` flag (new/read/pending_sync/failed), a
/// user-editable `title` override and the processing status.
/// What Make notes needs from a meeting stored with its transcript only.
struct TranscriptOnlyMeeting: Sendable, Equatable {
    let transcript: [TranscriptSegment]
    let startedAt: Date
    let endedAt: Date
}

struct MeetingMetaWithLocalState: Sendable, Equatable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date?
    let durationSeconds: Int
    let title: String?
    let syncStatus: MeetingSyncStatus
    let serverVersion: Int
    let createdAt: Date
    let progressStatus: MeetingProgressStatus
    let statusUpdatedAt: Date
    let failureReason: String?
    /// Presentation only. Unchecked rows keep their ordinary appearance.
    let isNoSpeech: Bool

    init(
        id: UUID,
        startedAt: Date,
        endedAt: Date?,
        durationSeconds: Int,
        title: String?,
        syncStatus: MeetingSyncStatus,
        serverVersion: Int,
        createdAt: Date,
        progressStatus: MeetingProgressStatus = .ready,
        statusUpdatedAt: Date = Date(),
        failureReason: String? = nil,
        isNoSpeech: Bool = false
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.title = title
        self.syncStatus = syncStatus
        self.serverVersion = serverVersion
        self.createdAt = createdAt
        self.progressStatus = progressStatus
        self.statusUpdatedAt = statusUpdatedAt
        self.failureReason = failureReason
        self.isNoSpeech = isNoSpeech
    }
}

/// Errors thrown by `MeetingsStore`. Kept distinct from the meetings
/// processing errors (which describe provider / model failures)
/// because the store's surface is filesystem + SQLite, and the caller
/// should not have to unify the two.
enum MeetingsStoreError: Error, CustomStringConvertible {
    case sqliteOpenFailed(code: Int32, message: String)
    case sqliteStepFailed(code: Int32, message: String)
    case sqlitePrepareFailed(code: Int32, message: String)
    case sqliteBindFailed(code: Int32, message: String)
    case filesystem(String)
    case invalidRow(String)

    var description: String {
        switch self {
        case .sqliteOpenFailed(let code, let msg):
            return "SQLite open failed (\(code)): \(msg)"
        case .sqliteStepFailed(let code, let msg):
            return "SQLite step failed (\(code)): \(msg)"
        case .sqlitePrepareFailed(let code, let msg):
            return "SQLite prepare failed (\(code)): \(msg)"
        case .sqliteBindFailed(let code, let msg):
            return "SQLite bind failed (\(code)): \(msg)"
        case .filesystem(let msg):
            return "Filesystem error: \(msg)"
        case .invalidRow(let msg):
            return "Invalid row: \(msg)"
        }
    }
}

/// Persistent local cache for meeting metadata + markdown notes.
///
/// `actor` isolation serialises every DB / filesystem call without the
/// caller having to think about thread safety — the underlying SQLite
/// connection is single-writer (we still pass `SQLITE_OPEN_FULLMUTEX`
/// for defence-in-depth in case a future caller forgets the actor
/// boundary).
///
/// Storage layout (under `rootDirectory`):
///
/// ```
/// meetings.sqlite               — single-table DB with metadata
/// <uuid-lowercased>.md          — markdown body for each meeting,
///                                 written atomically via tmp+rename
/// ```
///
/// The markdown body deliberately lives in a sibling `.md` file (not a
/// BLOB column) so users can inspect / diff notes with regular CLI
/// tools, and so the BlockNote viewer (Stage 8b) can `loadFileURL` the
/// markdown directly without a round-trip through the actor.
actor MeetingsStore: MeetingsStoring, ArtifactMeetingsExporting {
    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "store")

    /// Database file name inside `rootDirectory`. Spec-fixed.
    private static let databaseFileName = "meetings.sqlite"

    private let rootDirectory: URL
    private var db: OpaquePointer?
    private var isOpen = false

    /// Production initialiser uses
    /// `~/Library/Application Support/Sidekey/Meetings/`. Tests inject a
    /// temp directory so each run sees a fresh DB and parallel test
    /// shards cannot collide.
    ///
    /// The DB handle + schema bootstrap happens synchronously via a
    /// `nonisolated` helper because an actor's `init` cannot call
    /// actor-isolated methods (the actor's serial executor is only
    /// available after `init` returns). All subsequent mutation goes
    /// through actor-isolated methods.
    init(rootDirectory: URL = MeetingsStore.defaultRootDirectory()) throws {
        self.rootDirectory = rootDirectory
        self.db = try Self.openAndBootstrap(rootDirectory: rootDirectory)
        self.isOpen = true
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    /// Returns `~/Library/Application Support/Sidekey/Meetings/`. The
    /// directory is created lazily on first `init`; we do not pre-touch
    /// it here so callers building a path for an unrelated reason do
    /// not accidentally create the dir as a side effect.
    nonisolated static func defaultRootDirectory() -> URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
            ?? FileManager.default.temporaryDirectory
        return support
            .appendingPathComponent("Sidekey", isDirectory: true)
            .appendingPathComponent("Meetings", isDirectory: true)
    }

    /// Releases the SQLite connection. Tests call this between two
    /// `MeetingsStore` instantiations on the same directory to assert
    /// that re-opening (and the idempotent `CREATE TABLE IF NOT EXISTS`)
    /// works cleanly. Production code does not need to call this — the
    /// `deinit` closes the connection at app teardown.
    func close() {
        if let db {
            sqlite3_close(db)
        }
        db = nil
        isOpen = false
    }

    // MARK: - Public API

    /// Inserts one meeting + writes its markdown body. Idempotent on
    /// primary-key collision (existing row remains; the caller should
    /// use `update` instead). The markdown body is written atomically
    /// via `Data.write(options: [.atomic])` (POSIX `write tmp → rename`)
    /// so a crash mid-write either leaves the previous file intact or
    /// installs the new one in full.
    ///
    /// When `transcript` is non-nil its JSON encoding is persisted to a
    /// sidecar `<uuid>-transcript.json` so the meetings detail window's
    /// Transcribe tab can render the diarized segments produced at
    /// finalize time without re-processing. Meetings finalized before this
    /// field existed simply have no sidecar — the Transcribe tab shows
    /// a placeholder in that case (see `MeetingsWindowController`).
    func insert(
        meta: MeetingMetaWithLocalState,
        markdown: String,
        transcript: [TranscriptSegment]? = nil
    ) throws {
        try flushPendingContent(id: meta.id)
        try writeMarkdown(meta.id, markdown: markdown)
        if let transcript {
            try writeTranscript(meta.id, transcript: transcript)
        }
        try insertOrIgnoreRow(meta: meta)
        os_log(
            "store inserted (meetingId: %{public}@, transcript: %{public}d)",
            log: Self.log, type: .info,
            meta.id.uuidString,
            transcript == nil ? 0 : 1
        )
    }

    /// Makes an in-flight meeting visible before its final note exists.
    func upsertProgress(
        meta: MeetingMetaWithLocalState,
        status: MeetingProgressStatus,
        failureReason: String? = nil
    ) throws {
        let current = MeetingMetaWithLocalState(
            id: meta.id,
            startedAt: meta.startedAt,
            endedAt: meta.endedAt,
            durationSeconds: meta.durationSeconds,
            title: meta.title,
            syncStatus: meta.syncStatus,
            serverVersion: meta.serverVersion,
            createdAt: meta.createdAt,
            progressStatus: status,
            statusUpdatedAt: Date(),
            failureReason: failureReason
        )
        try insertOrUpdateRow(meta: current)
    }

    @discardableResult
    func updateProgress(
        id: UUID,
        status: MeetingProgressStatus,
        failureReason: String? = nil
    ) throws -> Bool {
        let sql = """
            UPDATE meetings
            SET progress_status = ?, status_updated_at = ?, failure_reason = ?
            WHERE id = ?
              AND (progress_status <> ? OR ? = ?)
            """
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: prepareResult, message: lastErrorMessage())
        }
        try bindText(stmt: stmt, position: 1, value: status.rawValue)
        try bindInt(stmt: stmt, position: 2, value: Int(Date().timeIntervalSince1970))
        try bindNullableText(stmt: stmt, position: 3, value: failureReason)
        try bindText(stmt: stmt, position: 4, value: id.uuidString)
        // A note that has already reached `.ready` is durable local data.
        // Late/duplicate pollers (especially launch recovery for an old
        // finalized queue) must not regress it to an in-flight or failed
        // status. Writing `.ready` again is still allowed so callers can
        // clear a stale failure reason idempotently.
        try bindText(stmt: stmt, position: 5, value: MeetingProgressStatus.ready.rawValue)
        try bindText(stmt: stmt, position: 6, value: status.rawValue)
        try bindText(stmt: stmt, position: 7, value: MeetingProgressStatus.ready.rawValue)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
        }
        return sqlite3_changes(db) > 0
    }

    /// Returns the persisted processing state for one meeting without
    /// loading the full sidebar list. Launch recovery uses this to tell a
    /// genuinely unfinished finalized upload from a stale queue whose note
    /// is already safely present in the local cache.
    func progressStatus(id: UUID) throws -> MeetingProgressStatus? {
        try progressState(id: id)?.status
    }

    /// Status and failure reason of one meeting. A processing attempt that
    /// is deferred rather than failed puts back the failure it replaced.
    func progressState(
        id: UUID
    ) throws -> (status: MeetingProgressStatus, failureReason: String?)? {
        let sql = "SELECT progress_status, failure_reason FROM meetings WHERE id = ? LIMIT 1"
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }
        try bindText(stmt: stmt, position: 1, value: id.uuidString)
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else {
            throw MeetingsStoreError.sqliteStepFailed(
                code: step,
                message: lastErrorMessage()
            )
        }
        guard let raw = sqlite3_column_text(stmt, 0) else {
            throw MeetingsStoreError.invalidRow("progress_status is NULL")
        }
        let failureReason = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
        return (MeetingProgressStatus(rawValue: String(cString: raw)) ?? .ready, failureReason)
    }

    /// Deletes the meeting for good: its row AND its note and transcript
    /// files. The row's delete commits only once the transcript and then the
    /// note are gone, so a delete that fails on the row or on a file leaves
    /// the meeting listed with its note and can be retried. Safe to repeat,
    /// and for rows that never had a note (a failed meeting).
    /// WHY: .project-docs/decisions/2026-10-18-delete-meeting-and-staged-audio.md
    func delete(id: UUID) throws {
        try flushPendingContent(id: id)
        try withSidecarTransaction([transcriptURL(for: id), markdownURL(for: id)]) {
            try removeProcessingReceipts(id: id)
            try deleteRow(id: id)
            try removeSidecars(of: id)
        }
    }

    /// Acquire the writer lock before touching files. A concurrent SQLite
    /// reader may let BEGIN IMMEDIATE succeed but refuse the later COMMIT.
    /// Keep the old bytes until both the file change and COMMIT succeed.
    private func withSidecarTransaction<T>(_ files: [URL], _ body: () throws -> T) throws -> T {
        try execute("BEGIN EXCLUSIVE")
        var originals: [(URL, Data?)] = []
        do {
            for url in files {
                let bytes = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                originals.append((url, bytes))
            }
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            defer { try? execute("ROLLBACK") }
            for (url, old) in originals {
                if let old {
                    if (try? Data(contentsOf: url)) != old { try old.write(to: url, options: .atomic) }
                } else if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            throw error
        }
    }

    /// A task correction keeps the existing title. Whole-note saves update the
    /// body, title and version together and reject another editor's stale base.
    @discardableResult
    func update(id: UUID, markdown: String, version: Int) throws -> Bool {
        try saveEdit(id: id, markdown: markdown, version: version, updateHeading: false) != nil
    }

    func saveEdit(id: UUID, markdown: String, version: Int, updateHeading: Bool = true) throws -> Int? {
        try flushPendingContent(id: id)
        return try withSidecarTransaction([markdownURL(for: id)]) {
            guard version > 0, let current = try list().first(where: { $0.id == id }) else { return nil }
            let additions = try noteAdditions(id: id, after: version - 1)
            // Only automatic Reconnect additions may be merged onto a draft.
            // A gap in these versions is a manual edit, which must survive.
            let base = version - 1
            if updateHeading && base > current.serverVersion { return nil }
            guard base >= current.serverVersion || additions.count == current.serverVersion - base else { return nil }
            var merged = markdown
            for addition in additions where !addition.isEmpty {
                merged = MeetingContinuationMarkdown.appending(addition, to: merged)
            }
            let next = max(version, current.serverVersion + 1)
            guard try updateRow(id: id, version: next) else { return nil }
            if updateHeading { try updateTitle(id: id, title: MeetingsCoordinator.extractH1Title(from: merged)) }
            try writeMarkdown(id, markdown: merged)
            return next
        }
    }

    /// Persists `title` for the matching row. Called by the manual
    /// refresh path so the sidebar reflects the latest H1 after the
    /// stored markdown changes. Idempotent on identical input.
    func updateTitle(id: UUID, title: String?) throws {
        let sql = "UPDATE meetings SET title = ? WHERE id = ?"
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }
        try bindNullableText(stmt: stmt, position: 1, value: title)
        try bindText(stmt: stmt, position: 2, value: id.uuidString)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(
                code: step,
                message: lastErrorMessage()
            )
        }
    }

    /// Only the overview needs to distinguish untouched silent recordings.
    /// Its newest rows must match MeetingListModel even for equal start times.
    func list(identifyingNoSpeechInNewest limit: Int = 0) throws -> [MeetingMetaWithLocalState] {
        let tieBreak = limit > 0 ? ", id ASC" : ""
        let sql = """
            SELECT id, started_at, ended_at, duration_s, title,
                   sync_status, server_version, created_at,
                   progress_status, status_updated_at, failure_reason
            FROM meetings
            ORDER BY started_at DESC\(tieBreak)
            """
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }

        var rows: [MeetingMetaWithLocalState] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw MeetingsStoreError.sqliteStepFailed(
                    code: step,
                    message: lastErrorMessage()
                )
            }
            let row = try decodeRow(stmt: stmt, identifyNoSpeech: rows.count < limit)
            rows.append(row)
        }

        os_log(
            "store list returned (count: %{public}d)",
            log: Self.log, type: .info,
            rows.count
        )
        return rows
    }

    /// Check only the fixed placeholder and an explicitly empty transcript.
    /// A pending commit supersedes both files, including after a partial write.
    /// WHY: .project-docs/decisions/2026-10-20-meeting-continuations.md
    private func hasNoSpeechContent(id: UUID) -> Bool {
        let placeholder = MeetingBYOKProcessor.noSpeechMarkdown
        do {
            // The compact JSON snapshot includes the placeholder, two keys and [].
            if let pending = try pendingContent(id: id, byteLimit: placeholder.utf8.count + 128) {
                return pending.transcript.isEmpty && pending.markdown == placeholder
            }
            return try matches(transcriptURL(for: id), "[]")
                && matches(markdownURL(for: id), placeholder)
        } catch {
            return false
        }
    }

    private func matches(_ url: URL, _ expected: String) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // One extra byte rejects a note with anything appended to the placeholder.
        return try file.read(upToCount: expected.utf8.count + 1) == Data(expected.utf8)
    }

    /// Flips `sync_status` from `new` to `read` for a specific meeting.
    /// Used by `AppDelegate` when the user clicks a submenu item — once
    /// Stage 8b opens the viewer window the badge / unread state will
    /// reflect the change.
    func markRead(id: UUID) throws {
        let sql = "UPDATE meetings SET sync_status = ? WHERE id = ?"
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }
        try bindText(stmt: stmt, position: 1, value: MeetingSyncStatus.read.rawValue)
        try bindText(stmt: stmt, position: 2, value: id.uuidString)

        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(
                code: step,
                message: lastErrorMessage()
            )
        }
    }

    /// Returns the markdown body for a meeting, or `nil` if the file
    /// is missing. Disk errors are swallowed and logged so a corrupt
    /// install does not crash the menu rebuild.
    func markdown(id: UUID) throws -> String? {
        if let pending = try pendingContent(id: id) { return pending.markdown }
        let path = markdownURL(for: id)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try String(contentsOf: path, encoding: .utf8)
    }

    /// Keep the reader's body, transcript and edit base in one actor turn.
    /// Mixing a newer body with an older list version would make a later
    /// edit incorrectly re-apply continuation additions already in that body.
    func detailSnapshot(id: UUID) throws -> MeetingDetailSnapshot? {
        guard let meta = try list().first(where: { $0.id == id }),
              let markdown = try markdown(id: id) else { return nil }
        let transcript = try? transcript(id: id)
        return MeetingDetailSnapshot(markdown: markdown, transcript: transcript,
            version: meta.serverVersion, title: meta.title)
    }

    // MARK: - Transcript kept while the note is missing

    /// Keeps the transcript of a recording whose note is not written yet.
    /// Replaces an earlier copy for the same recording.
    func savePendingTranscript(recordingId: UUID, meetingId: UUID, segments: [TranscriptSegment]) throws {
        let encoded = String(decoding: try JSONEncoder().encode(segments), as: UTF8.self)
        try executeBound(
            "INSERT INTO meeting_pending_transcripts(recording_id, meeting_id, content) VALUES (?, ?, ?) "
                + "ON CONFLICT(recording_id) DO UPDATE SET meeting_id = excluded.meeting_id, content = excluded.content",
            values: [recordingId.uuidString, meetingId.uuidString, encoded])
    }

    /// Drops the kept transcript of a recording that will never get a note.
    func removePendingTranscript(recordingId: UUID) throws {
        try executeBound("DELETE FROM meeting_pending_transcripts WHERE recording_id = ?",
            values: [recordingId.uuidString])
    }

    /// The kept transcript of one recording, or `nil` when there is none.
    func pendingTranscript(recordingId: UUID) throws -> [TranscriptSegment]? {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db,
            "SELECT content FROM meeting_pending_transcripts WHERE recording_id = ?", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: result, message: lastErrorMessage())
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, recordingId.uuidString, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return try JSONDecoder().decode([TranscriptSegment].self, from: Data(String(cString: text).utf8))
    }

    /// The transcript to show for a meeting that has no note: the kept
    /// transcript of its first recording. A Reconnect part's kept transcript
    /// is not shown, because the meeting still shows its earlier note.
    func transcriptAwaitingNote(meetingId: UUID) throws -> [TranscriptSegment]? {
        guard try markdown(id: meetingId) == nil else { return nil }
        return try pendingTranscript(recordingId: meetingId)
    }

    /// Returns the persisted diarized transcript for a meeting, or
    /// `nil` when no sidecar exists (meetings finalized before the
    /// transcript-persistence change ship without one). Decoding
    /// failure is surfaced — a corrupt sidecar is a bug worth seeing.
    func transcript(id: UUID) throws -> [TranscriptSegment]? {
        if let pending = try pendingContent(id: id) { return pending.transcript }
        let path = transcriptURL(for: id)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let data = try Data(contentsOf: path)
        return try JSONDecoder().decode([TranscriptSegment].self, from: data)
    }

    func updateTranscript(id: UUID, transcript: [TranscriptSegment]) throws {
        try flushPendingContent(id: id)
        try writeTranscript(id, transcript: transcript)
    }

    /// Only an explicit continuation can move a ready note back to processing.
    func beginContinuationUpdate(id: UUID) throws {
        try executeBound("UPDATE meetings SET progress_status = ?, failure_reason = NULL, status_updated_at = strftime('%s','now') WHERE id = ?",
                         values: [MeetingProgressStatus.updating.rawValue, id.uuidString])
    }

    func hasProcessedRecording(_ id: UUID) throws -> Bool {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db,
            "SELECT 1 FROM meeting_recording_receipts WHERE recording_id = ?", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: result, message: lastErrorMessage())
        }
        try bindText(stmt: statement, position: 1, value: id.uuidString)
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW || step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
        }
        return step == SQLITE_ROW
    }

    /// Older recorders could offer Reconnect even when the first part
    /// produced no frames. No recording receipt can ever arrive for it.
    func hasEmptyFirstPart(_ continuation: MeetingContinuation) throws -> Bool {
        let id = continuation.meetingId
        guard continuation.partNumber == 2, continuation.precedingRecordingId == id,
              continuation.audioOffsetSeconds == 0, try !hasProcessedRecording(id),
              try list().first(where: { $0.id == id })?.durationSeconds == 0,
              try markdown(id: id) == nil, try transcript(id: id) == nil,
              try pendingTranscript(recordingId: id) == nil else { return false }
        return true
    }

    /// Atomically commit the new content and the recording receipt in SQLite.
    /// Sidecars are materialized afterward; until then reads use the committed
    /// snapshot. A crash between the two sidecar writes cannot duplicate a part
    /// or lose the previous note. Edits and backups flush this snapshot first.
    /// WHY: .project-docs/decisions/2026-10-20-meeting-continuations.md
    func storeProcessedRecording(
        recordingId: UUID, startedAt: Date, endedAt: Date, duration: TimeInterval,
        title: String?, markdown addition: String, transcript newTranscript: [TranscriptSegment],
        continuation: MeetingContinuation?
    ) throws -> UUID {
        let id = continuation?.meetingId ?? recordingId
        if try hasProcessedRecording(recordingId) {
            try flushPendingContent(id: id)
            _ = try updateProgress(id: id, status: .ready)
            return id
        }
        let previous = try list().first { $0.id == id }
        // Keep the logical meeting and the new recording's own receipt,
        // but omit a reconnect marker before the first actual audio.
        let continuation = try continuation.flatMap { try hasEmptyFirstPart($0) ? nil : $0 }
        let oldMarkdown = continuation == nil ? nil : try markdown(id: id)
        let oldTranscript = continuation == nil ? [] : try transcript(id: id) ?? []
        if continuation != nil, previous == nil || oldMarkdown == nil {
            throw MeetingContinuationError.missingMeeting
        }
        let markdown: String
        let transcript: [TranscriptSegment]
        let transcriptOnlyPart = addition == MeetingBYOKProcessor.transcriptOnlyMarkdown
        if let continuation, let oldMarkdown {
            let uneditedSilence = oldTranscript.isEmpty
                && oldMarkdown == MeetingBYOKProcessor.noSpeechMarkdown
            // A part stored without a notes model adds its transcript only:
            // the meeting keeps its note (or its "transcript only" note).
            markdown = newTranscript.isEmpty ? oldMarkdown : uneditedSilence ? addition
                : transcriptOnlyPart ? oldMarkdown
                : MeetingContinuationMarkdown.appending(addition, to: oldMarkdown)
            let marker = TranscriptSegment(speaker: nil,
                start: continuation.audioOffsetSeconds, end: continuation.audioOffsetSeconds,
                text: "Reconnected after \(MeetingContinuation.gapLabel(continuation.gapSeconds))")
            let shifted = newTranscript.map { segment in
                TranscriptSegment(
                    speaker: segment.speaker.map { "\($0) (part \(continuation.partNumber))" },
                    start: segment.start + continuation.audioOffsetSeconds,
                    end: segment.end + continuation.audioOffsetSeconds, text: segment.text)
            }
            transcript = oldTranscript + [marker] + shifted
        } else {
            markdown = addition
            transcript = newTranscript
        }
        let content = PendingContent(markdown: markdown, transcript: transcript)
        let encoded = String(decoding: try JSONEncoder().encode(content), as: UTF8.self)
        let meta = MeetingMetaWithLocalState(
            id: id, startedAt: continuation?.startedAt ?? startedAt, endedAt: endedAt,
            durationSeconds: Int(ceil(max(0, (continuation?.audioOffsetSeconds ?? 0) + duration))),
            title: continuation == nil ? title
                : oldMarkdown == MeetingBYOKProcessor.noSpeechMarkdown && !newTranscript.isEmpty ? title : previous?.title,
            syncStatus: previous?.syncStatus ?? .new,
            serverVersion: (previous?.serverVersion ?? 0) + 1,
            createdAt: previous?.createdAt ?? Date(), progressStatus: .ready)
        try execute("BEGIN IMMEDIATE")
        do {
            try insertOrUpdateRow(meta: meta)
            try executeBound("INSERT INTO meeting_content_commits(meeting_id, content) VALUES (?, ?) "
                + "ON CONFLICT(meeting_id) DO UPDATE SET content = excluded.content",
                values: [id.uuidString, encoded])
            try executeBound("INSERT INTO meeting_recording_receipts(recording_id, meeting_id) VALUES (?, ?)",
                values: [recordingId.uuidString, id.uuidString])
            // The note now carries the transcript; the kept copy has done its job.
            try executeBound("DELETE FROM meeting_pending_transcripts WHERE recording_id = ?",
                values: [recordingId.uuidString])
            if continuation != nil {
                // Even a silent part advances the version. Record its empty
                // change so an already-open draft remains safe to merge.
                let addition = newTranscript.isEmpty || transcriptOnlyPart ? "" : addition
                try executeBound("INSERT INTO meeting_note_additions(meeting_id, version, content) VALUES (?, ?, ?)",
                    values: [id.uuidString, String(meta.serverVersion), addition])
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        try flushPendingContent(id: id)
        return id
    }

    // MARK: - Meetings stored with their transcript only

    /// A meeting stored without a Meeting notes model: its stored transcript
    /// (every part) and times, or `nil` when it is gone, has notes, or has no
    /// transcript.
    // WHY: .project-docs/decisions/2026-11-28-meeting-transcript-without-notes-model.md
    func transcriptOnlyMeeting(id: UUID) throws -> TranscriptOnlyMeeting? {
        guard let row = try list().first(where: { $0.id == id }),
              try markdown(id: id) == MeetingBYOKProcessor.transcriptOnlyMarkdown,
              let segments = try transcript(id: id), !segments.isEmpty else { return nil }
        return TranscriptOnlyMeeting(
            transcript: segments, startedAt: row.startedAt,
            endedAt: row.endedAt ?? row.startedAt.addingTimeInterval(TimeInterval(row.durationSeconds))
        )
    }

    /// Replaces a "transcript only" note with the notes made later. `false`
    /// when the meeting is gone or no longer has the "transcript only" note,
    /// so notes made twice, or after Delete, write nothing. A title the user
    /// gave the meeting stays.
    func replaceTranscriptOnlyNote(id: UUID, markdown newMarkdown: String, title: String?) throws -> Bool {
        try flushPendingContent(id: id)
        return try withSidecarTransaction([markdownURL(for: id)]) {
            guard let row = try list().first(where: { $0.id == id }),
                  try markdown(id: id) == MeetingBYOKProcessor.transcriptOnlyMarkdown,
                  try updateRow(id: id, version: row.serverVersion + 1) else { return false }
            let stored = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if stored == nil || stored?.isEmpty == true || stored == MeetingBYOKProcessor.transcriptOnlyTitle {
                try updateTitle(id: id, title: title)
            }
            try writeMarkdown(id, markdown: newMarkdown)
            return true
        }
    }

    private struct PendingContent: Codable {
        let markdown: String
        let transcript: [TranscriptSegment]
    }

    private func pendingContent(id: UUID, byteLimit: Int? = nil) throws -> PendingContent? {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db,
            "SELECT content FROM meeting_content_commits WHERE meeting_id = ?", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: result, message: lastErrorMessage())
        }
        try bindText(stmt: statement, position: 1, value: id.uuidString)
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else {
            throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
        }
        if let byteLimit, Int(sqlite3_column_bytes(statement, 0)) > byteLimit {
            throw MeetingsStoreError.invalidRow("Content exceeds the requested preview size")
        }
        return try JSONDecoder().decode(PendingContent.self, from: Data(String(cString: raw).utf8))
    }

    private func flushPendingContent(id: UUID) throws {
        guard let pending = try pendingContent(id: id) else { return }
        try writeTranscript(id, transcript: pending.transcript)
        try writeMarkdown(id, markdown: pending.markdown)
        try executeBound("DELETE FROM meeting_content_commits WHERE meeting_id = ?", values: [id.uuidString])
    }

    private func removeProcessingReceipts(id: UUID) throws {
        try executeBound("DELETE FROM meeting_recording_receipts WHERE meeting_id = ?", values: [id.uuidString])
        try executeBound("DELETE FROM meeting_content_commits WHERE meeting_id = ?", values: [id.uuidString])
        try executeBound("DELETE FROM meeting_note_additions WHERE meeting_id = ?", values: [id.uuidString])
        try executeBound("DELETE FROM meeting_pending_transcripts WHERE meeting_id = ?", values: [id.uuidString])
    }

    private func noteAdditions(id: UUID, after version: Int) throws -> [String] {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db,
            "SELECT content FROM meeting_note_additions WHERE meeting_id = ? AND version > ? ORDER BY version",
            -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: result, message: lastErrorMessage())
        }
        try bindText(stmt: statement, position: 1, value: id.uuidString)
        try bindInt(stmt: statement, position: 2, value: version)
        var additions: [String] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return additions }
            guard step == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else {
                throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
            }
            additions.append(String(cString: raw))
        }
    }

    private func executeBound(_ sql: String, values: [String]) throws {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: result, message: lastErrorMessage())
        }
        for (index, value) in values.enumerated() {
            try bindText(stmt: statement, position: Int32(index + 1), value: value)
        }
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
        }
    }

    /// `true` once the store contains at least one row. Used by
    /// `AppDelegate` to enable the menu bar "Meetings" item.
    /// Implemented as a `COUNT(*) > 0` query so a 10k-row DB stays
    /// O(1) under SQLite's btree.
    var hasMeetings: Bool {
        let sql = "SELECT 1 FROM meetings LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    // MARK: - SQLite plumbing

    /// Opens the SQLite database at `rootDirectory/<dbFileName>`,
    /// creating the parent directory + tables + indexes if they don't
    /// exist yet. Returns the opaque handle the actor stores in `db`.
    ///
    /// `nonisolated` so the actor's `init` can call it before the
    /// serial executor exists.
    nonisolated private static func openAndBootstrap(
        rootDirectory: URL
    ) throws -> OpaquePointer {
        // Ensure root dir exists. Filesystem errors here are fatal —
        // the caller (AppDelegate) should not retry, the install is
        // broken in some way the user must resolve.
        if !FileManager.default.fileExists(atPath: rootDirectory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: rootDirectory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw MeetingsStoreError.filesystem(
                    "Could not create \(rootDirectory.path): \(error)"
                )
            }
        }

        let dbURL = rootDirectory.appendingPathComponent(databaseFileName)
        let flags = SQLITE_OPEN_READWRITE
            | SQLITE_OPEN_CREATE
            | SQLITE_OPEN_FULLMUTEX
        var dbHandle: OpaquePointer?
        let openResult = sqlite3_open_v2(dbURL.path, &dbHandle, flags, nil)
        guard openResult == SQLITE_OK, let dbHandle else {
            let msg: String
            if let dbHandle, let raw = sqlite3_errmsg(dbHandle) {
                msg = String(cString: raw)
            } else {
                msg = "open_v2 returned \(openResult)"
            }
            sqlite3_close(dbHandle)
            throw MeetingsStoreError.sqliteOpenFailed(code: openResult, message: msg)
        }

        try executeRaw(db: dbHandle, sql: """
            CREATE TABLE IF NOT EXISTS meetings (
                id TEXT PRIMARY KEY,
                started_at INTEGER NOT NULL,
                ended_at INTEGER NOT NULL,
                duration_s INTEGER NOT NULL,
                title TEXT,
                sync_status TEXT NOT NULL CHECK (sync_status IN ('new', 'read', 'pending_sync', 'failed')),
                server_version INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (strftime('%s','now')),
                progress_status TEXT NOT NULL DEFAULT 'ready',
                status_updated_at INTEGER NOT NULL DEFAULT (strftime('%s','now')),
                failure_reason TEXT
            )
            """)
        try ensureColumn(
            db: dbHandle,
            name: "progress_status",
            declaration: "TEXT NOT NULL DEFAULT 'ready'"
        )
        try ensureColumn(
            db: dbHandle,
            name: "status_updated_at",
            declaration: "INTEGER NOT NULL DEFAULT 0"
        )
        try ensureColumn(db: dbHandle, name: "failure_reason", declaration: "TEXT")
        try executeRaw(db: dbHandle, sql: """
            CREATE INDEX IF NOT EXISTS idx_meetings_created_at
            ON meetings(created_at DESC)
            """)

        try executeRaw(db: dbHandle, sql: """
            CREATE TABLE IF NOT EXISTS meeting_recording_receipts (
                recording_id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL
            )
            """)
        try executeRaw(db: dbHandle, sql: """
            CREATE TABLE IF NOT EXISTS meeting_content_commits (
                meeting_id TEXT PRIMARY KEY, content TEXT NOT NULL
            )
            """)
        // A transcript whose note is not written yet: kept so a failed notes
        // model never costs the user the transcription they already paid for.
        // WHY: .project-docs/decisions/2026-11-19-meeting-transcript-kept.md
        try executeRaw(db: dbHandle, sql: """
            CREATE TABLE IF NOT EXISTS meeting_pending_transcripts (
                recording_id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL, content TEXT NOT NULL
            )
            """)
        try executeRaw(db: dbHandle, sql: """
            CREATE TABLE IF NOT EXISTS meeting_note_additions (
                meeting_id TEXT NOT NULL, version INTEGER NOT NULL, content TEXT NOT NULL,
                PRIMARY KEY(meeting_id, version)
            )
            """)
        return dbHandle
    }

    nonisolated private static func executeRaw(
        db: OpaquePointer,
        sql: String
    ) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorPointer)
        if result != SQLITE_OK {
            let message: String
            if let errorPointer {
                message = String(cString: errorPointer)
                sqlite3_free(errorPointer)
            } else if let raw = sqlite3_errmsg(db) {
                message = String(cString: raw)
            } else {
                message = "unknown sqlite error"
            }
            throw MeetingsStoreError.sqliteStepFailed(code: result, message: message)
        }
    }

    nonisolated private static func ensureColumn(
        db: OpaquePointer,
        name: String,
        declaration: String
    ) throws {
        var stmt: OpaquePointer?
        let result = sqlite3_prepare_v2(db, "PRAGMA table_info(meetings)", -1, &stmt, nil)
        guard result == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: result,
                message: String(cString: sqlite3_errmsg(db))
            )
        }
        defer { sqlite3_finalize(stmt) }
        var exists = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let raw = sqlite3_column_text(stmt, 1), String(cString: raw) == name {
                exists = true
                break
            }
        }
        if !exists {
            try executeRaw(db: db, sql: "ALTER TABLE meetings ADD COLUMN \(name) \(declaration)")
        }
    }

    private func insertOrIgnoreRow(meta: MeetingMetaWithLocalState) throws {
        try insertOrUpdateRow(meta: meta)
    }

    private func insertOrUpdateRow(meta: MeetingMetaWithLocalState) throws {
        let sql = """
            INSERT INTO meetings
            (id, started_at, ended_at, duration_s, title, sync_status, server_version, created_at,
             progress_status, status_updated_at, failure_reason)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                started_at = excluded.started_at,
                ended_at = excluded.ended_at,
                duration_s = excluded.duration_s,
                title = COALESCE(excluded.title, meetings.title),
                server_version = excluded.server_version,
                progress_status = excluded.progress_status,
                status_updated_at = excluded.status_updated_at,
                failure_reason = excluded.failure_reason
            """
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }

        try bindText(stmt: stmt, position: 1, value: meta.id.uuidString)
        try bindInt(stmt: stmt, position: 2, value: Int(meta.startedAt.timeIntervalSince1970))
        // ended_at NOT NULL in the schema — when the finalize result
        // does not carry one (still in progress) we fall back to
        // started_at so the row stays valid. Finalize always sets
        // ended_at by the time a row is written, so in practice this
        // fallback should never fire.
        let endedSeconds = Int((meta.endedAt ?? meta.startedAt).timeIntervalSince1970)
        try bindInt(stmt: stmt, position: 3, value: endedSeconds)
        try bindInt(stmt: stmt, position: 4, value: meta.durationSeconds)
        try bindNullableText(stmt: stmt, position: 5, value: meta.title)
        try bindText(stmt: stmt, position: 6, value: meta.syncStatus.rawValue)
        try bindInt(stmt: stmt, position: 7, value: meta.serverVersion)
        try bindInt(stmt: stmt, position: 8, value: Int(meta.createdAt.timeIntervalSince1970))
        try bindText(stmt: stmt, position: 9, value: meta.progressStatus.rawValue)
        try bindInt(stmt: stmt, position: 10, value: Int(meta.statusUpdatedAt.timeIntervalSince1970))
        try bindNullableText(stmt: stmt, position: 11, value: meta.failureReason)

        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(
                code: step,
                message: lastErrorMessage()
            )
        }
    }

    /// `false` when no row has this id.
    private func updateRow(id: UUID, version: Int) throws -> Bool {
        let sql = "UPDATE meetings SET server_version = ? WHERE id = ?"
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(
                code: prepareResult,
                message: lastErrorMessage()
            )
        }
        try bindInt(stmt: stmt, position: 1, value: version)
        try bindText(stmt: stmt, position: 2, value: id.uuidString)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(
                code: step,
                message: lastErrorMessage()
            )
        }
        return sqlite3_changes(db) > 0
    }

    private func deleteRow(id: UUID) throws {
        let sql = "DELETE FROM meetings WHERE id = ?"
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: prepareResult, message: lastErrorMessage())
        }
        try bindText(stmt: stmt, position: 1, value: id.uuidString)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MeetingsStoreError.sqliteStepFailed(code: step, message: lastErrorMessage())
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else {
            throw MeetingsStoreError.sqliteStepFailed(code: SQLITE_MISUSE, message: "no db handle")
        }
        try Self.executeRaw(db: db, sql: sql)
    }

    private func decodeRow(stmt: OpaquePointer?, identifyNoSpeech: Bool) throws -> MeetingMetaWithLocalState {
        guard let stmt else {
            throw MeetingsStoreError.invalidRow("nil stmt")
        }
        guard let idRaw = sqlite3_column_text(stmt, 0) else {
            throw MeetingsStoreError.invalidRow("id column null")
        }
        let idString = String(cString: idRaw)
        guard let id = UUID(uuidString: idString) else {
            throw MeetingsStoreError.invalidRow("id column not a UUID: \(idString)")
        }

        let startedAt = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 1)))
        let endedAtRaw = sqlite3_column_int64(stmt, 2)
        // Schema requires NOT NULL on ended_at — we always have one in
        // practice. Keep the column nullable on the Swift side so a
        // future schema migration can drop the NOT NULL without
        // breaking call sites.
        let endedAt: Date? = endedAtRaw == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(endedAtRaw))
        let durationSeconds = Int(sqlite3_column_int64(stmt, 3))
        let title: String?
        if let titleRaw = sqlite3_column_text(stmt, 4) {
            title = String(cString: titleRaw)
        } else {
            title = nil
        }

        guard let statusRaw = sqlite3_column_text(stmt, 5) else {
            throw MeetingsStoreError.invalidRow("sync_status column null")
        }
        let statusString = String(cString: statusRaw)
        guard let syncStatus = MeetingSyncStatus(rawValue: statusString) else {
            throw MeetingsStoreError.invalidRow("sync_status not in CHECK set: \(statusString)")
        }
        let serverVersion = Int(sqlite3_column_int64(stmt, 6))
        let createdAt = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 7)))
        let progressRaw = sqlite3_column_text(stmt, 8).map { String(cString: $0) }
            ?? MeetingProgressStatus.ready.rawValue
        let progressStatus = MeetingProgressStatus(rawValue: progressRaw) ?? .ready
        let statusUpdatedAt = Date(
            timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 9))
        )
        let failureReason = sqlite3_column_text(stmt, 10).map { String(cString: $0) }

        return MeetingMetaWithLocalState(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: durationSeconds,
            title: title,
            syncStatus: syncStatus,
            serverVersion: serverVersion,
            createdAt: createdAt,
            progressStatus: progressStatus,
            statusUpdatedAt: statusUpdatedAt,
            failureReason: failureReason,
            isNoSpeech: identifyNoSpeech && progressRaw == MeetingProgressStatus.ready.rawValue
                && title == MeetingBYOKProcessor.noSpeechTitle && hasNoSpeechContent(id: id)
        )
    }

    private func bindText(stmt: OpaquePointer?, position: Int32, value: String) throws {
        // SQLITE_TRANSIENT (`-1`) tells SQLite to copy the buffer; the
        // Swift String backing memory may be released before the
        // statement steps.
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let result = sqlite3_bind_text(stmt, position, value, -1, SQLITE_TRANSIENT)
        if result != SQLITE_OK {
            throw MeetingsStoreError.sqliteBindFailed(
                code: result,
                message: lastErrorMessage()
            )
        }
    }

    private func bindNullableText(stmt: OpaquePointer?, position: Int32, value: String?) throws {
        if let value {
            try bindText(stmt: stmt, position: position, value: value)
        } else {
            let result = sqlite3_bind_null(stmt, position)
            if result != SQLITE_OK {
                throw MeetingsStoreError.sqliteBindFailed(
                    code: result,
                    message: lastErrorMessage()
                )
            }
        }
    }

    private func bindInt(stmt: OpaquePointer?, position: Int32, value: Int) throws {
        let result = sqlite3_bind_int64(stmt, position, Int64(value))
        if result != SQLITE_OK {
            throw MeetingsStoreError.sqliteBindFailed(
                code: result,
                message: lastErrorMessage()
            )
        }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "no db handle" }
        if let raw = sqlite3_errmsg(db) {
            return String(cString: raw)
        }
        return "unknown sqlite error"
    }

    // MARK: - Markdown filesystem

    private func markdownURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).md")
    }

    private func transcriptURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString)-transcript.json")
    }

    /// Removes `<uuid>-transcript.json`, then `<uuid>.md`. A missing file is
    /// fine. The first other failure stops it, so the note goes last and a
    /// delete that fails on a file keeps the note.
    private func removeSidecars(of id: UUID) throws {
        for url in [transcriptURL(for: id), markdownURL(for: id)] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw MeetingsStoreError.filesystem(
                    "Could not remove \(url.lastPathComponent): \(error)"
                )
            }
        }
    }

    // MARK: - Complete-artifact backup export

    /// Coherent, immutable export of the catalog and its sidecars for the
    /// encrypted artifact backup.
    ///
    /// WHY this lives in the store: the database rows and the `<uuid>.md` /
    /// `<uuid>-transcript.json` files are two halves of one meeting, and
    /// SQLite's snapshot mechanism knows nothing about the files. Running
    /// inside the actor is the barrier — no insert, note update, title change
    /// or delete can interleave — so the `VACUUM INTO` copy and the sidecars
    /// copied right after describe the same state. Copying the live
    /// `meetings.sqlite` byte-for-byte would instead capture whatever
    /// transaction happened to be open.
    ///
    /// The exported copy is verified with `PRAGMA integrity_check` before it
    /// is handed back, so a damaged snapshot fails the backup instead of
    /// becoming an unusable "successful" one.
    /// WHY: .project-docs/decisions/2026-10-19-config-backup.md
    func exportArtifactGeneration(into directory: URL) async throws -> [ArtifactExportedFile] {
        guard let db, isOpen else {
            throw MeetingsStoreError.filesystem("meetings store is closed")
        }
        for row in try list() { try flushPendingContent(id: row.id) }
        let manager = FileManager.default
        let databaseDirectory = directory.appendingPathComponent("db", isDirectory: true)
        let notesDirectory = directory.appendingPathComponent("notes", isDirectory: true)
        for folder in [databaseDirectory, notesDirectory] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        }
        let snapshot = databaseDirectory.appendingPathComponent(Self.databaseFileName)
        if manager.fileExists(atPath: snapshot.path) {
            try manager.removeItem(at: snapshot)
        }
        let quoted = snapshot.path.replacingOccurrences(of: "'", with: "''")
        try Self.executeRaw(db: db, sql: "VACUUM INTO '\(quoted)'")
        try Self.verifyIntegrity(of: snapshot)
        var files = [ArtifactExportedFile(relativePath: "db/" + Self.databaseFileName, url: snapshot)]

        // The rows come from the same actor-isolated state as the snapshot, so
        // the sidecars copied below belong to exactly those rows. A meeting
        // that never produced a note (a failed one, for instance) has no file;
        // a READY meeting without its note is a damaged profile, and a backup
        // that quietly dropped it would restore a row with no content.
        for row in try list() {
            let id = row.id
            if row.progressStatus == .ready,
               !manager.fileExists(atPath: markdownURL(for: id).path) {
                throw ArtifactBackupError.requiredFileMissing("\(id.uuidString).md")
            }
            for source in [markdownURL(for: id), transcriptURL(for: id)] {
                guard manager.fileExists(atPath: source.path) else { continue }
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw MeetingsStoreError.filesystem("unexpected sidecar at \(source.lastPathComponent)")
                }
                let destination = notesDirectory.appendingPathComponent(source.lastPathComponent)
                if manager.fileExists(atPath: destination.path) {
                    try manager.removeItem(at: destination)
                }
                try manager.copyItem(at: source, to: destination)
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                files.append(ArtifactExportedFile(relativePath: "notes/" + source.lastPathComponent,
                                                  url: destination))
            }
        }
        return files
    }

    nonisolated private static func verifyIntegrity(of database: URL) throws {
        var handle: OpaquePointer?
        let open = sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard open == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw MeetingsStoreError.sqliteOpenFailed(code: open, message: "export snapshot")
        }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, "PRAGMA integrity_check", -1, &stmt, nil)
        guard prepared == SQLITE_OK else {
            throw MeetingsStoreError.sqlitePrepareFailed(code: prepared, message: "integrity_check")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let raw = sqlite3_column_text(stmt, 0),
              String(cString: raw) == "ok" else {
            throw MeetingsStoreError.invalidRow("meetings export failed its integrity check")
        }
    }

    private func writeMarkdown(_ id: UUID, markdown: String) throws {
        let target = markdownURL(for: id)
        let data = Data(markdown.utf8)
        do {
            try data.write(to: target, options: [.atomic])
        } catch {
            throw MeetingsStoreError.filesystem(
                "Could not write markdown for \(id.uuidString): \(error)"
            )
        }
    }

    private func writeTranscript(
        _ id: UUID,
        transcript: [TranscriptSegment]
    ) throws {
        let target = transcriptURL(for: id)
        do {
            let data = try JSONEncoder().encode(transcript)
            try data.write(to: target, options: [.atomic])
        } catch {
            throw MeetingsStoreError.filesystem(
                "Could not write transcript for \(id.uuidString): \(error)"
            )
        }
    }
}
