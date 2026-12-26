import Foundation

/// To-do rules shared by the app's PlannerStore and `whytap todo`. While the
/// app runs it is the only writer (through the helper socket); the helper
/// edits the file itself only when that socket is unreachable. Both hold the
/// same advisory lock around read-modify-write, and the app adopts newer file
/// contents before every save, so neither side overwrites the other.
// WHY: .project-docs/decisions/2026-11-03-todo-helper.md
public enum PlannerTodoFile {
    public static let maxTitleLength = 500
    public static let maxTasks = 10_000
    public static let maxBatch = 100
    static let maxFileSize = 8 * 1024 * 1024

    /// The production archive. Beta and source builds share it, like PlannerStore.shared.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekey/Planner/planner-v1.json")
    }

    public struct Failure: Error, Equatable {
        public let code: String
        public let message: String
        public init(_ code: String, _ message: String) { self.code = code; self.message = message }
        public var response: AppControlResponse { .failure(code, message) }
    }

    public struct Planned: Equatable {
        public let id: UUID
        public let title: String
        /// False when an active sibling already has this title (a retry or a duplicate line).
        public let isNew: Bool
        public var parentID: UUID? = nil
    }

    /// One line per title: inner line breaks become spaces, outer whitespace is trimmed.
    public static func normalizedTitle(_ raw: String) -> String {
        raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Validates the whole batch before anything is written: one bad title rejects all.
    public static func validatedTitles(_ raw: [String]) throws -> [String] {
        guard (1...maxBatch).contains(raw.count) else {
            throw Failure("invalid_arguments", "Provide 1–\(maxBatch) task titles.")
        }
        return try raw.enumerated().map { index, title in
            let title = normalizedTitle(title)
            guard !title.isEmpty else { throw Failure("empty_title", "Task \(index + 1) is empty.") }
            guard title.count <= maxTitleLength else {
                throw Failure("title_too_long", "Task \(index + 1) has \(title.count) characters; the limit is \(maxTitleLength). Nothing was added.")
            }
            return title
        }
    }

    public static func result(_ planned: [Planned], delivery: String, nodes: [TodoNode]) -> AppControlValue {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return .object([
            "delivery": .string(delivery),
            "added": .int(planned.filter(\.isNew).count),
            "existing": .int(planned.filter { !$0.isNew }.count),
            "activeCount": .int(nodes.filter { !$0.completed }.count),
            "tasks": .array(planned.map { item in
                var row = byID[item.id].map(taskValue) ?? [:]
                row["result"] = .string(item.isNew ? "added" : "existing")
                row["status"] = byID[item.id]?.status.map(AppControlValue.string) ?? .null
                return .object(row)
            })
        ])
    }

    public static func updated(_ id: UUID, delivery: String, nodes: [TodoNode]) -> AppControlValue {
        var task = nodes.first { $0.id == id }.map(taskValue) ?? [:]
        task["status"] = nodes.first { $0.id == id }?.status.map(AppControlValue.string) ?? .null
        return .object([
            "delivery": .string(delivery),
            "activeCount": .int(nodes.filter { !$0.completed }.count),
            "task": .object(task),
            "affected": .int(1 + TodoTree.descendants(of: id, in: nodes).count)
        ])
    }

    /// Depth-first tree; completed tasks only with includeCompleted.
    public static func listing(_ nodes: [TodoNode], includeCompleted: Bool, delivery: String, projects: [String] = []) -> AppControlValue {
        let shown = TodoTree.ordered(nodes) { includeCompleted || !$0.completed }
        return .object([
            "delivery": .string(delivery),
            "activeCount": .int(nodes.filter { !$0.completed }.count),
            "projects": .array(projects.map(AppControlValue.string)),
            "tasks": .array(shown.map { entry in
                var row = taskValue(entry.node)
                row["depth"] = .int(entry.depth)
                row["status"] = entry.node.status.map(AppControlValue.string) ?? .null
                row["children"] = .int(nodes.filter { $0.parentID == entry.node.id && (includeCompleted || !$0.completed) }.count)
                return .object(row)
            })
        ])
    }

    private static func taskValue(_ node: TodoNode) -> [String: AppControlValue] {
        var row: [String: AppControlValue] = [
            "id": .string(node.id.uuidString), "title": .string(node.title), "completed": .bool(node.completed),
            "createdAt": .string(ISO8601DateFormatter().string(from: node.createdAt)),
            "project": node.project.map(AppControlValue.string) ?? .null,
            "parentID": node.parentID.map { .string($0.uuidString) } ?? .null
        ]
        // Only tasks that have details carry the key, so plain tasks read as before.
        if let details = node.details { row["details"] = detailsValue(details) }
        if let id = node.dashID {
            row["dashID"] = .string(id)
            row["dashLink"] = .string(DashLink.board(id, taskID: node.id).string)
        }
        if node.handoff != nil { row["handoffLink"] = .string(DashLink.task(node.id).string) }
        return row
    }

    /// An exact link can address a completed task too. Never fall back to
    /// listing other tasks, or cross from a personal board to a model report.
    static func linkedTask(_ link: DashLink, in nodes: [TodoNode]) throws -> AppControlValue {
        let missing = Failure("not_found", "This task link is no longer available.")
        switch link {
        case .task(let key):
            guard let task = nodes.first(where: { $0.id == key }), let handoff = task.handoff else { throw missing }
            // A shared document link must not grant access to the feedback inbox.
            var body = handoff.value.object ?? [:]
            if handoff.author?.provider == .inbox { body.removeValue(forKey: "author") }
            return .object(["id": .string(key.uuidString), "title": .string(task.title),
                            "handoffLink": .string(link.string), "handoff": .object(body)])
        case .board(let id, let key):
            guard let key, let task = nodes.first(where: { $0.id == key }), task.dashID == id else { throw missing }
            return .object(["id": .string(key.uuidString), "title": .string(task.title),
                            "dashLink": .string(link.string), "dashID": .string(id)])
        }
    }

    /// A replacement file can have a different author. Each sent batch belongs
    /// to the inbox to which it was addressed, even after a revision.
    static func feedbackInbox(_ id: UUID, inboxID: UUID, in nodes: [TodoNode]) throws -> [AppControlValue] {
        let missing = Failure("not_found", "This feedback inbox is unavailable.")
        guard let task = nodes.first(where: { $0.id == id }), let file = task.handoff else { throw missing }
        func matches(_ author: HandoffAuthor?) -> Bool {
            author?.provider == .inbox && author?.sessionID == inboxID
        }
        let sent = (task.feedback ?? []).filter {
            matches($0.author) && ($0.state == .queued || $0.state == .replied)
        }
        guard !sent.isEmpty || matches(file.author) else { throw missing }
        return sent.map { batch in
            let comments: [AppControlValue] = batch.comments.map { comment in
                var fields: [String: AppControlValue] = ["text": .string(comment.text)]
                if let quote = comment.quote { fields["quote"] = .string(quote) }
                return .object(fields)
            }
            var fields: [String: AppControlValue] = [
                "batchID": .string(batch.id.uuidString), "revision": .string(batch.revision),
                "state": .string(batch.state.rawValue), "comments": .array(comments)
            ]
            if let reply = batch.reply { fields["reply"] = .string(reply) }
            return .object(fields)
        }
    }

    private static func detailsValue(_ details: TodoDetails) -> AppControlValue {
        var object: [String: AppControlValue] = [:]
        if let value = details.source { object["source"] = .string(value) }
        if let value = details.from { object["from"] = .string(value) }
        if let value = details.link { object["link"] = .string(value) }
        if let value = details.ref { object["ref"] = .string(value) }
        if let value = details.summary { object["summary"] = .string(value) }
        if !details.log.isEmpty {
            object["log"] = .array(details.log.map { entry in
                var line: [String: AppControlValue] = [
                    "at": .string(ISO8601DateFormatter().string(from: entry.at)), "text": .string(entry.text)
                ]
                if let value = entry.source { line["source"] = .string(value) }
                if let value = entry.from { line["from"] = .string(value) }
                return .object(line)
            })
        }
        return .object(object)
    }

    /// Exclusive advisory lock on `<archive>.lock` beside the archive.
    public static func withLock<T>(for url: URL, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("unavailable", "Couldn’t open the task lock file.") }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else { throw Failure("busy", "The task list is being saved. Retry in a moment.") }
            usleep(10_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    // MARK: - Data protection

    /// Readable after the first unlock since startup, also while the screen is
    /// locked, so agents can use To-do on a locked Mac. This is the system
    /// default for new files; app builds up to 2.2.22 saved with CompleteUnlessOpen,
    /// which nobody can open while the screen is locked.
    // WHY: .project-docs/decisions/2026-11-04-todo-locked-screen.md
    public static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    /// Moves an archive saved under a stricter class to the class above. Call it
    /// after a successful read: the file was readable, so the Mac is unlocked.
    public static func relaxProtection(at url: URL) {
        let manager = FileManager.default
        guard let current = (try? manager.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType,
              current == .complete || current == .completeUnlessOpen else { return }
        try? manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
    }

    // MARK: - Direct file access while Whytap is not running

    /// Applies a request straight to the archive while Whytap is closed. Fields
    /// the helper does not know are kept; the file is read back to confirm.
    public static func applyOffline(_ request: TodoRequest, at url: URL, now: Date = Date()) throws -> AppControlValue {
        try withLock(for: url, timeout: 2) {
            var archive = try readRaw(url)
            var rows = archive["tasks"] as! [[String: Any]]
            let before = nodes(rows)
            var after = before
            let projects = archive["projects"] as? [String]
            let reply = try request.apply(to: &after, now: now, projects: projects ?? [])
            guard after != before else { return reply("file") }
            let byID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            rows = try rows.compactMap { row in
                guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)), let node = byID[id] else { return nil }
                return try merged(row, node)
            }
            let known = Set(before.map(\.id))
            rows += try after.filter { !known.contains($0.id) }.map { try merged([:], $0) }
            archive["tasks"] = rows
            archive["projects"] = TodoTree.projects(projects, including: after)
            let data = try JSONSerialization.data(withJSONObject: archive)
            guard data.count <= maxFileSize else {
                throw Failure("too_many_tasks", "The task file would exceed its size limit. Nothing was changed.")
            }
            // The edited bytes must still load in the app before they replace the file.
            guard isValidArchive(data) else { throw unreadable }
            try data.write(to: url, options: writeOptions)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            guard nodes(try readRaw(url)["tasks"] as! [[String: Any]]) == after else {
                throw Failure("unconfirmed", "The task file did not contain the change after saving.")
            }
            return reply("file")
        }
    }

    /// Flat batch while Whytap is closed (kept for scripts and tests).
    public static func addOffline(_ titles: [String], to url: URL, now: Date = Date()) throws -> AppControlValue {
        try applyOffline(TodoRequest("todo_add", ["titles": .array(titles.map(AppControlValue.string))]), at: url, now: now)
    }

    public static func listOffline(at url: URL, includeCompleted: Bool) throws -> AppControlValue {
        try applyOffline(.list(includeCompleted: includeCompleted), at: url)
    }

    static func nodes(_ rows: [[String: Any]]) -> [TodoNode] {
        rows.compactMap { row in
            guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)), let title = row["title"] as? String,
                  let completed = row["completed"] as? Bool, let created = row["createdAt"] as? Double else { return nil }
            return TodoNode(id: id, title: title, completed: completed, createdAt: Date(timeIntervalSinceReferenceDate: created),
                            completedAt: (row["completedAt"] as? Double).map(Date.init(timeIntervalSinceReferenceDate:)),
                            parentID: (row["parentID"] as? String).flatMap(UUID.init(uuidString:)),
                            status: row["status"] as? String,
                            details: decodedObject(row["details"]), project: row["project"] as? String,
                            dashID: row["dashID"] as? String, handoff: decodedObject(row["handoff"]),
                            feedback: decodedObject(row["feedback"]))
        }
    }

    /// The object types have already been validated when reading the archive.
    private static func decodedObject<T: Decodable>(_ value: Any?) -> T? {
        guard let object = value, object is [String: Any] || object is [Any],
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Writes the node's fields into its JSON object, leaving other keys as they were.
    private static func merged(_ row: [String: Any], _ node: TodoNode) throws -> [String: Any] {
        var row = row
        let previous = nodes([row]).first
        row["id"] = node.id.uuidString
        row["title"] = node.title
        row["completed"] = node.completed
        // Unchanged dates keep their exact stored number.
        if previous?.createdAt != node.createdAt { row["createdAt"] = node.createdAt.timeIntervalSinceReferenceDate }
        if node.completedAt == nil { row.removeValue(forKey: "completedAt") }
        else if previous?.completedAt != node.completedAt { row["completedAt"] = node.completedAt!.timeIntervalSinceReferenceDate }
        if let parent = node.parentID { row["parentID"] = parent.uuidString } else { row.removeValue(forKey: "parentID") }
        row["project"] = node.project
        row["dashID"] = node.dashID
        if previous?.handoff != node.handoff {
            row["handoff"] = try node.handoff.map {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
            }
        }
        if previous?.feedback != node.feedback {
            row["feedback"] = try node.feedback.map {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
            }
        }
        if let status = node.status { row["status"] = status } else { row.removeValue(forKey: "status") }
        // Unchanged details keep their stored object, with its exact numbers.
        if previous?.details != node.details {
            if let details = node.details, let data = try? JSONEncoder().encode(details),
               let object = try? JSONSerialization.jsonObject(with: data) {
                row["details"] = object
            } else { row.removeValue(forKey: "details") }
        }
        return row
    }

    /// The archive as JSON objects, only after it passes the same validation
    /// PlannerStore.decodeArchive applies. A missing file is an empty archive;
    /// an invalid one is never written.
    static func readRaw(_ url: URL) throws -> [String: Any] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ["version": 1, "tasks": [[String: Any]](), "events": [[String: Any]]()]
        } catch { throw unreadable }
        relaxProtection(at: url)
        guard isValidArchive(data),
              let archive = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              archive["tasks"] is [[String: Any]] else { throw unreadable }
        return archive
    }

    // MARK: - Archive validation shared with PlannerStore

    /// The archive shape PlannerStore loads, field for field: the same
    /// synthesized Codable decoding (required keys, Date as seconds since 2001,
    /// URL from string) and the same limits. PlannerStore.decodeArchive calls
    /// this, so the helper never edits a file the app would refuse.
    private struct ArchiveShape: Decodable {
        struct Task: Decodable {
            var id: UUID
            var title: String
            var completed: Bool
            var createdAt: Date
            var completedAt: Date?
            var parentID: UUID?
            var project: String?
            var dashID: String?
            var handoff: TodoHandoff?
            var feedback: [HandoffBatch]?
            var status: String?
            var details: TodoDetails?
        }
        struct Event: Decodable {
            var id: UUID
            var title: String
            var start: Date
            var end: Date
            var allDay: Bool
            var location: String
            var notes: String
            var meetingURL: URL?
            var timeZoneIdentifier: String
        }
        var version: Int
        var projects: [String]?
        var tasks: [Task]
        var events: [Event]
    }

    public static func isValidArchive(_ data: Data) -> Bool {
        guard data.count <= maxFileSize, let archive = try? JSONDecoder().decode(ArchiveShape.self, from: data),
              archive.version == 1, archive.tasks.count <= maxTasks, archive.events.count <= maxTasks,
              Set(archive.tasks.map(\.id)).count == archive.tasks.count,
              Set(archive.events.map(\.id)).count == archive.events.count else { return false }
        let projects = archive.projects ?? []
        let names = Set(projects)
        guard Set(projects.map { $0.lowercased() }).count == projects.count,
              projects.allSatisfy({ isValidTitle($0) && normalizedTitle($0) == $0 }),
              archive.tasks.allSatisfy({ $0.project.map(names.contains) ?? true }) else { return false }
        let nodes = archive.tasks.map {
            TodoNode(id: $0.id, title: $0.title, completed: $0.completed, createdAt: $0.createdAt,
                     completedAt: $0.completedAt, parentID: $0.parentID, status: $0.status, details: $0.details,
                     project: $0.project, dashID: $0.dashID, handoff: $0.handoff, feedback: $0.feedback)
        }
        guard TodoTree.isValid(nodes) else { return false }
        return archive.tasks.allSatisfy {
            isValidTitle($0.title) && $0.createdAt.timeIntervalSince1970.isFinite
                && ($0.completedAt?.timeIntervalSince1970.isFinite ?? true)
        } && archive.events.allSatisfy {
            isValidTitle($0.title) && $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite
                && $0.end > $0.start && $0.location.count <= 2000 && $0.notes.count <= 20_000
                && ($0.meetingURL == nil || safeMeetingURL($0.meetingURL?.absoluteString) != nil)
        }
    }

    public static func isValidTitle(_ title: String) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= maxTitleLength
    }

    /// https with a host and no credentials.
    public static func safeMeetingURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static var unreadable: Failure {
        Failure("planner_unreadable", "The task file can’t be read safely, so it was left unchanged. Open Tasks in Whytap and use Retry, or restore a backup.")
    }
}
