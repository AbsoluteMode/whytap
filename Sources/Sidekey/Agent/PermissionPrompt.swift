import AppKit
import Combine

/// One action the agent wants to take, as the card shows it. Everything the
/// action will do must be readable here: an argument is either in the title or
/// in the details, never dropped.
struct PermissionPrompt: Equatable, Identifiable {
    /// Codex has no tool names for its own actions; these stand for them.
    static let commandTool = "Bash"
    static let filesTool = "Files"

    let id: String          // == the harness's request id
    let toolName: String
    /// Who an integration's action is aimed at ("Ирина\n@irina"), or the
    /// agent's own words about a command.
    let summary: String
    let inputJSON: String    // echoed on allow

    enum Kind: Equatable { case message, integration, command, files }
    let kind: Kind
    let heading: String
    let title: String
    let subtitle: String
    let detail: String
    let attachmentPath: String?
    let tool: ApprovalTool?
    var isGmail: Bool { tool?.service == "Gmail" }
    var isComputerAction: Bool { toolName == "mcp__whytap__" + AgentWorkCommand.macAction.name }
    // A tool such as delete_message also has kind .message. Preserve
    // its explicit verb in the heading.
    var isMessageDelivery: Bool {
        guard kind == .message, let action = SourceToolClassifier.words(verb).first else { return false }
        return ["send", "forward", "reply", "publish", "post"].contains(action)
    }
    var detailIsProse: Bool { kind == .message }

