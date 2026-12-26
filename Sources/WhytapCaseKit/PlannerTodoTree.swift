import Foundation

/// To-do as a tree, shared by PlannerStore and `whytap todo`/MCP: a task can be
/// a folder of subtasks (parentID), carries an optional one-line status, and
/// closing it closes every open descendant. Reopening restores the subtree it
/// closed and reopens closed ancestors so the task is visible again.
// WHY: .project-docs/decisions/2026-11-03-todo-tree.md
public struct TodoNode: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var completed: Bool
    public var createdAt: Date
    public var completedAt: Date?
    public var parentID: UUID?
    public var project: String?
    /// Local board identity only. The content stays in the Dash folder.
    public var dashID: String?
    public var handoff: TodoHandoff?
    /// Private to this task, including previous versions of its file.
    public var feedback: [HandoffBatch]?
    public var status: String?
    /// What a connector or an agent recorded about the task; nil for a plain task.
    public var details: TodoDetails?

    public init(id: UUID = UUID(), title: String, completed: Bool = false, createdAt: Date = Date(),
                completedAt: Date? = nil, parentID: UUID? = nil, status: String? = nil, details: TodoDetails? = nil,
                project: String? = nil, dashID: String? = nil, handoff: TodoHandoff? = nil,
                feedback: [HandoffBatch]? = nil) {
        self.id = id; self.title = title; self.completed = completed; self.createdAt = createdAt
        self.project = project
        self.dashID = dashID
        self.handoff = handoff
        self.feedback = feedback
        self.completedAt = completedAt; self.parentID = parentID; self.status = status; self.details = details
    }
}

/// Where a task came from and what happened to it: filled by connectors and
/// agents, shown when the row is opened. Every field is optional and a value
/// with nothing in it is stored as no details at all, so plain tasks keep
/// their exact shape in the file.
// WHY: .project-docs/decisions/2026-11-30-smart-todo.md
public struct TodoDetails: Equatable, Sendable, Codable {
    public static let maxSourceLength = 60
    public static let maxFromLength = 120
    public static let maxRefLength = 200
    public static let maxSummaryLength = 1000
    public static let maxLinkLength = 2000
    /// A longer thread is another task, so the history stays short.
    public static let maxLog = 12

    /// The connector's name, for example "Gmail".
    public var source: String?
    /// The person it is from.
    public var from: String?
    /// The original (the email, the message, the issue): https only.
    public var link: String?
    /// The connector's own stable id; the same source and ref is never added twice.
    public var ref: String?
    public var summary: String?
    public var log: [TodoLogEntry]

    public init(source: String? = nil, from: String? = nil, link: String? = nil, ref: String? = nil,
                summary: String? = nil, log: [TodoLogEntry] = []) {
        self.source = source; self.from = from; self.link = link; self.ref = ref
        self.summary = summary; self.log = log
    }

    public var isEmpty: Bool {
        source == nil && from == nil && link == nil && ref == nil && summary == nil && log.isEmpty
    }

    private enum CodingKeys: String, CodingKey { case source, from, link, ref, summary, log }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        from = try values.decodeIfPresent(String.self, forKey: .from)
        link = try values.decodeIfPresent(String.self, forKey: .link)
        ref = try values.decodeIfPresent(String.self, forKey: .ref)
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
        log = try values.decodeIfPresent([TodoLogEntry].self, forKey: .log) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(source, forKey: .source)
        try values.encodeIfPresent(from, forKey: .from)
        try values.encodeIfPresent(link, forKey: .link)
        try values.encodeIfPresent(ref, forKey: .ref)
        try values.encodeIfPresent(summary, forKey: .summary)
        if !log.isEmpty { try values.encode(log, forKey: .log) }
    }

    /// One non-empty line within its limit, or absent.
    static func isLine(_ value: String?, max: Int) -> Bool {
        guard let value else { return true }
        return !value.isEmpty && value.count <= max && PlannerTodoFile.normalizedTitle(value) == value
    }

    var isValid: Bool {
        !isEmpty && Self.isLine(source, max: Self.maxSourceLength) && Self.isLine(from, max: Self.maxFromLength)
            && Self.isLine(ref, max: Self.maxRefLength) && Self.isLine(summary, max: Self.maxSummaryLength)
            && (link.map { $0.count <= Self.maxLinkLength && PlannerTodoFile.safeMeetingURL($0) != nil } ?? true)
            && log.count <= Self.maxLog && log.allSatisfy(\.isValid)
    }
}

/// One line of a task's history: what came in or what was done, and when.
public struct TodoLogEntry: Equatable, Sendable, Codable {
    public var at: Date
    public var text: String
    public var source: String?
    public var from: String?

