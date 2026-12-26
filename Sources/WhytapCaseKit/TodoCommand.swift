import Foundation

/// `whytap todo add | log | set | handoff | feedback | reply | done | reopen | list`.
/// Delivers to the running app over the helper socket
/// without launching it; when nothing listens there, edits the planner file
/// under the shared lock instead. Prints one JSON object.
// WHY: .project-docs/decisions/2026-11-03-todo-helper.md
public final class TodoCommand {
    private let client: CaseBrokerCalling?
    private let fileURL: URL

    /// `client` must not launch the app: an unreachable socket selects the file path.
    public init(client: CaseBrokerCalling?, fileURL: URL = PlannerTodoFile.defaultURL) {
        self.client = client
        self.fileURL = fileURL
    }

    /// Below the broker's 64 KiB request limit (`CaseBrokerServer.defaultMaxRequestBytes`).
    static let maxRequestBytes = 60 * 1024
    static let maxStdinBytes = 1024 * 1024

    public static let usage = """
        Usage: whytap todo add [--project NAME] [--parent ID] [--status TEXT] "<task>" ["<task>" ...]
               whytap todo add [--project NAME] [--parent ID] -              (one task per stdin line; blank lines are skipped)
               whytap todo add [--project NAME] [--parent ID] --json '<JSON>'   (or --json - for stdin)
                   JSON: [{"title": "...", "status": "...", "children": [ ... ]}, ...]
                   A task may also carry "source", "from", "link" (https), "ref", "summary" and "note".
               whytap todo log ID "<what came in or was done>" [--source NAME] [--from WHO]
               whytap todo set ID [--project NAME | --no-project] [--title TEXT] [--status TEXT | --no-status] [--parent ID | --top]
                                  [--dash BOARD_ID | --no-dash]
               whytap todo handoff ID --json '<JSON>'   (or --json - for stdin)
                   {"html":"<details><summary>Review</summary>Export ready</details>"} is enough.
                   Show what changed, where it is available and how to try it. Use real before/after evidence or a working example.
                   Mark simulations and open issues. Keep only what the user needs to decide.
                   Use self-contained HTML with inline CSS and SVG, no scripts or external resources.
                   Without html, provide a text result. Both formats accept optional check and skip lists.
                   {"result":"What changed","check":["What to verify"],"skip":["What to skip"]}
                   For feedback, add "author":{"provider":"codex","sessionID":"<your current session UUID>"} to each version.
                   Use codex or claude. Never guess or use the task creator's ID.
                   Other clients can use provider "inbox", a private random UUID as sessionID and an optional name.
                   Keep this address private and use it to retrieve comments. Omit author when unavailable.
                   This replaces the task's document. Use --json null to clear it.
               whytap todo feedback TASK_UUID --json -   (read {"inboxID":"<private inbox UUID>"} from stdin)
               whytap todo reply TASK_ID BATCH_UUID --text "<reply>"   (use both full UUIDs from the feedback)
               whytap todo done ID      (closes the task and all its open subtasks)
               whytap todo reopen ID
               whytap todo list [--all]
               whytap todo list --dash-link LINK   (one task, including History, by handoffLink or dashLink)
        A new project name creates the project. Subtasks inherit their parent’s project.
        Except for feedback and reply, a unique prefix of at least 8 characters also works as a task ID.
        --dash attaches an existing personal Dash by its full id. --no-dash keeps the board and removes the link.
        A handoff stays with its task and leaves personal boards unchanged.
        """

    public func run(args: [String], readLine: () -> String? = { Swift.readLine() },
                    write: (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }) -> Int32 {
        let parsed: (String, [String: AppControlValue])?
        do { parsed = try parse(args, readLine: readLine) } catch let failure as PlannerTodoFile.Failure {
            emit(failure.response, write)
            return 2
        } catch { return 2 }
        guard let (operation, arguments) = parsed else {
            write(Self.usage)
            return 2
        }
        let response = respond(operation, arguments)
        emit(response, write)
        if response.ok { return 0 }
        return Self.inputErrors.contains(response.data.object?["code"]?.string ?? "") ? 2 : 1
    }