    /// Only the app's own final-control metadata or a classified delivery
    /// tool can enable a verb-specific voice command.
    var reviewIntent: LiveMacIntent? {
        if isComputerAction {
            guard let fields = try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8)) as? [String: Any],
                  let name = fields["Confirmation"] as? String else { return nil }
            return LiveMacIntent.reviewed.first { $0.title == name }
        }
        guard isMessageDelivery else { return nil }
        return ["publish", "post"].contains(SourceToolClassifier.words(verb).first ?? "") ? .publish : .send
    }

    init(id: String, toolName: String, summary: String, inputJSON: String) {
        self.id = id
        self.toolName = toolName
        self.summary = summary
        self.inputJSON = inputJSON
        let tool = ApprovalTool(name: toolName)
        self.tool = tool
        let decoded = try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8)) as? ApprovalFields.Object
        let input = decoded ?? [:]
        var fields = ApprovalFields(values: input)
        var file: String?
        var primary = ""
        var secondary = ""
        let content: String
        if let tool {
            heading = tool.heading
            kind = tool.isMessage ? .message : .integration
            if tool.service == "Gmail", input["payload"] != nil {
                let email = GmailApprovalPreview(json: inputJSON)
                primary = email.to
                secondary = email.subject
                content = email.detail
            } else if toolName == "mcp__notion__create_page",
                      let pages = input["pages"] as? [ApprovalFields.Object], pages.count == 1,
                      let page = pages.first, Set(page.keys).isSubset(of: ["properties", "content"]),
                      page["content"] == nil || page["content"] is String,
                      let properties = page["properties"] as? [String: String], properties.count == 1,
                      let (column, value) = properties.first, !value.isEmpty {
                // A database title column is user-defined. Keep its exact name
                // and literal text, even for a column named "html" or "due_at".
                primary = value
                if column != "title" { secondary = "Title property · " + column }
                fields.values.removeValue(forKey: "pages")
                content = ApprovalFields.sections(fields.lines, page["content"] as? String ?? "")
            } else {
                // A resolved Telegram chat may replace its internal routing ID.
                // Elsewhere keep the literal destination if a summary differs.
                let address = AgentNameIndex.targetKey(in: input)
                if let address, let target = input[address] {
                    let lines = summary.split(separator: "\n", maxSplits: 1)
                    if tool.service == "Telegram", ["chat", "chat_id", "chatId"].contains(address),
                       let literal = AgentNameIndex.scalar(target), Int64(literal) != nil {
                        // Only the chat index supplies a name plus handle/ID.
                        // A bare description must never replace a destination.
                        primary = lines.count == 2 ? String(lines[0]) : literal
                        if lines.count == 2 { secondary = String(lines[1]) }
                        fields.values.removeValue(forKey: address)
                    } else if let first = lines.first {
                        primary = String(first)
                        if lines.count == 2 { secondary = String(lines[1]) }
                        if ApprovalFields.render(target) == summary { fields.values.removeValue(forKey: address) }
                    }
                }
                if tool.service == "Telegram", tool.isMessage { file = fields.take(["path"]) }
                // Personal Gmail sends carry an array of plain addresses.
                // Put all recipients above the subject, including long lists.
                if primary.isEmpty, tool.service == "Gmail", tool.isMessage,
                   let addresses = input["to"] as? [String], !addresses.isEmpty,
                   addresses.allSatisfy({ !$0.isEmpty }) {
                    primary = ApprovalFields.render(addresses)
                    fields.values.removeValue(forKey: "to")
                }
                if primary.isEmpty {
                    let titles = ["title", "subject", "summary", "name", "title_ru", "title_en"]
                    let targets = ["to", "recipient", "channel", "email", "chat", "user_email"]
                    primary = fields.take((tool.isMessage ? targets + titles : titles + targets)
                        + ["file_name", "filename", "path", "repository_full_name", "project_id", "url"]) ?? ""
                    if primary.isEmpty, !summary.isEmpty { primary = summary }
                }
                if secondary.isEmpty, !primary.isEmpty, tool.isMessage {
                    secondary = fields.take(["subject", "title"]) ?? ""
                }
                if Self.isResponseSelector(toolName, input: input) { fields.values.removeValue(forKey: "response_fields") }
                // Only unlabel a literal message body. Other strings may be
                // patches, source code, a commit message or the name of a field.
                let prose = tool.isMessage && input["content_type"] == nil && input["mime_type"] == nil
                    ? fields.take(["text", "message", "body", "content", "caption", "comment"]) : nil
                content = ApprovalFields.sections(fields.lines, prose ?? "")
            }
        } else if toolName == Self.filesTool {
            kind = .files
            let changes = input["changes"] as? [ApprovalFields.Object] ?? []
            let kinds = Set(changes.map { $0["kind"] as? String ?? "" })
            let verb = kinds == ["add"] ? "Create" : kinds == ["delete"] ? "Delete"
                : kinds.count > 1 ? "Change" : "Edit"
            heading = changes.count > 1 ? "\(verb) \(changes.count) files" : "\(verb) file"
            if changes.count == 1, let path = changes.first?["path"] as? String {
                primary = (path as NSString).lastPathComponent
            }
            if !changes.isEmpty { fields.values.removeValue(forKey: "changes") }
            let edits = changes.map { change -> String in
                var item = ApprovalFields(values: change)
                let path = item.take(["path"]) ?? ""
                let operation = item.take(["kind"]) ?? ""
                let named = ["add": "Create", "delete": "Delete", "update": "Edit"][operation]
                let prefix = kinds.count > 1 || named == nil ? (named ?? operation) : ""
                let diff = item.take(["diff"]) ?? ""
                if change["diff"] as? String == "" { item.values.removeValue(forKey: "diff") }
                return [prefix, path, item.lines, diff].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            content = ApprovalFields.sections(fields.lines, edits.joined(separator: "\n\n"), summary)
        } else if ["Write", "Edit", "NotebookEdit"].contains(toolName) {
            kind = .files
            heading = toolName == "Write" ? "Write file" : "Edit file"
            let path = fields.take(["file_path", "notebook_path"]) ?? ""
            primary = (path as NSString).lastPathComponent
            var change = ""
            if let old = input["old_string"] as? String, let new = input["new_string"] as? String {
                fields.values.removeValue(forKey: "old_string")
                fields.values.removeValue(forKey: "new_string")
                change = Self.marked(old, "- ") + "\n" + Self.marked(new, "+ ")
            } else if let text = fields.take(["content"]) { change = text }
            content = ApprovalFields.sections(path, fields.lines, change)
        } else {
            kind = .command
            heading = toolName == Self.commandTool ? "Run command" : Self.sentence(toolName)
            let command = fields.take(["command"]) ?? ""
            let note = summary.isEmpty || summary == command || summary == toolName ? "" : "Agent’s note: " + summary
            if !note.isEmpty, input["description"] as? String == summary { fields.values.removeValue(forKey: "description") }
            content = ApprovalFields.sections(command, fields.lines, note)
        }
        title = primary
        subtitle = secondary
        attachmentPath = file
        detail = decoded == nil ? inputJSON : content
    }

    private static func isResponseSelector(_ name: String, input: ApprovalFields.Object) -> Bool {
        guard let (server, tool) = AgentActionPolicy.integrationTool(name), server == "codex_apps",
              input["response_fields"] is [String] else { return false }
        return ["gmail_", "google_drive_", "google_calendar_", "github_"].contains { tool.hasPrefix($0) }
    }

    var verb: String {
        if let tool { return tool.action }
        return heading
    }

    var icon: String {
        if let tool { return tool.symbol }
        if kind == .files { return heading.hasPrefix("Delete") ? "trash.fill" : "doc.text.fill" }
        return toolName == Self.commandTool ? "terminal.fill" : "gearshape.fill"
    }

    /// "send_message" → "Send message".
    static func sentence(_ name: String) -> String {
        let text = SourceToolClassifier.words(name).joined(separator: " ")
        guard !text.isEmpty else { return name }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func marked(_ text: String, _ mark: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }.joined(separator: "\n")
    }

    static func plain(_ value: Any) -> String {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "yes" : "no" }
        if let scalar = value as? String { return scalar }
        if let number = value as? NSNumber { return number.stringValue }
        return pretty(value)
    }

    private static func pretty(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// One synchronous choice shared by Carbon, keyboard fallback and first-mouse clicks.
@MainActor
final class AgentApprovalKeys: ObservableObject {
    /// This policy survives key-up. voiceRequestID only describes the mic.
    @Published var spokenRequestID: String?
    @Published var voiceRequestID: String?
    /// Language of the current utterance, only for the fallback question.
    @Published var reviewInRussian = false
    var requiresSpeech: Bool { spokenRequestID != nil && spokenRequestID == prompt?.id }
    private let preferences: HotkeyPreferences
    init(preferences: HotkeyPreferences? = nil) { self.preferences = preferences ?? .shared }
    @Published private(set) var heldModifiers: NSEvent.ModifierFlags = []
    var optionHeld: Bool { heldModifiers == .option }
    @Published private(set) var armed = false
    private var commit: ((Bool) -> Void)?
    private var sampling: Task<Void, Never>?
    private(set) var presentation = UUID()
    private(set) var prompt: PermissionPrompt?

    func present(_ prompt: PermissionPrompt,
                 flags: @escaping () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags },
                 commit: @escaping (Bool) -> Void) {
        dismiss()
        self.prompt = prompt
        self.commit = commit
        let start = ContinuousClock.now
        // This non-key panel also works over other apps. Sample only the
        // modifier state while visible, without installing a keyboard tap.
        sampling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let held = flags().intersection([.command, .control, .option, .shift, .function])
                if self?.heldModifiers != held { self?.heldModifiers = held }
                if self?.armed == false, start.duration(to: .now) >= .milliseconds(500) {
                    self?.armed = true
                    if self?.requiresSpeech == true, self?.prompt?.isComputerAction == true {
                        NativeAgentDiagnostics.recordReview(.ready)
                    }
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { break }
            }
        }
    }

    func dismiss() {
        sampling?.cancel()
        sampling = nil
        commit = nil
        prompt = nil
        presentation = UUID()
        armed = false
        heldModifiers = []
    }

    func clearModifier() { heldModifiers = [] }

    func choose(_ allow: Bool, for ticket: UUID) {
        guard !allow || !requiresSpeech else { return }
        resolve(allow, for: ticket)
    }

    func confirmSpoken(_ request: PermissionPrompt, for ticket: UUID) {
        guard requiresSpeech, prompt == request, !AppState.shared.caseKeyApprovalActive else { return }
        resolve(true, for: ticket)
    }

    private func resolve(_ allow: Bool, for ticket: UUID) {
        guard ticket == presentation, let action = commit, !allow || armed else { return }
        if requiresSpeech, prompt?.isComputerAction == true {
            NativeAgentDiagnostics.recordReview(allow ? .allowed : .denied)
        }
        // Invalidate every other input route before a reentrant provider reply.
        dismiss()
        action(allow)
    }

    func handle(keyCode: UInt32, flags: NSEvent.ModifierFlags, repeating: Bool,
                caseKeyActive: Bool = false) -> Bool {
        guard !HotkeyRecordingCapture.isActive, !caseKeyActive, commit != nil, let allow = preferences.confirmations.agentDecision(keyCode: keyCode, flags: flags) else { return false }
        if !repeating { choose(allow, for: presentation) }
        return true
    }
}