    public init(at: Date, text: String, source: String? = nil, from: String? = nil) {
        self.at = at; self.text = text; self.source = source; self.from = from
    }

    var isValid: Bool {
        at.timeIntervalSince1970.isFinite && TodoDetails.isLine(text, max: TodoTree.maxStatusLength)
            && TodoDetails.isLine(source, max: TodoDetails.maxSourceLength)
            && TodoDetails.isLine(from, max: TodoDetails.maxFromLength)
    }
}

/// One requested task with its subtasks.
public struct TodoItem: Equatable, Sendable {
    public var title: String
    public var status: String?
    public var children: [TodoItem]
    /// Source, sender, link, ref and summary for a task a connector found.
    public var details: TodoDetails?
    /// The first line of the task's history, stamped when the task is added.
    public var note: String?
    public init(title: String, status: String? = nil, children: [TodoItem] = [],
                details: TodoDetails? = nil, note: String? = nil) {
        self.title = title; self.status = status; self.children = children
        self.details = details; self.note = note
    }
}

public enum TodoChange<T: Equatable & Sendable>: Equatable, Sendable {
    case keep
    case set(T)
}

public enum TodoTree {
    /// Levels including the top one; keeps the narrow island readable.
    public static let maxDepth = 5
    public static let maxStatusLength = 300

    // MARK: Validation

    /// Parents exist, no cycles, depth within maxDepth, statuses within limits.
    public static func isValid(_ nodes: [TodoNode]) -> Bool {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return nodes.allSatisfy { node in
            if let status = node.status,
               normalizedStatus(status) != status || status.isEmpty || status.count > maxStatusLength { return false }
            if let details = node.details, !details.isValid { return false }
            if let id = node.dashID, !DashIdentifier.isValid(id) { return false }
            if node.handoff?.isValid == false { return false }
            var depth = 1
            var seen: Set<UUID> = [node.id]
            var cursor = node.parentID
            while let parent = cursor {
                guard let next = byID[parent], next.project == node.project, seen.insert(parent).inserted else { return false }
                depth += 1
                guard depth <= maxDepth else { return false }
                cursor = next.parentID
            }
            return true
        }
    }

    public static func projectName(_ raw: String, in projects: [String]) throws -> String {
        let name = PlannerTodoFile.normalizedTitle(raw)
        guard PlannerTodoFile.isValidTitle(name) else {
            throw PlannerTodoFile.Failure("invalid_project", "Enter a project name between 1 and 500 characters.")
        }
        return projects.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
    }

    /// Keep empty projects after their last task moves. Only a successful
    /// edit introduces a name, under the same lock as its first task.
    public static func projects(_ existing: [String]?, including nodes: [TodoNode]) -> [String]? {
        var result = existing ?? []
        var known = Set(result)
        for node in nodes {
            if let name = node.project, known.insert(name).inserted { result.append(name) }
        }
        return result.isEmpty ? existing : result
    }

    /// One line; empty means no status.
    public static func normalizedStatus(_ raw: String) -> String {
        PlannerTodoFile.normalizedTitle(raw)
    }

    static func validatedStatus(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let status = normalizedStatus(raw)
        guard status.count <= maxStatusLength else {
            throw PlannerTodoFile.Failure("status_too_long", "A status has \(status.count) characters; the limit is \(maxStatusLength). Nothing was changed.")
        }
        return status.isEmpty ? nil : status
    }

    /// One line for a details field; empty means absent.
    static func validatedLine(_ raw: String?, _ name: String, max: Int) throws -> String? {
        guard let raw else { return nil }
        let text = PlannerTodoFile.normalizedTitle(raw)
        guard text.count <= max else {
            throw PlannerTodoFile.Failure("details_too_long", "\(name) has \(text.count) characters; the limit is \(max). Nothing was changed.")
        }
        return text.isEmpty ? nil : text
    }