    private static let oversized = PlannerTodoFile.Failure(
        "batch_too_large", "This batch is too large for one request. Split it into smaller batches; nothing was changed.")
    private static let oversizedHandoff = PlannerTodoFile.Failure(
        "batch_too_large", "Shorten the report or its HTML to fit a \(maxRequestBytes / 1024) KiB request. Nothing was changed.")

    private func parse(_ args: [String], readLine: () -> String?) throws -> (String, [String: AppControlValue])? {
        guard let command = args.first else { return nil }
        var rest = Array(args.dropFirst())
        func take(_ flag: String) -> String?? {
            guard let index = rest.firstIndex(of: flag) else { return .some(nil) }
            guard index + 1 < rest.count else { return nil }
            let value = rest[index + 1]
            rest.removeSubrange(index...index + 1)
            return .some(value)
        }
        func flag(_ name: String) -> Bool {
            guard let index = rest.firstIndex(of: name) else { return false }
            rest.remove(at: index)
            return true
        }
        func stdinLines() -> [String] {
            var lines: [String] = []
            while let line = readLine() {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
                guard lines.count <= PlannerTodoFile.maxBatch else { break }
            }
            return lines
        }
        /// The whole of stdin for `--json -`: pretty JSON spans many lines.
        /// Bounded well above the socket limit; a larger input is reported as too large.
        func stdinDocument() -> String? {
            var text = ""
            while let line = readLine() {
                text += line + "\n"
                guard text.utf8.count <= Self.maxStdinBytes else { return nil }
            }
            return text
        }
        switch command {
        case "add":
            guard let parent = take("--parent"), let status = take("--status"), let json = take("--json"),
                  let project = take("--project") else { return nil }
            var arguments: [String: AppControlValue] = [:]
            if let parent { arguments["parentID"] = .string(parent) }
            if let project { arguments["project"] = .string(project) }
            if let json {
                guard rest.isEmpty, status == nil else { return nil }
                guard let text = json == "-" ? stdinDocument() : json else { throw Self.oversized }
                // Malformed JSON reaches validation as a non-array and is reported there.
                arguments["tasks"] = (try? JSONDecoder().decode(AppControlValue.self, from: Data(text.utf8))) ?? .string(text)
                return ("todo_add", arguments)
            }
            let titles = rest == ["-"] ? stdinLines() : rest
            guard !rest.isEmpty, !rest.contains(where: { $0.hasPrefix("--") }) else { return nil }
            if let status {
                arguments["tasks"] = .array(titles.map { .object(["title": .string($0), "status": .string(status)]) })
            } else {
                arguments["titles"] = .array(titles.map(AppControlValue.string))
            }
            return ("todo_add", arguments)
        case "set":
            guard let id = rest.first, !id.hasPrefix("--") else { return nil }
            rest.removeFirst()
            guard let title = take("--title"), let status = take("--status"), let parent = take("--parent"),
                  let project = take("--project"), let dash = take("--dash") else { return nil }
            let clearStatus = flag("--no-status"), top = flag("--top"), clearProject = flag("--no-project")
            let clearDash = flag("--no-dash")
            guard rest.isEmpty, !(clearStatus && status != nil), !(top && parent != nil),
                  !(clearProject && project != nil), !(clearDash && dash != nil) else { return nil }
            var arguments: [String: AppControlValue] = ["id": .string(id)]
            if let title { arguments["title"] = .string(title) }
            if let status { arguments["status"] = .string(status) }
            if clearStatus { arguments["status"] = .null }
            if let parent { arguments["parentID"] = .string(parent) }
            if top { arguments["parentID"] = .null }
            if let project { arguments["project"] = .string(project) }
            if clearProject { arguments["project"] = .null }
            if let dash { arguments["dashID"] = .string(dash) }
            if clearDash { arguments["dashID"] = .null }
            return ("todo_update", arguments)
        case "handoff":
            guard rest.count == 3, !rest[0].hasPrefix("--"), rest[1] == "--json" else { return nil }
            guard let text = rest[2] == "-" ? stdinDocument() : rest[2] else { throw Self.oversizedHandoff }
            guard let handoff = try? JSONDecoder().decode(AppControlValue.self, from: Data(text.utf8)) else {
                throw PlannerTodoFile.Failure("invalid_arguments", "Pass a JSON handoff object or null to clear it.")
            }
            return ("todo_update", ["id": .string(rest[0]), "handoff": handoff])
        case "log":
            guard let id = rest.first, !id.hasPrefix("--") else { return nil }
            rest.removeFirst()
            guard let source = take("--source"), let from = take("--from"), rest.count == 1,
                  !rest[0].hasPrefix("--") else { return nil }
            var arguments: [String: AppControlValue] = ["id": .string(id), "text": .string(rest[0])]
            if let source { arguments["source"] = .string(source) }
            if let from { arguments["from"] = .string(from) }
            return ("todo_log", arguments)
        case "feedback":
            guard rest.count == 3, rest[1] == "--json", rest[2] == "-" else { return nil }
            guard let text = stdinDocument(),
                  let document = try? JSONDecoder().decode(AppControlValue.self, from: Data(text.utf8)),
                  let fields = document.object, fields.count == 1, let key = fields["inboxID"] else {
                throw PlannerTodoFile.Failure("invalid_arguments", "Pass a JSON object with only inboxID on stdin.")
            }
            return ("todo_list", ["feedbackInbox": .object(["id": .string(rest[0]), "inboxID": key])])
        case "reply":
            guard rest.count == 4, rest[2] == "--text" else { return nil }
            return ("todo_update", ["id": .string(rest[0]),
                                    "feedbackReply": .object(["batchID": .string(rest[1]), "text": .string(rest[3])])])
        case "done", "reopen":
            guard rest.count == 1 else { return nil }
            return ("todo_update", ["id": .string(rest[0]), "completed": .bool(command == "done")])
        case "list":
            if rest.count == 2, rest[0] == "--dash-link" {
                return ("todo_list", ["dashLink": .string(rest[1])])
            }
            guard rest.isEmpty || rest == ["--all"] else { return nil }
            return ("todo_list", rest.isEmpty ? [:] : ["includeCompleted": .bool(true)])
        default:
            return nil
        }
    }

