import Foundation

/// Local MCP server for Case metadata, empty projects, key drafts and access requests. It never requests or returns secret values.
/// Stdout carries JSON-RPC only; nothing here logs.
public final class CaseMCPServer {
    private let client: CaseBrokerCalling?
    private let executablePath: String

    /// `client == nil`: the app could not be located; tools answer with an error result.
    public init(client: CaseBrokerCalling?, executablePath: String) {
        self.client = client
        self.executablePath = executablePath
    }

    static func quoted(_ path: String) -> String {
        guard path.contains(where: { " \t'\"\\$`&;|<>()*?[]{}#~!".contains($0) }) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static let keyFormInstructions = """
    Only when the user explicitly asks to create a Case project, call case_create_project with its name directly, without listing projects or keys first. It creates an empty project. Report project_already_exists as "Project already exists". Never overwrite or invent a different name.
    When the user asks to add a Case key, call case_open_key_form directly with the exact project and any known variable name and short public description. For a new project, do this only after the project is confirmed. If unclear, use case_list_projects or ask which project. Never guess.
    Never ask for a secret in chat or send it in any argument. The user enters it in Case's secure field and saves it. Form acceptance confirms a draft only. For several keys, wait for the user to finish or cancel each form before opening another.
    """

    static let allowlistInstructions = """
    Only on an explicit request for persistent Bypass, call case_request_allowlist once with keys [{"project":"Example","name":"API_KEY"}]. Use exact project and key names, combining projects in one request. Never pass an agent, recipient, value, wildcard or command. The user chooses recipients and confirms in Whytap. Bypass lets those recipients use only the selected keys with case run --only without further prompts until revoked. This request runs no command. Report success only after saved status. Never retry automatically.
    """

    public var instructions: String {
        """
        Whytap Case keeps secrets on this Mac. You can see project and key names, never values.
        Find a needed key directly with case_list_keys(query: "name or description"); no need to list projects first.
        To use a known key, run in your terminal: \(Self.quoted(executablePath)) case run --only KEY_NAME '<command using $KEY_NAME>'
        Use single quotes so your shell does not expand $KEY_NAME. Let the command read it from its environment. Never print the value or ask for it in chat.
        If several projects have that key, Case lists them: rerun with -p <project>, choosing by description or asking the user.
        \(Self.keyFormInstructions)
        Case keys are for commands you run. Whytap's own dictation, model and meeting provider keys are separate, in Whytap Settings → Keys & models.
        No tool returns a secret value.
        """
    }

    /// Reads lines until EOF. Never throws on a bad request.
    public func run(readLine: @escaping () -> String?, write: (String) -> Void) {
        run(source: ClosureLineSource(readLine), write: write, handover: nil)
    }

    /// Sequential, so a request denied as a stale helper is simply carried
    /// over with the unread input when the helper execs the new build.
    // WHY: .project-docs/decisions/2026-11-25-helper-follows-new-build.md
    public func run(source: MCPLineSource, write: (String) -> Void, handover: MCPBuildHandover?) {
        while source.waitForLine() {
            guard let line = source.takeLine() else { continue }
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let handover else {
                if let reply = handle(line: line) { write(reply) }
                continue
            }
            let (reply, replayable) = handover.track { handle(line: line) }
            if replayable {
                let unread = source.drainForHandover()
                switch handover.handOver(initialized: true, probed: true, held: [line], waiting: [],
                                         unread: unread, write: write) {
                case .replaced:
                    source.close()
                    return
                case .answered(let rest):
                    source.restore(rest) // this request already got its explicit answer
                    continue
                case .answerHere:
                    source.restore(unread)
                }
            }
            if let reply { write(reply) }
        }
    }

    /// One request line -> optional reply line (no trailing newline).
    public func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let obj = any as? [String: Any], obj["jsonrpc"] as? String == "2.0", let method = obj["method"] as? String else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]])
        }
        let id = obj["id"]
        guard let id else { return nil } // notification: never reply
        guard id is String || id is NSNull || ((id as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() } == true)
        else { return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid id"]]) }
        let params = obj["params"] as? [String: Any] ?? [:]

        func ok(_ result: [String: Any]) -> String? { encode(["jsonrpc": "2.0", "id": id, "result": result]) }
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return ok([
                "protocolVersion": version,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "whytap-case", "version": "1.0"],
                "instructions": instructions
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return encode(["jsonrpc": "2.0", "id": id,
                               "error": ["code": -32602, "message": "Invalid params"]])
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            return ok(callTool(name: name, arguments: args))
        default:
            return encode(["jsonrpc": "2.0", "id": id,
                           "error": ["code": -32601, "message": "Method not found"]])
        }
    }

    static var toolNames: Set<String> { Set(tools.compactMap { $0["name"] as? String }) }

    /// Names-only reads, so hosts may run them without asking: MCP's defaults
    /// (no annotations) mean destructive and open-world, and Codex refused to
    /// list key names without an approval it could not ask for. The broker
    /// still decides who may list what.
    // WHY: .project-docs/decisions/2026-11-21-one-whytap-mcp-server.md
    static let readOnlyAnnotations: [String: Any] = [
        "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false,
    ]

    static let tools: [[String: Any]] = [
        [
            "name": "case_list_projects",
            "description": "List Case projects (names, descriptions, key counts). Never returns values.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": readOnlyAnnotations,
        ],
        [
            "name": "case_list_keys",
            "description": "Find a saved API key or token in Whytap Case by key name, description or project. To use it, run the requested command with whytap case run --only KEY_NAME '<command>' in your terminal. Never returns values. An empty result means no key you may see matches, not that the key is missing everywhere.",
            "inputSchema": ["type": "object",
                            "properties": ["project": ["type": "string", "description": "Project name (optional)"],
                                           "query": ["type": "string", "description": "Words to find in key name, description or project (optional)"]]],
            "annotations": readOnlyAnnotations,
        ],
        [
            "name": "case_create_project",
            "description": "Create an empty Case project only on explicit user request. Call directly without listing projects or keys. An existing name returns project_already_exists. To add a requested key, follow with case_open_key_form. Never send secrets.",
            "inputSchema": [
                "type": "object", "additionalProperties": false, "required": ["project"],
                "properties": [
                    "project": ["type": "string", "minLength": 1, "maxLength": CaseProjectInfo.maxNameCharacters,
                                "description": "The requested project name on one line."]
                ]
            ],
            "annotations": [
                "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false
            ]
        ],
        [
            "name": "case_open_key_form",
            "description": "Open the Add Key form only when the user asks to add a new Case key. Prefill known public metadata. Never ask for or send the secret. The user enters it and saves in Case. Wait for them to finish each form before opening another.",
            "inputSchema": [
                "type": "object", "additionalProperties": false, "required": ["project"],
                "properties": [
                    "project": ["type": "string", "minLength": 1, "maxLength": CaseProjectInfo.maxNameCharacters,
                                "description": "Exact authorized Case project name. Use case_list_projects if needed. Never guess."],
                    "name": ["type": "string", "maxLength": 64, "pattern": CaseKeyDraft.namePattern,
                             "description": "Known variable name, e.g. DEPLOY_TOKEN, to start at the value step. Omit if unknown."],
                    "description": ["type": "string", "minLength": 1, "maxLength": 200,
                                    "description": "Optional public purpose on one line. No credentials or assignments."]
                ]
            ],
            "annotations": [
                "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false
            ]
        ]
    ]

    /// Also called by the unified `whytap mcp` server (AppControlMCPServer):
    /// the same broker requests, the same registration/scope/approval checks.
    func callTool(name: String, arguments: [String: Any], cancellation: AppControlCancellation? = nil) -> [String: Any] {
        let request: CaseBrokerRequest
        switch Self.prepare(name: name, arguments: arguments) {
        case .invalid(let result): return result
        case .valid(let parsed): request = parsed
        }
        guard let client else {
            // Only a helper outside an app bundle has no client: opening Whytap would not help.
            return Self.textResult("Whytap is not available: this whytap command is outside the Whytap app. Use Whytap.app/Contents/Helpers/whytap of the installed app; an MCP entry must point there.", isError: true)
        }
        let response: CaseBrokerResponse
        do {
            if let cancellation, let cancellable = client as? CancellableCaseBrokerCalling {
                response = try cancellable.send(request, cancellation: cancellation)
            } else {
                response = try client.send(request)
            }
        } catch {
            if case .createProject = request {
                return Self.projectError("project_creation_unconfirmed", "Could not confirm project creation. Do not report success.")
            }
            if case .openKeyForm = request {
                return Self.textResult("Could not confirm the Case form. Check Whytap before retrying. Never send a secret in chat.", isError: true)
            }
            return Self.textResult("Whytap Case is unavailable. Open the Whytap app, unlock Case and try again.", isError: true)
        }
        return Self.format(request, response, arguments: arguments)
    }

    private enum Prepared {
        case invalid([String: Any])
        case valid(CaseBrokerRequest)
    }

    private static func prepare(name: String, arguments: [String: Any]) -> Prepared {
        let request: CaseBrokerRequest
        switch name {
        case "case_list_projects":
            guard arguments.isEmpty else { return .invalid(textResult("Expected no arguments.", isError: true)) }
            request = .listProjects
        case "case_list_keys":
            guard let filters = arguments as? [String: String], filters.keys.allSatisfy({ ["project", "query"].contains($0) })
            else { return .invalid(textResult("Expected only optional project and query strings.", isError: true)) }
            request = .listKeys(project: filters["project"])
        case "case_create_project":
            guard arguments.count == 1, let rawName = arguments["project"] as? String,
                  let name = CaseProjectInfo.mcpName(rawName)
            else { return .invalid(projectError("invalid_project_name", "Provide only a project name of 1–48 characters on one line.")) }
            request = .createProject(name: name)
        case "case_open_key_form":
            guard let fields = arguments as? [String: String],
                  fields.keys.allSatisfy({ ["project", "name", "description"].contains($0) }),
                  let project = fields["project"] else { return .invalid(invalidDraft()) }
            let draft = CaseKeyDraft(project: project, name: fields["name"], description: fields["description"])
            guard draft.isValid else { return .invalid(invalidDraft()) }
            request = .openKeyForm(draft)
        default: return .invalid(textResult("Unknown tool.", isError: true))
        }
        return .valid(request)
    }

    private static func format(_ request: CaseBrokerRequest, _ response: CaseBrokerResponse,
                               arguments: [String: Any]) -> [String: Any] {
        switch (request, response) {
        case (.createProject(let name), .projectCreated):
            var result = textResult("Created an empty Case project.", isError: false)
            result["structuredContent"] = ["project": name, "created": true]
            return result
        case (.createProject, .denied(reason: .invalidProjectName)):
            return projectError("invalid_project_name", "Provide a valid Case project name.")
        case (.createProject, .denied(reason: .projectAlreadyExists)):
            return projectError("project_already_exists", CaseCommand.describe(.projectAlreadyExists))
        case (.createProject, .denied(reason: .projectCreationDenied)):
            return projectError("access_denied", "Creating projects requires Case access to all current and future projects.")
        case (.createProject, .denied(reason: .projectSaveFailed)):
            return projectError("project_save_failed", "Could not save the Case project.")
        case (.createProject, .denied(reason: .vaultUnavailable)):
            return projectError("vault_unavailable", "Case is unavailable. Check your connection in Whytap Case.")
        case (.openKeyForm, .keyFormAccepted):
            return textResult("Case accepted the draft. Nothing was saved. Unlock Case if prompted, enter the value in Case and choose Add Key.", isError: false)
        case (.openKeyForm, .denied(reason: .keyFormUnavailable)):
            return textResult("Case is busy or unavailable. Wait for the user to finish or cancel the current form.", isError: true)
        case (.openKeyForm, .denied(reason: .unknownProject)):
            return textResult("No unique authorized project with that exact name. Check case_list_projects. Do not select another project.", isError: true)
        case (.openKeyForm, .denied(reason: .invalidKeyDraft)):
            return invalidDraft()
        case (.openKeyForm, .denied(reason: .vaultUnavailable)):
            return textResult("Case is unavailable. Open Case in Whytap and check the connection under Connect.", isError: true)
        case (.listProjects, .projects(let projects)):
            if projects.isEmpty { return textResult("No projects.", isError: false) }
            return textResult(projects.map {
                "\(Self.oneLine($0.name)) — \(Self.oneLine($0.description)) (\($0.keyCount) keys)"
            }.joined(separator: "\n"), isError: false)
        case (.listKeys, .keys(let keys)):
            let terms = (arguments["query"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            let matching = keys.filter { key in
                let metadata = "\(key.name) \(key.description) \(key.project)"
                return terms.allSatisfy {
                    metadata.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
            }
            if matching.isEmpty {
                return textResult(terms.isEmpty ? "No keys." : "No matching keys. Try another query or omit project.", isError: false)
            }
            return textResult(matching.map {
                "\(Self.oneLine($0.name)) — \(Self.oneLine($0.description))"
                    + (arguments["project"] is String ? "" : " [\(Self.oneLine($0.project))]")
            }.joined(separator: "\n"), isError: false)
        case (_, .denied(let reason)):
            return textResult("Access denied: \(CaseCommand.describe(reason)). "
                + "Register this app in Whytap -> Case -> Connect.", isError: true)
        default:
            return textResult("Unexpected answer from the Whytap Case broker.", isError: true)
        }
    }

    static let allowlistTool: AppControlValue = AppControlMCPServer.value(jsonObject: [
        "name": "case_request_allowlist",
        "description": "Ask the user to grant persistent Bypass for specific Case keys. Include exact project and key names from one or more projects in a single request. The user chooses recipients and confirms in Whytap. Returns status only. Never send values, recipients or commands.",
        "inputSchema": [
            "type": "object", "additionalProperties": false, "required": ["keys"],
            "properties": [
                "keys": [
                    "type": "array", "minItems": 1, "maxItems": CaseAllowlistKey.maxKeys, "uniqueItems": true,
                    "items": [
                        "type": "object", "additionalProperties": false, "required": ["project", "name"],
                        "properties": [
                            "project": ["type": "string", "minLength": 1, "maxLength": CaseProjectInfo.maxNameCharacters,
                                        "description": "Exact Case project name. No patterns."],
                            "name": ["type": "string", "minLength": 1, "maxLength": 64,
                                     "pattern": CaseKeyDraft.namePattern, "description": "Exact key name only."]
                        ]
                    ]
                ]
            ]
        ],
        "annotations": [
            "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false
        ]
    ])

    /// Waiting for an authorization decision requires an interruptible transport.
    /// The sequential Case-only server must not dispatch this operation.
    func requestAllowlist(arguments: [String: AppControlValue], cancellation: AppControlCancellation?) -> [String: Any] {
        guard let keys = Self.allowlistSelection(arguments) else { return Self.invalidAllowlist() }
        guard let client = client as? CancellableCaseBrokerCalling, cancellation?.isCancelled != true else {
            return Self.allowlistResult(nil)
        }
        let response = try? client.send(.requestAllowlist(keys), cancellation: cancellation)
        return Self.allowlistResult(response)
    }

    private static func allowlistSelection(_ arguments: [String: AppControlValue]) -> [CaseAllowlistKey]? {
        guard arguments.count == 1, let rows = arguments["keys"]?.array,
              (1...CaseAllowlistKey.maxKeys).contains(rows.count)
        else { return nil }
        var keys: [CaseAllowlistKey] = []
        for row in rows {
            guard let item = row.object, item.count == 2,
                  let project = item["project"]?.string, let name = item["name"]?.string
            else { return nil }
            keys.append(CaseAllowlistKey(project: project, name: name))
        }
        return CaseAllowlistKey.isValid(keys) ? keys : nil
    }

    private static func invalidAllowlist() -> [String: Any] {
        projectError("invalid_selection", "Provide distinct exact project and key names in keys. Omit recipients, values and patterns.")
    }

    private static func allowlistResult(_ response: CaseBrokerResponse?) -> [String: Any] {
        switch response {
        case .allowlistSaved:
            var result = textResult("Whytap saved the Case allowlist.", isError: false)
            result["structuredContent"] = ["status": "saved"]
            return result
        case .denied(let reason):
            let code: String
            switch reason {
            case .userDeclined: code = "declined"
            case .timedOut: code = "timed_out"
            case .projectSaveFailed: code = "save_failed"
            case .vaultUnavailable: code = "vault_unavailable"
            case .unknownProject, .unknownKey, .projectSelectionChanged: code = "selection_unavailable"
            default: code = "access_denied"
            }
            return projectError(code, "Whytap did not approve the Case allowlist. Do not retry automatically.")
        default:
            return projectError("allowlist_unconfirmed", "Could not confirm the Case allowlist. Do not retry automatically.")
        }
    }

    static let deletionInstructions = """
    Only on explicit user request, use case_delete_projects with exact project names and key counts from case_list_projects. Whytap asks the user to confirm the entire selection and its keys. Never confirm for them, retry automatically, or send secret values.
    """

    static let deletionTool: AppControlValue = .object([
        "name": .string("case_delete_projects"),
        "description": .string("Delete selected local Case projects and all their keys after one explicit confirmation in Whytap. Never include General. Use exact names and counts. No patterns."),
        "inputSchema": .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array([.string("projects")]),
            "properties": .object(["projects": .object([
                "type": .string("array"), "minItems": .int(1), "maxItems": .int(CaseProjectRemoval.maxProjects),
                "items": .object([
                    "type": .string("object"), "additionalProperties": .bool(false),
                    "required": .array([.string("name"), .string("keyCount")]),
                    "properties": .object([
                        "name": .object(["type": .string("string"), "minLength": .int(1),
                                         "maxLength": .int(CaseProjectInfo.maxNameCharacters)]),
                        "keyCount": .object(["type": .string("integer"), "minimum": .int(0)])
                    ])
                ])
            ])])
        ]),
        "annotations": .object(["readOnlyHint": .bool(false), "destructiveHint": .bool(true),
                                 "idempotentHint": .bool(false), "openWorldHint": .bool(false)])
    ])

    func deleteProjects(arguments: [String: AppControlValue], cancellation: AppControlCancellation?) -> [String: Any] {
        guard let projects = Self.selection(arguments) else { return Self.invalidSelection() }
        guard let client = client as? CancellableCaseBrokerCalling else {
            return Self.projectError("unavailable", "This helper cannot request project deletion.")
        }
        let response = try? client.send(.deleteProjects(projects), cancellation: cancellation)
        return Self.deletionResult(response, projects: projects)
    }

    private static func selection(_ arguments: [String: AppControlValue]) -> [CaseProjectRemoval]? {
        let rows = arguments["projects"]?.array ?? []
        let projects = rows.compactMap { row -> CaseProjectRemoval? in
            guard let item = row.object, item.count == 2, let name = item["name"]?.string,
                  let count = item["keyCount"]?.int else { return nil }
            return CaseProjectRemoval(name: name, keyCount: count)
        }
        guard arguments.count == 1, rows.count == projects.count, CaseProjectRemoval.isValid(projects) else {
            return nil
        }
        return projects
    }

    private static func invalidSelection() -> [String: Any] {
        projectError("invalid_selection", "Provide distinct exact names and current key counts. Do not include General.")
    }

    private static func deletionResult(_ response: CaseBrokerResponse?, projects: [CaseProjectRemoval]) -> [String: Any] {
        switch response {
        case .projectsDeleted:
            var result = textResult("Deleted \(projects.count) local Case project(s) and their keys.", isError: false)
            result["structuredContent"] = ["deletedProjects": projects.count]
            return result
        case .denied(let reason):
            let code: String
            switch reason {
            case .projectSelectionChanged, .unknownProject: code = "selection_changed"
            case .userDeclined: code = "declined"
            case .timedOut: code = "timed_out"
            case .projectSaveFailed: code = "save_failed"
            case .vaultUnavailable: code = "vault_unavailable"
            default: code = "access_denied"
            }
            return projectError(code, "Deletion not confirmed. \(CaseCommand.describe(reason)).")
        default:
            return projectError("deletion_unconfirmed", "Check case_list_projects. Do not retry automatically.")
        }
    }

    /// The native plugin uses the MCP validators and public results in process.
    /// No synchronous socket round trip to the app's own main actor.
    // WHY: .project-docs/decisions/2026-12-19-native-agent-plugin.md
    @MainActor
    public static func callFromAgent(_ input: AppControlRequest,
                                     send: @MainActor (CaseBrokerRequest) async -> CaseBrokerResponse) async -> AppControlResponse {
        let result: [String: Any]
        var names: [String]?
        var denial: CaseDenyReason?
        if input.operation == "case_request_allowlist" {
            if let keys = allowlistSelection(input.arguments) {
                result = allowlistResult(await send(.requestAllowlist(keys)))
            } else {
                result = invalidAllowlist()
            }
        } else if input.operation == "case_delete_projects" {
            if let projects = selection(input.arguments) {
                result = deletionResult(await send(.deleteProjects(projects)), projects: projects)
            } else {
                result = invalidSelection()
            }
        } else {
            guard let arguments = AppControlMCPServer.jsonObject(.object(input.arguments)) as? [String: Any] else {
                return .failure("invalid_arguments", "Provide a JSON object.")
            }
            switch prepare(name: input.operation, arguments: arguments) {
            case .invalid(let error): result = error
            case .valid(let request):
                let reply = await send(request)
                // Only the in-process Agent gets typed metadata. A query is
                // filtered by format(), so never attach the unfiltered keys.
                switch (request, reply) {
                case (.listKeys(.some), .keys(let keys)) where arguments["query"] == nil:
                    names = keys.map(\.name)
                case (.listProjects, .projects(let projects)): names = projects.map(\.name)
                case (_, .denied(let reason)): denial = reason
                default: break
                }
                result = format(request, reply, arguments: arguments)
            }
        }
        let response = AppControlMCPServer.value(jsonObject: result).object
        guard let text = response?["content"]?.array?.first?.object?["text"]?.string else {
            return .failure("unavailable", "No confirmed result from Case.")
        }
        var data = response?["structuredContent"]?.object ?? [:]
        guard response?["isError"] == .bool(false) else {
            return .failure(data["code"]?.string ?? denial?.rawValue ?? "case_error", text)
        }
        if let names { data["names"] = .array(names.map(AppControlValue.string)) }
        data["message"] = .string(text)
        return .success(.object(data))
    }

    private static func projectError(_ code: String, _ message: String) -> [String: Any] {
        var result = textResult(message, isError: true)
        result["structuredContent"] = ["code": code, "message": message]
        return result
    }

    private static func invalidDraft() -> [String: Any] {
        textResult("Use only project, optional name (e.g. DEPLOY_TOKEN) and optional short public description. Enter the secret only in Case.", isError: true)
    }

    private static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    private static func textResult(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    private func encode(_ object: [String: Any]) -> String? {
        guard let d = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { return nil }
        return s
    }
}