    static func validatedLink(_ raw: String?) throws -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard raw.count <= TodoDetails.maxLinkLength, PlannerTodoFile.safeMeetingURL(raw) != nil else {
            throw PlannerTodoFile.Failure("invalid_link", "link must be an https address without credentials. Nothing was changed.")
        }
        return raw
    }

    static func validatedDetails(_ raw: TodoDetails?) throws -> TodoDetails? {
        guard let raw else { return nil }
        let details = TodoDetails(
            source: try validatedLine(raw.source, "source", max: TodoDetails.maxSourceLength),
            from: try validatedLine(raw.from, "from", max: TodoDetails.maxFromLength),
            link: try validatedLink(raw.link),
            ref: try validatedLine(raw.ref, "ref", max: TodoDetails.maxRefLength),
            summary: try validatedLine(raw.summary, "summary", max: TodoDetails.maxSummaryLength))
        return details.isEmpty ? nil : details
    }

    /// The details a new task starts with: the item's own plus its note as the first history line.
    static func details(for item: TodoItem, at: Date) -> TodoDetails? {
        var details = item.details ?? TodoDetails()
        if let note = item.note {
            details.log.append(TodoLogEntry(at: at, text: note, source: details.source, from: details.from))
        }
        return details.isEmpty ? nil : details
    }

    // MARK: Shape

    public static func depth(of id: UUID, in nodes: [TodoNode]) -> Int {
        var depth = 0
        var cursor: UUID? = id
        while let current = cursor, let node = nodes.first(where: { $0.id == current }), depth <= maxDepth {
            depth += 1
            cursor = node.parentID
        }
        return depth
    }

    public static func descendants(of id: UUID, in nodes: [TodoNode]) -> [UUID] {
        var result: [UUID] = []
        var frontier = [id]
        while let next = frontier.popLast() {
            let children = nodes.filter { $0.parentID == next }.map(\.id)
            result += children
            frontier += children
        }
        return result
    }

    /// Height of a subtree, 1 for a leaf.
    static func height(of id: UUID, in nodes: [TodoNode]) -> Int {
        1 + (nodes.filter { $0.parentID == id }.map { height(of: $0.id, in: nodes) }.max() ?? 0)
    }

    /// Depth-first order: siblings by creation time, then insertion order.
    /// A node hidden by `include` hides its subtree too.
    public static func ordered(_ nodes: [TodoNode], include: (TodoNode) -> Bool = { _ in true },
                               descend: (TodoNode) -> Bool = { _ in true },
                               before: ((TodoNode, TodoNode) -> Bool?)? = nil) -> [(node: TodoNode, depth: Int)] {
        let ids = Set(nodes.map(\.id))
        var children: [UUID?: [(offset: Int, node: TodoNode)]] = [:]
        for (offset, node) in nodes.enumerated() {
            // A missing parent never happens in a valid archive; show such a node at the top.
            let parent = node.parentID.flatMap { ids.contains($0) ? $0 : nil }
            children[parent, default: []].append((offset, node))
        }
        var result: [(node: TodoNode, depth: Int)] = []
        func visit(_ parent: UUID?, _ depth: Int) {
            let siblings = (children[parent] ?? []).sorted {
                if let first = before?($0.node, $1.node) { return first }
                return $0.node.createdAt != $1.node.createdAt ? $0.node.createdAt < $1.node.createdAt : $0.offset < $1.offset
            }
            for sibling in siblings where include(sibling.node) {
                result.append((sibling.node, depth))
                if depth < maxDepth + 1, descend(sibling.node) { visit(sibling.node.id, depth + 1) }
            }
        }
        visit(nil, 0)
        return result
    }

    /// A full UUID, or an unambiguous prefix of at least 8 characters.
    public static func resolve(_ reference: String, in nodes: [TodoNode]) throws -> UUID {
        let text = reference.trimmingCharacters(in: .whitespaces).lowercased()
        if let id = UUID(uuidString: text), nodes.contains(where: { $0.id == id }) { return id }
        let matches = text.count >= 8 ? nodes.filter { $0.id.uuidString.lowercased().hasPrefix(text) } : []
        guard matches.count == 1 else {
            throw matches.isEmpty
                ? PlannerTodoFile.Failure("not_found", "No task has the id \(reference). Run `whytap todo list` for ids.")
                : PlannerTodoFile.Failure("ambiguous_id", "Several tasks start with \(reference); use the full id.")
        }
        return matches[0].id
    }

    // MARK: Changes

    /// Adds items (with subtasks) under `parent`. An active sibling with the same
    /// title is normally reused. Set matchByTitle to false when distinct source
    /// references can have the same title, as with tasks from two meetings.
    @discardableResult
    public static func add(_ items: [TodoItem], under parent: UUID?, to nodes: inout [TodoNode],
                           now: Date, matchByTitle: Bool = true, project: String? = nil) throws -> [PlannerTodoFile.Planned] {
        var working = nodes
        var depth = 1
        var destination = project
        if let parent {
            guard let node = working.first(where: { $0.id == parent }) else {
                throw PlannerTodoFile.Failure("not_found", "The parent task no longer exists. Nothing was added.")
            }
            guard !node.completed else {
                throw PlannerTodoFile.Failure("parent_completed", "“\(node.title)” is completed; reopen it before adding subtasks. Nothing was added.")
            }
            guard project == nil || node.project == project else { throw projectMismatch }
            destination = node.project
            depth = self.depth(of: parent, in: working) + 1
        }
        var planned: [PlannerTodoFile.Planned] = []
        var created = 0
        // New siblings sort after every existing task even when calls land within a millisecond.
        let start = max(now, (working.map(\.createdAt).max() ?? now).addingTimeInterval(0.000_01))
        func insert(_ items: [TodoItem], _ parent: UUID?, _ depth: Int, _ scope: String?) throws {
            guard items.isEmpty || depth <= maxDepth else {
                throw PlannerTodoFile.Failure("too_deep", "Tasks supports \(maxDepth) levels. Nothing was added.")
            }
            for item in items {
                let id: UUID
                var childProject = scope
                // A connector's item is the same task whenever its source and ref match,
                // whatever the title says now and also after the user closed it.
                let byRef = item.details.flatMap { details in
                    details.ref.flatMap { ref in
                        working.firstIndex { $0.details?.ref == ref && $0.details?.source == details.source }
                    }
                }
                if let index = byRef ?? (matchByTitle ? working.firstIndex(where: {
                    !$0.completed && $0.parentID == parent && $0.project == scope && $0.title == item.title
                }) : nil) {
                    // An unscoped connector refresh must find a task the user
                    // filed since the last check, without moving or copying it.
                    childProject = working[index].project
                    guard childProject == scope || (parent == nil && project == nil) else {
                        throw projectMismatch
                    }
                    id = working[index].id
                    if !working[index].completed {
                        if let status = item.status { working[index].status = status }
                        if working[index].details == nil { working[index].details = details(for: item, at: now) }
                    }
                    planned.append(.init(id: id, title: working[index].title, isNew: false, parentID: working[index].parentID))
                } else {
                    id = UUID()
                    // Distinct creation times keep the requested order among siblings.
                    working.append(TodoNode(id: id, title: item.title, createdAt: start.addingTimeInterval(Double(created) * 0.000_01),
                                            parentID: parent, status: item.status, details: details(for: item, at: now),
                                            project: scope))
                    created += 1
                    planned.append(.init(id: id, title: item.title, isNew: true, parentID: parent))
                }
                try insert(item.children, id, depth + 1, childProject)
            }
        }
        try insert(items, parent, depth, destination)
        guard working.count <= PlannerTodoFile.maxTasks else {
            throw PlannerTodoFile.Failure("too_many_tasks", "The task list is limited to \(PlannerTodoFile.maxTasks) tasks. Nothing was added.")
        }
        nodes = working
        return planned
    }

    private static let projectMismatch = PlannerTodoFile.Failure(
        "project_mismatch", "The requested project conflicts with the parent or an existing source task. Move the top-level task or set parentID to null first.")

    /// Edits any field of one task. Moving checks for cycles and depth; closing
    /// cascades to open descendants.
    public static func update(_ id: UUID, title: String? = nil, status: TodoChange<String?> = .keep,
                              parent: TodoChange<UUID?> = .keep, completed: Bool? = nil,
                              project: TodoChange<String?> = .keep, dashID: TodoChange<String?> = .keep,
                              handoff: TodoChange<TodoHandoff?> = .keep,
                              in nodes: inout [TodoNode], now: Date) throws {
        var working = nodes
        guard let index = working.firstIndex(where: { $0.id == id }) else {
            throw PlannerTodoFile.Failure("not_found", "The task no longer exists.")
        }
        if let title { working[index].title = try PlannerTodoFile.validatedTitles([title])[0] }
        if case .set(let value) = status { working[index].status = try validatedStatus(value) }
        if case .set(let id) = dashID { working[index].dashID = try id.map(DashIdentifier.validated) }
        if case .set(let report) = handoff {
            guard report?.isValid != false else { throw TodoHandoff.invalid }
            working[index].handoff = report
            if report == nil { working[index].feedback = nil }
        }
        if case .set(let newParent) = parent, newParent != working[index].parentID {
            if let newParent {
                guard newParent != id, !descendants(of: id, in: working).contains(newParent) else {
                    throw PlannerTodoFile.Failure("invalid_parent", "A task can’t be moved inside itself.")
                }
                guard let target = working.first(where: { $0.id == newParent }) else {
                    throw PlannerTodoFile.Failure("not_found", "The new parent task no longer exists.")
                }
                guard !target.completed || working[index].completed else {
                    throw PlannerTodoFile.Failure("parent_completed", "“\(target.title)” is completed; reopen it first.")
                }
                guard depth(of: newParent, in: working) + height(of: id, in: working) <= maxDepth else {
                    throw PlannerTodoFile.Failure("too_deep", "Tasks supports \(maxDepth) levels. This move would exceed the limit.")
                }
            }
            working[index].parentID = newParent
        }
        // The entire branch, including closed steps in History, belongs
        // to its root. Detaching a step preserves its current project.
        var destination = working[index].project
        if let parentID = working[index].parentID, let parent = working.first(where: { $0.id == parentID }) {
            if case .set(let requested) = project, requested != parent.project { throw projectMismatch }
            destination = parent.project
        } else if case .set(let requested) = project {
            destination = requested
        }
        if working[index].project != destination {
            let branch = Set(descendants(of: id, in: working) + [id])
            for i in working.indices where branch.contains(working[i].id) { working[i].project = destination }
        }
        if let completed { setCompleted(id, completed, in: &working, now: now) }
        nodes = working
    }

    /// A batch can receive a reply before its delivery confirmation reaches us.
    /// A retry after a lost acknowledgement must never replace the first reply.
    // WHY: docs/decisions/2026-12-26-file-feedback.md
    static func reply(_ id: UUID, batchID: UUID, text: String, in nodes: inout [TodoNode]) throws {
        let missing = PlannerTodoFile.Failure("not_found", "No matching feedback is awaiting a reply.")
        guard let index = nodes.firstIndex(where: { $0.id == id }), nodes[index].handoff != nil,
              var batches = nodes[index].feedback,
              let position = batches.firstIndex(where: { $0.id == batchID }) else { throw missing }
        switch batches[position].state {
        case .sending, .queued, .accepted, .uncertain:
            batches[position].reply = text
            batches[position].state = .replied
            nodes[index].feedback = batches
        case .replied:
            guard batches[position].reply == text else {
                throw PlannerTodoFile.Failure("already_replied", "This feedback already has a different reply.")
            }
        case .draft, .unavailable, .approved:
            throw missing
        }
    }

    /// Adds one line to a task's history. A full history refuses the line: a
    /// thread that long is another task.
    public static func appendLog(_ id: UUID, text: String, source: String?, from: String?,
                                 in nodes: inout [TodoNode], now: Date) throws {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else {
            throw PlannerTodoFile.Failure("not_found", "The task no longer exists.")
        }
        var details = nodes[index].details ?? TodoDetails()
        guard details.log.count < TodoDetails.maxLog else {
            throw PlannerTodoFile.Failure("log_full", "This task already has \(TodoDetails.maxLog) history lines. A longer thread is another task: add a new one. Nothing was changed.")
        }
        details.log.append(TodoLogEntry(at: now, text: text, source: source, from: from))
        nodes[index].details = details
    }

    /// Closing closes every open descendant at the same time; reopening restores
    /// the descendants closed with it and reopens closed ancestors.
    public static func setCompleted(_ id: UUID, _ completed: Bool, in nodes: inout [TodoNode], now: Date) {
        guard let index = nodes.firstIndex(where: { $0.id == id }), nodes[index].completed != completed else { return }
        let subtree = Set(descendants(of: id, in: nodes))
        if completed {
            for i in nodes.indices where nodes[i].id == id || (subtree.contains(nodes[i].id) && !nodes[i].completed) {
                nodes[i].completed = true
                nodes[i].completedAt = now
            }
            return
        }
        let closedTogether = nodes[index].completedAt
        for i in nodes.indices where nodes[i].id == id
            || (subtree.contains(nodes[i].id) && nodes[i].completed && closedTogether != nil && nodes[i].completedAt == closedTogether) {
            nodes[i].completed = false
            nodes[i].completedAt = nil
        }
        var cursor = nodes[index].parentID
        while let parent = cursor, let i = nodes.firstIndex(where: { $0.id == parent }) {
            if nodes[i].completed { nodes[i].completed = false; nodes[i].completedAt = nil }
            cursor = nodes[i].parentID
        }
    }

    /// Removes a task with its whole subtree.
    public static func remove(_ id: UUID, from nodes: inout [TodoNode]) {
        let gone = Set(descendants(of: id, in: nodes) + [id])
        nodes.removeAll { gone.contains($0.id) }
    }
}