    /// Codes for a request that is wrong as given; nothing was sent or written.
    static let inputErrors: Set<String> = ["invalid_arguments", "invalid_project", "empty_title", "title_too_long", "status_too_long",
                                           "too_deep", "batch_too_large", "details_too_long", "invalid_link"]

    /// `todo_add`, `todo_update` or `todo_list`, shared by the CLI and the
    /// `whytap app mcp` tools: validated locally, delivered to the running app,
    /// or applied to the file when nothing listens.
    public func respond(_ operation: String, _ arguments: [String: AppControlValue]) -> AppControlResponse {
        let request: TodoRequest
        do { request = try TodoRequest(operation, arguments) } catch let failure as PlannerTodoFile.Failure {
            return failure.response
        } catch { return .failure("invalid_arguments", "Invalid task request.") }
        if request.mutates {
            // The app's socket reads at most 64 KiB per request; say so instead of failing unconfirmed.
            let line = try? CaseBrokerCodec.encodeLine(CaseBrokerRequest.appControl(AppControlRequest(operation, arguments: request.arguments)))
            guard let line, line.count <= Self.maxRequestBytes else {
                return (arguments["handoff"] == nil ? Self.oversized : Self.oversizedHandoff).response
            }
        }
        guard let client else { return .failure("unavailable", "This whytap command is outside the Whytap app. Use Whytap.app/Contents/Helpers/whytap of the installed app; an MCP entry must point there.") }
        do {
            guard case .appControl(let answer) = try client.send(.appControl(AppControlRequest(operation, arguments: request.arguments))) else {
                throw CaseBrokerClientError.protocolFailure
            }
            return answer
        } catch CaseBrokerClientError.unavailable {
            // Nothing was sent and no app is listening: use the file directly.
            return offline(request)
        } catch {
            return .failure("unconfirmed", "Whytap did not confirm the request. Run `whytap todo list` to check; retrying add is safe because matching active tasks are not duplicated.")
        }
    }

    private func offline(_ request: TodoRequest) -> AppControlResponse {
        do { return .success(try PlannerTodoFile.applyOffline(request, at: fileURL)) }
        catch let failure as PlannerTodoFile.Failure { return failure.response }
        catch { return .failure("save_failed", "Couldn’t write the task file. Check available storage and folder access.") }
    }

    private func emit(_ response: AppControlResponse, _ write: (String) -> Void) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(response), let text = String(data: data, encoding: .utf8) { write(text) }
    }
}