/// The configured answers while a card is on screen. They work from any app, so the card
/// never takes the keyboard away from what the user is typing.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
@MainActor
final class AgentApprovalHotkeys {
    private var monitors: [CarbonHotkeyMonitor] = []
    private var observation: AnyCancellable?
    private var registration = 0
    private let acceptID: UInt32
    private let declineID: UInt32

    init(acceptID: UInt32 = CarbonHotkeyMonitor.agentAcceptHotKeyID,
         declineID: UInt32 = CarbonHotkeyMonitor.agentDeclineHotKeyID) {
        self.acceptID = acceptID
        self.declineID = declineID
    }

    /// A chord already down when the queue advances needs a release first.
    final class Press {
        private var down: Bool
        init(down: Bool) { self.down = down }
        func begin() -> Bool {
            guard !down else { return false }
            down = true
            return true
        }
        func end() { down = false }
    }

    /// False when macOS refused a shortcut (another app holds it).
    func start(includeAccept: Bool = true, _ decide: @escaping @MainActor (Bool) -> Void) -> Bool {
        stop()
        let preferences = HotkeyPreferences.shared
        observation = preferences.$confirmations.removeDuplicates().dropFirst().sink { [weak self] shortcuts in
            guard let self else { return }
            self.release()
            let revision = self.registration
            // Let Save release tool keys before registering a swapped chord.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.registration == revision else { return }
                _ = self.register(shortcuts, includeAccept: includeAccept, decide)
            }
        }
        return register(preferences.confirmations, includeAccept: includeAccept, decide)
    }

    private func register(_ shortcuts: ConfirmationShortcuts, includeAccept: Bool,
                          _ decide: @escaping @MainActor (Bool) -> Void) -> Bool {
        let revision = registration
        let pairs = [(shortcuts.accept, acceptID, true), (shortcuts.decline, declineID, false)]
        for (combo, id, allow) in pairs {
            if allow && !includeAccept { continue }
            let press = Press(down: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(combo.keyCode)))
            let monitor = CarbonHotkeyMonitor(
                keyCode: combo.keyCode, modifiers: combo.modifiers, hotKeyIDValue: id,
                onHotkey: { [weak self] in MainActor.assumeIsolated {
                    guard self?.registration == revision, !HotkeyRecordingCapture.isActive,
                          press.begin() else { return }
                    decide(allow)
                } },
                onHotkeyReleased: { MainActor.assumeIsolated { press.end() } },
                shouldSuppress: { MainActor.assumeIsolated { AppState.shared.caseKeyApprovalActive } }
            )
            do { try monitor.start() } catch { release(); return false }
            monitors.append(monitor)
        }
        return true
    }

    func stop() {
        observation = nil
        release()
    }

    private func release() {
        registration &+= 1
        monitors.forEach { $0.stop() }
        monitors = []
    }
}