/// One `todo_add` / `todo_update` / `todo_list` request, validated before it
/// reaches the app or the file, and applied the same way by both.
public enum TodoRequest: Equatable, Sendable {
    case add(items: [TodoItem], parent: String?, project: String? = nil)
    case update(id: String, title: String?, status: TodoChange<String?>, parent: TodoChange<String?>, completed: Bool?,
                project: TodoChange<String?> = .keep, dashID: TodoChange<String?> = .keep,
                handoff: TodoChange<TodoHandoff?> = .keep)
    case list(includeCompleted: Bool, dashLink: DashLink? = nil)
    case inbox(id: UUID, inboxID: UUID)
    case log(id: String, text: String, source: String?, from: String?)
    case reply(id: UUID, batchID: UUID, text: String)

    public var operation: String {
        switch self {
        case .add: "todo_add"
        case .update, .reply: "todo_update"
        case .list, .inbox: "todo_list"
        case .log: "todo_log"
        }
    }

    public var mutates: Bool {
        switch self {
        case .list, .inbox: false
        case .add, .update, .reply, .log: true
        }
    }

    /// Wire arguments. `titles` stays the form for flat batches, so an older
    /// running app that only knows it still accepts them.
    public var arguments: [String: AppControlValue] {
        switch self {
        case .add(let items, let parent, let project):
            var result: [String: AppControlValue] = [:]
            if items.allSatisfy({ $0.status == nil && $0.children.isEmpty && $0.details == nil && $0.note == nil }) {
                result["titles"] = .array(items.map { .string($0.title) })
            } else {
                result["tasks"] = .array(items.map(Self.encode))
            }
            if let parent { result["parentID"] = .string(parent) }
            if let project { result["project"] = .string(project) }
            return result
        case .update(let id, let title, let status, let parent, let completed, let project, let dashID, let handoff):
            var result: [String: AppControlValue] = ["id": .string(id)]
            if let title { result["title"] = .string(title) }
            if case .set(let value) = status { result["status"] = value.map(AppControlValue.string) ?? .null }
            if case .set(let value) = parent { result["parentID"] = value.map(AppControlValue.string) ?? .null }
            if case .set(let value) = project { result["project"] = value.map(AppControlValue.string) ?? .null }
            if case .set(let id) = dashID { result["dashID"] = id.map(AppControlValue.string) ?? .null }
            if case .set(let report) = handoff { result["handoff"] = report?.value ?? .null }
            if let completed { result["completed"] = .bool(completed) }
            return result
        case .reply(let id, let batchID, let text):
            return ["id": .string(id.uuidString),
                    "feedbackReply": .object(["batchID": .string(batchID.uuidString), "text": .string(text)])]
        case .inbox(let id, let inboxID):
            return ["feedbackInbox": .object(["id": .string(id.uuidString), "inboxID": .string(inboxID.uuidString)])]
        case .list(let includeCompleted, let dashLink):
            var result: [String: AppControlValue] = [:]
            if includeCompleted { result["includeCompleted"] = .bool(true) }
            if let dashLink { result["dashLink"] = .string(dashLink.string) }
            return result
        case .log(let id, let text, let source, let from):
            var result: [String: AppControlValue] = ["id": .string(id), "text": .string(text)]
            if let source { result["source"] = .string(source) }
            if let from { result["from"] = .string(from) }
            return result
        }
    }

    private static func encode(_ item: TodoItem) -> AppControlValue {
        var object: [String: AppControlValue] = ["title": .string(item.title)]
        if let status = item.status { object["status"] = .string(status) }
        if !item.children.isEmpty { object["children"] = .array(item.children.map(encode)) }
        if let details = item.details {
            if let value = details.source { object["source"] = .string(value) }
            if let value = details.from { object["from"] = .string(value) }
            if let value = details.link { object["link"] = .string(value) }
            if let value = details.ref { object["ref"] = .string(value) }
            if let value = details.summary { object["summary"] = .string(value) }
        }
        if let note = item.note { object["note"] = .string(note) }
        return .object(object)
    }

    /// Validates shape and limits. One bad title or status rejects the whole request.
    public init(_ operation: String, _ arguments: [String: AppControlValue]) throws {
        func invalid(_ message: String) -> PlannerTodoFile.Failure { .init("invalid_arguments", message) }
        func fullID(_ value: AppControlValue?) -> UUID? {
            guard let raw = value?.string, raw.utf8.count == 36,
                  let uuid = UUID(uuidString: raw), raw.uppercased() == uuid.uuidString else { return nil }
            return uuid
        }
        func reference(_ key: String) throws -> String? {
            guard let value = arguments[key] else { return nil }
            guard let text = value.string, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw invalid("\(key) must be a task id.")
            }
            return text
        }
        func projectName() throws -> String {
            guard let name = arguments["project"]?.string else { throw invalid("project must be a project name.") }
            return try TodoTree.projectName(name, in: [])
        }
        switch operation {
        case "todo_add":
            guard Set(arguments.keys).isSubset(of: ["titles", "tasks", "parentID", "project"]),
                  (arguments["titles"] == nil) != (arguments["tasks"] == nil) else {
                throw invalid("Pass either titles (strings) or tasks (objects with title, optional status and children), and optionally parentID or project.")
            }
            var count = 0
            let texts = ["source", "from", "link", "ref", "summary", "note"]
            func item(_ value: AppControlValue, _ depth: Int) throws -> TodoItem {
                guard let object = value.object, Set(object.keys).isSubset(of: ["title", "status", "children"] + texts),
                      let title = object["title"]?.string,
                      object["status"] == nil || object["status"]?.string != nil,
                      object["children"] == nil || object["children"]?.array != nil,
                      texts.allSatisfy({ object[$0] == nil || object[$0]?.string != nil }) else {
                    throw invalid("Each task is {title, status?, children?, source?, from?, link?, ref?, summary?, note?}.")
                }
                guard depth <= TodoTree.maxDepth else {
                    throw PlannerTodoFile.Failure("too_deep", "Tasks supports \(TodoTree.maxDepth) levels. Nothing was added.")
                }
                count += 1
                let details = TodoDetails(source: object["source"]?.string, from: object["from"]?.string,
                                          link: object["link"]?.string, ref: object["ref"]?.string,
                                          summary: object["summary"]?.string)
                return TodoItem(title: title, status: object["status"]?.string,
                                children: try (object["children"]?.array ?? []).map { try item($0, depth + 1) },
                                details: details.isEmpty ? nil : details, note: object["note"]?.string)
            }
            var items: [TodoItem]
            if let titles = arguments["titles"] {
                guard let raw = titles.array, raw.allSatisfy({ $0.string != nil }) else {
                    throw invalid("Pass titles as an array of 1–\(PlannerTodoFile.maxBatch) strings.")
                }
                items = raw.compactMap(\.string).map { TodoItem(title: $0) }
                count = items.count
            } else {
                guard let raw = arguments["tasks"]?.array else { throw invalid("tasks must be an array.") }
                items = try raw.map { try item($0, 1) }
            }
            guard (1...PlannerTodoFile.maxBatch).contains(count) else {
                throw invalid("Provide 1–\(PlannerTodoFile.maxBatch) tasks in one request, counting subtasks.")
            }
            var position = 0
            func validated(_ item: TodoItem) throws -> TodoItem {
                position += 1
                let at = position
                var copy = item
                do { copy.title = try PlannerTodoFile.validatedTitles([item.title])[0] } catch let failure as PlannerTodoFile.Failure {
                    throw PlannerTodoFile.Failure(failure.code, failure.message.replacingOccurrences(of: "Task 1", with: "Task \(at)"))
                }
                copy.status = try TodoTree.validatedStatus(item.status)
                copy.details = try TodoTree.validatedDetails(item.details)
                copy.note = try TodoTree.validatedLine(item.note, "note", max: TodoTree.maxStatusLength)
                copy.children = try item.children.map(validated)
                return copy
            }
            items = try items.map(validated)
            self = .add(items: items, parent: try reference("parentID"),
                        project: arguments["project"] == nil ? nil : try projectName())
        case "todo_update":
            if let reply = arguments["feedbackReply"] {
                guard arguments.count == 2, let id = fullID(arguments["id"]),
                      let fields = reply.object, fields.count == 2, let batchID = fullID(fields["batchID"]),
                      let text = fields["text"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw invalid("Pass only the full task id and feedbackReply with the full batchID and nonempty text.")
                }
                self = .reply(id: id, batchID: batchID, text: text)
                return
            }
            guard Set(arguments.keys).isSubset(of: ["id", "title", "status", "parentID", "completed", "project", "dashID", "handoff"]),
                  let id = try reference("id"), arguments.count > 1 else {
                throw invalid("Pass id and at least one of title, status (null clears), parentID (null moves to the top), project (null removes the project), dashID (null detaches), handoff (null removes the report) or completed.")
            }
            var title: String?
            if let value = arguments["title"] {
                guard let text = value.string else { throw invalid("title must be a string.") }
                title = try PlannerTodoFile.validatedTitles([text])[0]
            }
            var status: TodoChange<String?> = .keep
            if let value = arguments["status"] {
                guard value == .null || value.string != nil else { throw invalid("status must be a string or null.") }
                status = .set(try TodoTree.validatedStatus(value.string))
            }
            var parent: TodoChange<String?> = .keep
            if let value = arguments["parentID"] {
                guard value == .null || value.string != nil else { throw invalid("parentID must be a task id or null.") }
                parent = .set(value == .null ? nil : try reference("parentID"))
            }
            var completed: Bool?
            if let value = arguments["completed"] {
                guard let flag = value.bool else { throw invalid("completed must be a boolean.") }
                completed = flag
            }
            var project: TodoChange<String?> = .keep
            if let value = arguments["project"] { project = .set(value == .null ? nil : try projectName()) }
            var dashID: TodoChange<String?> = .keep
            if let value = arguments["dashID"] {
                guard value == .null || value.string != nil else { throw invalid("dashID must be a board id or null.") }
                dashID = .set(try value.string.map(DashIdentifier.validated))
            }
            var handoff: TodoChange<TodoHandoff?> = .keep
            if let value = arguments["handoff"] {
                handoff = .set(value == .null ? nil : try TodoHandoff(argument: value))
            }
            self = .update(id: id, title: title, status: status, parent: parent, completed: completed,
                           project: project, dashID: dashID, handoff: handoff)
        case "todo_list":
            if let inbox = arguments["feedbackInbox"] {
                guard arguments.count == 1, let fields = inbox.object, fields.count == 2,
                      let id = fullID(fields["id"]), let inboxID = fullID(fields["inboxID"]) else {
                    throw invalid("Pass only feedbackInbox with full task id and inboxID UUIDs.")
                }
                self = .inbox(id: id, inboxID: inboxID)
                return
            }
            guard Set(arguments.keys).isSubset(of: ["includeCompleted", "dashLink"]),
                  arguments["includeCompleted"] == nil || arguments["includeCompleted"]?.bool != nil else {
                throw invalid("Use only includeCompleted (boolean) and dashLink (task link).")
            }
            var dashLink: DashLink?
            if let value = arguments["dashLink"] {
                guard let raw = value.string, let link = DashLink(string: raw) else {
                    throw invalid("Pass a complete Dash link from the task.")
                }
                if case .board(_, nil) = link { throw invalid("The board link must identify its task.") }
                dashLink = link
            }
            self = .list(includeCompleted: arguments["includeCompleted"]?.bool ?? false, dashLink: dashLink)
        case "todo_log":
            guard Set(arguments.keys).isSubset(of: ["id", "text", "source", "from"]), let id = try reference("id"),
                  let raw = arguments["text"]?.string,
                  arguments["source"] == nil || arguments["source"]?.string != nil,
                  arguments["from"] == nil || arguments["from"]?.string != nil else {
                throw invalid("Pass id and text, and optionally source and from.")
            }
            guard let text = try TodoTree.validatedLine(raw, "text", max: TodoTree.maxStatusLength) else {
                throw invalid("text must not be empty.")
            }
            self = .log(id: id, text: text,
                        source: try TodoTree.validatedLine(arguments["source"]?.string, "source", max: TodoDetails.maxSourceLength),
                        from: try TodoTree.validatedLine(arguments["from"]?.string, "from", max: TodoDetails.maxFromLength))
        default:
            throw PlannerTodoFile.Failure("unknown_operation", "Unknown task operation.")
        }
    }

    /// Applies the request; the returned builder renders the reply from the
    /// final saved state for a given delivery (`app` or `file`).
    public func apply(to nodes: inout [TodoNode], now: Date, projects: [String] = []) throws -> (String) -> AppControlValue {
        func canonical(_ name: String) throws -> String { try TodoTree.projectName(name, in: projects) }
        switch self {
        case .add(let items, let parent, let project):
            let parentID = try parent.map { try TodoTree.resolve($0, in: nodes) }
            let planned = try TodoTree.add(items, under: parentID, to: &nodes, now: now, project: project.map(canonical))
            let final = nodes
            return { PlannerTodoFile.result(planned, delivery: $0, nodes: final) }
        case .update(let id, let title, let status, let parent, let completed, let project, let dashID, let handoff):
            let target = try TodoTree.resolve(id, in: nodes)
            let parentChange: TodoChange<UUID?>
            switch parent {
            case .keep: parentChange = .keep
            case .set(let reference): parentChange = .set(try reference.map { try TodoTree.resolve($0, in: nodes) })
            }
            var projectChange = project
            if case .set(let name) = project { projectChange = .set(try name.map(canonical)) }
            try TodoTree.update(target, title: title, status: status, parent: parentChange, completed: completed,
                                project: projectChange, dashID: dashID, handoff: handoff, in: &nodes, now: now)
            let final = nodes
            return { PlannerTodoFile.updated(target, delivery: $0, nodes: final) }
        case .reply(let id, let batchID, let text):
            try TodoTree.reply(id, batchID: batchID, text: text, in: &nodes)
            let final = nodes
            return { PlannerTodoFile.updated(id, delivery: $0, nodes: final) }
        case .inbox(let id, let inboxID):
            let feedback = try PlannerTodoFile.feedbackInbox(id, inboxID: inboxID, in: nodes)
            return { .object(["delivery": .string($0), "feedback": .array(feedback)]) }
        case .list(let includeCompleted, let dashLink):
            if let dashLink {
                let task = try PlannerTodoFile.linkedTask(dashLink, in: nodes)
                return { .object(["delivery": .string($0), "tasks": .array([task])]) }
            }
            let final = nodes
            return { PlannerTodoFile.listing(final, includeCompleted: includeCompleted, delivery: $0, projects: projects) }
        case .log(let id, let text, let source, let from):
            let target = try TodoTree.resolve(id, in: nodes)
            try TodoTree.appendLog(target, text: text, source: source, from: from, in: &nodes, now: now)
            let final = nodes
            return { PlannerTodoFile.updated(target, delivery: $0, nodes: final) }
        }
    }
}
