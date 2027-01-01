import AppKit
import Foundation

/// How a local server process gets its PATH and command. A GUI app inherits a
/// minimal PATH, so `npx`, `uvx` or `docker` are found through the login shell.
struct SourceProcessEnvironment: Sendable {
    var resolve: @Sendable (String) async -> String?
    var base: @Sendable () async -> [String: String]

    static let inheritedNames: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
                                              "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"]

    static let live = SourceProcessEnvironment(
        resolve: { command in
            if command.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: command) ? command : nil }
            guard !command.contains("/") else { return nil }
            let path = await LoginPath.shared.value()
            for directory in path.split(separator: ":") {
                let candidate = String(directory) + "/" + command
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
            return nil
        },
        base: {
            // Model keys and other app secrets are never added: only these names.
            var values = ProcessInfo.processInfo.environment.filter { inheritedNames.contains($0.key) }
            values["PATH"] = await LoginPath.shared.value()
            return values
        })

    /// The login shell's PATH, read once per launch (bounded to 5 s).
    actor LoginPath {
        static let shared = LoginPath()
        private var cached: String?
        static let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        func value() async -> String {
            if let cached { return cached }
            let found = await Task.detached(priority: .utility) { () -> String? in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
                process.arguments = ["-lc", "printf '%s' \"$PATH\""]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch { return nil }
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timer)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                let path = String(decoding: data.prefix(16_384), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return path.isEmpty ? nil : path
            }.value
            var parts = (found ?? Self.fallback).split(separator: ":").map(String.init)
            for extra in Self.fallback.split(separator: ":").map(String.init) where !parts.contains(extra) { parts.append(extra) }
            let joined = parts.joined(separator: ":")
            cached = joined
            return joined
        }
    }
}

/// Sources the user connected for the Agent: the manifest (no secret values),
/// Keychain secrets, live MCP clients and each source's status.
///
/// Servers start lazily (on Check or the first Agent call), stop after
/// 10 idle minutes, on sleep, and with the app (parent-death guard).
///
/// Approval is checked at the current generation: every connection re-lists
/// the tools (pinning) before any call, a list_changed notice holds them until
/// a newer list is applied, and enablement, the live client and the tool's
/// approved pin are checked again right before each proof or Agent call.
/// Removing or turning off a source revokes it at once and discards answers
/// still in flight. One access decision governs the connector. Sending also
/// requires a fresh confirmation for the specific outgoing message or file.
/// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
@MainActor
final class SourcesController: ObservableObject {
    static let shared = SourcesController()

    /// A proposal waits in memory for explicit review. Never persist or run
    /// a client-supplied transport on receipt of a plugin request.
    @Published private(set) var proposals: [AgentConnectorProposal] = []

    func enqueueProposal(_ proposal: AgentConnectorProposal) {
        if !proposals.contains(where: { $0.matches(proposal) }) {
            proposals.append(proposal)
        }
    }

    func dismissProposal(_ id: String) {
        proposals.removeAll { $0.id == id }
    }

    func acceptProposal(_ id: String, onFailure: (String) -> Void = { _ in }) async -> String? {
        guard isEnabled, let proposal = proposals.first(where: { $0.id == id }) else { return nil }
        dismissProposal(id)
        let added = await add(proposal.draft, onFailure: onFailure)
        if added == nil { enqueueProposal(proposal) }
        return added
    }

    static let readTimeout: TimeInterval = 10
    static let proofTimeout: TimeInterval = 15
    static let resultLimit = 24_000
    static let idleSeconds: TimeInterval = 600

    @Published private(set) var sources: [SourceRecord] = []
    @Published private(set) var statuses: [String: SourceStatus] = [:]
    @Published private(set) var error: String?

    let fileURL: URL
    private let keyStore: ProviderKeyStore
    private let credentials: ConnectorCredentials
    var signIn: @MainActor (ConnectorOAuthConfig, ConnectorBrowser) async throws -> ConnectorOAuthToken = ConnectorOAuth.signIn
    /// Every Keychain access (read, write, delete, presence) goes through
    /// this: nil while the feature is gated off, so an off controller never
    /// reaches the store. WHY: .project-docs/decisions/2026-11-27-agent-sources-gated.md
    private var keys: ProviderKeyStore? { isEnabled ? keyStore : nil }
    private let classifier: SourceToolModelClassifier?
    private let session: URLSession
    private let environment: SourceProcessEnvironment
    private var clients: [String: MCPClient] = [:]
    private var connecting: [String: Task<MCPClient, Error>] = [:]
    /// The client and list epoch whose tools were applied (pinning, classes).
    /// A call is sent only on that client while it still has that epoch.
    private struct Validation: Equatable { let client: ObjectIdentifier; let epoch: Int }
    private var validated: [String: Validation] = [:]
    /// Bumped by stop, disable, remove, new values and every access
    /// change. Work started under an older generation must not publish,
    /// apply or call anything, and its lease is revoked at once.
    private var generations: [String: Int] = [:]
    private var leases: [String: SourceLease] = [:]
    /// Runs a folder call (tests may hold it to revoke during a read).
    var folderReader: @Sendable (FolderSource, String, MCPValue) async throws -> MCPToolResult = { folder, tool, arguments in
        try await SourcesController.folderCall(folder, tool: tool, arguments: arguments)
    }
    private var masks: [String: SourceSecretMask] = [:]
    private var lastUsed: [String: Date] = [:]
    private var exits: [String: [Date]] = [:]
    private var idle: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?
    private(set) var hasLoadedManifest = false

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("whytap", isDirectory: true)
            .appendingPathComponent("assistant", isDirectory: true)
    }

    /// False while the feature is gated off: nothing is loaded, saved, stored
    /// in Keychain, connected or offered to the Agent.
    /// WHY: .project-docs/decisions/2026-11-27-agent-sources-gated.md
    let isEnabled: Bool

    init(enabled: Bool = AgentSourcesGate.isEnabled,
         directory: URL = SourcesController.defaultDirectory, keys: ProviderKeyStore = ProviderKeyStore(),
         classifier: SourceToolModelClassifier? = .agentModel, session: URLSession = .shared,
         environment: SourceProcessEnvironment = .live) {
        isEnabled = enabled
        fileURL = directory.appendingPathComponent("sources.json")
        credentials = ConnectorCredentials(keys: keys)
        self.keyStore = keys; self.classifier = classifier; self.session = session; self.environment = environment
    }

    // MARK: - Manifest

    func loadIfNeeded() {
        guard isEnabled, !hasLoadedManifest else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            sources = try JSONDecoder().decode([SourceRecord].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            // A new installation. An unreadable or damaged list must never
            // be replaced with a fresh one by an incoming connector.
        } catch {
            self.error = "Couldn’t read the connector list. Check the file and try again."
            return
        }
        hasLoadedManifest = true
        error = nil
        for source in sources { statuses[source.id] = initialStatus(source) }
        if sleepObserver == nil {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in await self?.stopAll() }
                }
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard isEnabled, hasLoadedManifest else { return false }
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(sources).write(to: fileURL, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            if error != nil { error = nil }
            return true
        } catch {
            self.error = "Couldn’t save the connector list."
            return false
        }
    }

    private func update(_ id: String, _ change: (inout SourceRecord) -> Void) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        change(&sources[index])
        save()
    }

    func record(_ id: String) -> SourceRecord? { sources.first { $0.id == id } }

    // MARK: - Generations

    private func generation(_ id: String) -> Int { generations[id] ?? 0 }

    /// Revokes everything started under the current generation, synchronously:
    /// the lease a client checks when it dispatches a call is revoked here.
    private func bump(_ id: String) {
        leases[id]?.revoke()
        leases[id] = SourceLease()
        generations[id] = generation(id) + 1
    }

    private func lease(_ id: String) -> SourceLease {
        if let lease = leases[id] { return lease }
        let lease = SourceLease()
        leases[id] = lease
        return lease
    }

    // MARK: - Known values

    /// This source's secret values, masked out of every server text before it
    /// reaches Settings, the manifest or a model.
    func mask(_ id: String) -> SourceSecretMask {
        if let mask = masks[id] { return mask }
        guard let record = record(id) else { return SourceSecretMask([]) }
        if let service = record.service, isEnabled {
            let mask = credentials.mask(id, service)
            masks[id] = mask
            return mask
        }
        let mask = SourceSecretMask(record.secretNames.compactMap {
            keys?.read(account: SourceRecord.keychainAccount(source: id, name: $0))
        })
        masks[id] = mask
        return mask
    }

    /// The one way an error reaches a status line: known values masked.
    private func message(_ error: Error, id: String) -> String {
        if record(id)?.service != nil, case .unauthorized = error as? MCPError {
            return "Access was refused. Check your permissions or remove this connector and sign in again."
        }
        return mask(id).error(error as? MCPError ?? .notConnected).message
    }

    /// The source still exists, is on, and nothing revoked it since `generation`.
    private func isCurrent(_ id: String, _ generation: Int) -> Bool {
        record(id)?.enabled == true && self.generation(id) == generation
    }

    // MARK: - Settings actions

    /// An import or plugin proposal can neither supply personal
    /// credentials nor select the host that receives them.
    func connectService(_ service: ConnectorService, clientID: String? = nil, clientSecret: String? = nil,
                        label: String = "", browser: ConnectorBrowser = .system) async throws {
        guard isEnabled, let endpoint = service.endpoint,
              let config = service.configuration(clientID: clientID, clientSecret: clientSecret) else {
            throw ConnectorOAuthError.configuration
        }
        loadIfNeeded()
        guard hasLoadedManifest else { throw SetupError(message: error ?? "Couldn’t read your connectors.") }
        let alias = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard alias.count <= 40, alias.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !SourceCredentialPolicy.isSecretLooking(alias) else {
            throw SetupError(message: "Use a short account label such as Work. Keep credentials out of this field.")
        }
        let name = alias.isEmpty ? service.title : service.title + " · " + alias
        let token = try await signIn(config, browser)
        try Task.checkCancellation()
        let id = Self.newID(name: service.rawValue, existing: Set(sources.map(\.id)))
        let record = SourceRecord(id: id, name: Self.uniqueName(name, existing: sources.map(\.name)),
                                  kind: .custom, transport: .http(url: endpoint.absoluteString), service: service)
        do { try credentials.save(token, id: id, service: service) }
        catch { throw SetupError(message: "Couldn’t save the sign-in in Keychain.") }
        sources.append(record)
        guard save() else {
            sources.removeAll { $0.id == id }
            try? credentials.remove(id, service)
            throw SetupError(message: error ?? "Couldn’t save this connector.")
        }
        statuses[id] = .connecting
        Task { await check(id) }
    }

    private struct SetupError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Adds a source, stores its secrets in Keychain and checks it. A draft
    /// that breaks the credential policy is refused here too.
    @discardableResult
    func add(_ draft: SourceDraft) async -> String? {
        await add(draft) { self.error = $0 }
    }

    // Manual additions close their sheet immediately. Review stays open and
    // needs only the failure of its own attempt, even if the list has an error.
    private func add(_ draft: SourceDraft, onFailure: (String) -> Void) async -> String? {
        guard isEnabled else { return nil }
        loadIfNeeded()
        guard hasLoadedManifest else { onFailure(error ?? "Couldn’t read your connectors."); return nil }
        if let problem = draft.credentialProblem { onFailure(problem); return nil }
        let id = Self.newID(name: draft.name, existing: Set(sources.map(\.id)))
        var record = SourceRecord(id: id, name: Self.uniqueName(draft.name, existing: sources.map(\.name)),
                                  kind: draft.kind, importedFrom: draft.importedFrom, transport: draft.transport,
                                  environment: draft.environment, headers: draft.headers)
        record.proof = draft.proof
        if case .folder(let path) = draft.transport {
            // The folder as selected: its real path and identity, checked at every open.
            guard let identity = FolderSource.identify(path) else { onFailure("That folder can’t be read."); return nil }
            record.transport = .folder(path: identity.path)
            record.folder = identity
            record.tools = FolderSource.tools
        }
        var savedAccounts: [String] = []
        do {
            for (name, value) in draft.secrets where !value.isEmpty && record.secretNames.contains(name) {
                let account = SourceRecord.keychainAccount(source: id, name: name)
                try keys?.save(value, account: account)
                savedAccounts.append(account)
            }
        } catch {
            for account in savedAccounts { try? keys?.delete(account: account) }
            onFailure("Couldn’t save a value in Keychain.")
            return nil
        }
        sources.append(record)
        guard save() else {
            sources.removeAll { $0.id == id }
            for account in savedAccounts { try? keys?.delete(account: account) }
            onFailure(error ?? "Couldn’t save this connector.")
            return nil
        }
        await check(id)
        return id
    }

    func setEnabled(_ enabled: Bool, id: String) async {
        await setAccess(enabled ? .readOnly : .off, id: id)
    }

    /// Access changes revoke pending calls and outstanding send approvals.
    /// No server restart or proof call is needed between two active modes.
    func setAccess(_ access: SourceAccess, id: String) async {
        guard isEnabled, let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let previous = sources[index]
        guard access != previous.access, access != .askBeforeSending || previous.supportsSending else { return }
        bump(id)
        sources[index].access = access
        if !save(), access == .askBeforeSending || !previous.enabled {
            // A failed save must not grant new access.
            sources[index] = previous
            return
        }
        if access == .off {
            masks[id] = nil
            statuses[id] = .off
            await stop(id)
        } else if !previous.enabled || statuses[id] == .connecting {
            await check(id)
        } else if previous.readTools.isEmpty, let current = record(id) {
            if case .warning = statuses[id] { statuses[id] = readyStatus(current, proof: nil) }
            if case .connected = statuses[id] { statuses[id] = readyStatus(current, proof: nil) }
        }
    }

    /// Revokes first (the record, its generation, the Agent's access), then
    /// stops the server and deletes its Keychain values.
    func remove(_ id: String) async {
        guard let record = record(id) else { return }
        bump(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        validated[id] = nil
        masks[id] = nil
        exits[id] = nil
        save()
        if let service = record.service {
            do { try credentials.remove(id, service) }
            catch { self.error = "Couldn’t remove the sign-in from Keychain." }
        }
        await stop(id)
        for name in record.secretNames { try? keys?.delete(account: SourceRecord.keychainAccount(source: id, name: name)) }
    }

    func setSecret(_ value: String, name: String, id: String) async {
        guard isEnabled, let record = record(id), record.service == nil, record.secretNames.contains(name) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty { try keys?.delete(account: SourceRecord.keychainAccount(source: id, name: name)) }
            else { try keys?.save(trimmed, account: SourceRecord.keychainAccount(source: id, name: name)) }
        } catch { self.error = "Couldn’t save a value in Keychain." }
        masks[id] = nil
        await stop(id)
        await check(id)
    }

    func hasSecret(_ name: String, id: String) -> Bool {
        keys?.hasKey(account: SourceRecord.keychainAccount(source: id, name: name)) ?? false
    }

    // MARK: - Connect, classify, prove

    /// Connects, lists tools (pinning), classifies new ones and runs the proof call.
    func check(_ id: String) async {
        guard isEnabled else { return }
        loadIfNeeded()
        guard let record = record(id) else { return }
        guard record.enabled else { statuses[id] = .off; return }
        let missing = missingSecrets(record)
        guard missing.isEmpty else { statuses[id] = .needsValue(missing.map(Self.displayName)); return }
        statuses[id] = .connecting
        exits[id] = nil
        await stop(id)
        let generation = generation(id)
        if case .folder = record.transport {
            guard let folder = FolderSource(record: record), folder.openRoot() != nil else {
                statuses[id] = .failed(FolderSource.missingReason); return
            }
            let count = try? await MCPDeadline.run(until: Date().addingTimeInterval(Self.proofTimeout),
                                                   timeout: .timedOut(seconds: Int(Self.proofTimeout))) { try folder.countFiles() }
            guard isCurrent(id, generation) else { return }
            guard let count else { statuses[id] = .failed(MCPError.timedOut(seconds: Int(Self.proofTimeout)).message); return }
            applyTools(FolderSource.tools, to: id, suggestion: nil)
            statuses[id] = .ready("Works · \(count >= FolderSource.maxFiles ? "\(FolderSource.maxFiles)+" : String(count)) text files")
            return
        }
        do {
            let client = try await client(for: id, generation: generation)
            try await validate(id, client: client, generation: generation)
            let proof = await runProof(id, client: client, generation: generation)
            guard isCurrent(id, generation), let current = self.record(id) else { return }
            statuses[id] = readyStatus(current, proof: proof)
        } catch {
            // A disable, removal or new check while connecting wins.
            guard isCurrent(id, generation) else { return }
            statuses[id] = .failed(message(error, id: id))
            await stop(id)
        }
    }

    /// Lists the client's tools and applies them (pinning, classes). Until it
    /// succeeds on this client and generation, its tools cannot be called.
    private func validate(_ id: String, client: MCPClient, generation: Int) async throws {
        validated[id] = nil
        // Known values are masked from tool metadata before it is pinned,
        // stored, classified or shown; a tool whose name carries one is dropped.
        // A list is applied only if it is still the client's current list
        // after every await (the list itself and the classification); a list
        // overtaken by a change notice is read again, at most three times.
        let mask = mask(id)
        for _ in 0..<3 {
            let (tools, epoch) = try await client.listTools(timeout: 20, transform: { mask.tool($0) })
            guard isCurrent(id, generation), clients[id] === client else { throw MCPError.cancelled }
            guard await client.currentEpoch == epoch else { continue }
            guard let suggestion = try await classify(id, tools, client: client, generation: generation) else { continue }
            guard await client.currentEpoch == epoch, isCurrent(id, generation), clients[id] === client else { continue }
            // No await between this check and applying: the list applied is the current one.
            applyTools(tools, to: id, suggestion: suggestion.value)
            validated[id] = Validation(client: ObjectIdentifier(client), epoch: epoch)
            return
        }
        throw MCPError.cancelled
    }

    private struct Classified { let value: SourceToolModelClassifier.Suggestion? }

    /// The model suggestion for the tools nothing else settles, or nil when
    /// the source was revoked meanwhile (the caller then reads the list again
    /// or stops).
    private func classify(_ id: String, _ tools: [MCPToolInfo], client: MCPClient, generation: Int) async throws -> Classified? {
        guard let record = record(id) else { throw MCPError.cancelled }
        if record.service != nil { return Classified(value: nil) }
        let fresh = tools.filter { tool in record.decisions[tool.name]?.pinHash != tool.pinHash }
        let undecided = SourceToolClassifier.undecided(fresh, presets: [:])
        var suggestion: SourceToolModelClassifier.Suggestion?
        let needsProof = record.proof == nil && record.neverConnected
        if let classifier, !undecided.isEmpty || (needsProof && !tools.isEmpty) {
            suggestion = await classifier.run(undecided.isEmpty ? tools : undecided)
            guard isCurrent(id, generation), clients[id] === client else { throw MCPError.cancelled }
        }
        return Classified(value: suggestion)
    }

    /// The live client's current list is the one applied.
    private func isValidated(_ id: String, _ client: MCPClient) async -> Bool {
        guard let epoch = await client.currentEpoch else { return false }
        return validated[id] == Validation(client: ObjectIdentifier(client), epoch: epoch)
    }

    /// Keep a classification only for the exact tool seen before. A change
    /// makes old calls stale and the current connector policy applies anew.
    private func applyTools(_ tools: [MCPToolInfo], to id: String, suggestion: SourceToolModelClassifier.Suggestion?) {
        update(id) { record in
            var decisions: [String: SourceToolDecision] = [:]
            for tool in tools {
                if let service = record.service {
                    decisions[tool.name] = SourceToolDecision(toolClass: service.canRead(tool) ? .read : .outward,
                                                              origin: .preset, pinHash: tool.pinHash)
                    continue
                }
                if var old = record.decisions[tool.name], old.pinHash == tool.pinHash {
                    old.needsReview = false
                    decisions[tool.name] = old
                    continue
                }
                let (toolClass, origin) = SourceToolClassifier.classify(tool, preset: nil, model: suggestion?.classes[tool.name])
                decisions[tool.name] = SourceToolDecision(toolClass: toolClass, origin: origin, pinHash: tool.pinHash)
            }
            record.tools = tools
            record.decisions = decisions
            if record.askBeforeSending == true && !record.supportsSending { record.access = .readOnly }
            record.neverConnected = false
            if record.proof == nil, let proof = suggestion?.proof { record.proof = proof }
        }
    }

    private enum ProofOutcome { case worked(String), failed(String), none }

    private func runProof(_ id: String, client: MCPClient, generation: Int) async -> ProofOutcome {
        guard let record = record(id) else { return .none }
        // Discovery authenticates the service. Don't read email, calendars
        // or workspace content until the user asks a question.
        if record.service != nil { return .none }
        let readable = record.readTools
        var call = record.proof.flatMap { proof in readable.contains { $0.name == proof.tool } ? proof : nil }
        if call == nil, let simple = readable.first(where: { ($0.inputSchema["required"]?.array ?? []).isEmpty }) {
            call = SourceProofCall(tool: simple.name, arguments: .object([:]))
        }
        guard let call else { return .none }
        do {
            let result = try await invoke(id, tool: call.tool, arguments: call.arguments, client: client,
                                          generation: generation, timeout: Self.proofTimeout, limit: 200_000)
            if result.isError { return .failed(Self.oneLine(result.text, limit: 120)) }
            return .worked(Self.proofSummary(result.text))
        } catch {
            return .failed(message(error, id: id))
        }
    }

    /// Send only under the current connector policy, exact tool definition
    /// and client lease. The model's read path can never opt into sending.
    private func invoke(_ id: String, tool: String, arguments: MCPValue, client: MCPClient, generation: Int,
                        timeout: TimeInterval, limit: Int, approvedSend: AgentSourceCatalog.SendTool? = nil) async throws -> MCPToolResult {
        func allowedPin() -> String? {
            guard let approvedSend else { return approvedPin(id, tool: tool) }
            guard approvedSend.generation == generation, approvedSend.tool.sourceID == id,
                  approvedSend.tool.tool == tool, approvedSend.service == record(id)?.service,
                  approvedSend.accepts(arguments),
                  let current = record(id)?.sendTools.first(where: { $0.name == tool }),
                  current.pinHash == approvedSend.pin else { return nil }
            return current.pinHash
        }
        try Task.checkCancellation()
        guard isCurrent(id, generation), clients[id] === client, let validation = validated[id],
              validation.client == ObjectIdentifier(client), let pin = allowedPin() else { throw MCPError.notAllowed }
        let lease = lease(id)
        let mask = mask(id)
        lastUsed[id] = Date()
        let result: MCPToolResult
        do {
            result = try await client.callTool(tool, arguments: arguments, timeout: timeout, maxCharacters: limit,
                                               lease: lease, epoch: validation.epoch, expectedPin: pin,
                                               requireSendReceipt: approvedSend != nil, creationService: approvedSend?.service)
        } catch let error as MCPError { throw mask.error(error) }
        // Revoked or reclassified while the server answered: discard it.
        // The client returned it only under the approved list; the controller
        // checks its own side again: same lease, generation, validation and pin.
        guard lease.isValid, isCurrent(id, generation), validated[id] == validation,
              allowedPin() == pin else { throw MCPError.notAllowed }
        lastUsed[id] = Date()
        return mask.result(result)
    }

    /// Current permission for normal queries, excluding every send operation.
    private func approvedPin(_ id: String, tool: String) -> String? {
        record(id)?.queryTools.first { $0.name == tool }?.pinHash
    }

    private func readyStatus(_ record: SourceRecord, proof: ProofOutcome?) -> SourceStatus {
        let reads = record.readTools.count
        guard reads > 0 else {
            return record.sendTools.isEmpty ? .warning("No readable data · Check the server’s permissions")
                : .connected("Available for sending only")
        }
        switch proof {
        case .worked(let summary): return .ready(summary)
        case .failed(let reason): return .failed("Test read failed · " + reason)
        case .some(.none), nil: return .connected("Connected · Read access unverified")
        }
    }

    static func oneLine(_ text: String, limit: Int) -> String {
        String(text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").prefix(limit))
    }

    /// One short line from the proof call's answer (untrusted text, bounded).
    static func proofSummary(_ text: String) -> String {
        func clean(_ value: String) -> String { oneLine(value, limit: 40) }
        if let value = try? MCPValue.decode(Data(text.utf8)) {
            if let login = value["login"]?.string { return "Works · signed in as @" + clean(login) }
            for key in ["displayName", "name", "email", "emailAddress"] {
                if let name = value[key]?.string, value.object?.count ?? 0 < 60 { return "Works · signed in as " + clean(name) }
            }
            if let array = value.array { return "Works · found \(array.count) item\(array.count == 1 ? "" : "s")" }
            if let total = value["total_count"]?.int ?? value["total"]?.int, total >= 0 {
                return "Works · found \(total) item\(total == 1 ? "" : "s")"
            }
            for key in ["items", "issues", "results", "values", "data", "nodes", "pull_requests", "repositories"] {
                if let array = value[key]?.array { return "Works · found \(array.count) item\(array.count == 1 ? "" : "s")" }
            }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Works · nothing recent" }
        return "Works"
    }

    private func initialStatus(_ record: SourceRecord) -> SourceStatus {
        guard record.enabled else { return .off }
        let missing = missingSecrets(record)
        if !missing.isEmpty { return .needsValue(missing.map(Self.displayName)) }
        if !record.neverConnected && record.readTools.isEmpty { return readyStatus(record, proof: nil) }
        return .notChecked
    }

    func missingSecrets(_ record: SourceRecord) -> [String] {
        if let service = record.service {
            return isEnabled && credentials.contains(record.id, service) ? [] : ["sign-in (remove and reconnect)"]
        }
        return record.secretNames.filter { !(keys?.hasKey(account: SourceRecord.keychainAccount(source: record.id, name: $0)) ?? false) }
    }

    /// "header.Authorization" → "the Authorization header".
    nonisolated static func displayName(_ name: String) -> String {
        if name.hasPrefix("header.") { return "the " + name.dropFirst(7) + " header" }
        return name
    }

    // MARK: - Clients

    /// The live client for this generation, connecting when needed. A new
    /// client is not validated: its tools are re-listed before any call.
    private func client(for id: String, generation: Int) async throws -> MCPClient {
        guard isEnabled, isCurrent(id, generation) else { throw MCPError.notAllowed }
        if let existing = clients[id] {
            if await existing.isOpen, clients[id] === existing { return existing }
            if clients[id] === existing { clients[id] = nil; validated[id] = nil }
            await existing.close()
            var recent = (exits[id] ?? []).filter { Date().timeIntervalSince($0) < 300 }
            recent.append(Date())
            exits[id] = recent
            if recent.count > 3 {
                throw MCPError.exited(status: 1, detail: "It keeps exiting; press Check again after fixing it.")
            }
        }
        guard isCurrent(id, generation) else { throw MCPError.notAllowed }
        let task: Task<MCPClient, Error>
        if let pending = connecting[id] { task = pending }
        else {
            guard let record = record(id) else { throw MCPError.notConnected }
            task = Task { @MainActor in try await self.makeClient(record, generation: generation) }
            connecting[id] = task
        }
        let client: MCPClient
        do { client = try await task.value }
        catch {
            if connecting[id] == task { connecting[id] = nil }
            throw error
        }
        if connecting[id] == task { connecting[id] = nil }
        if let live = clients[id] {
            // Another caller of the same connection stored it first.
            if live !== client { Task.detached { await client.close() } }
            guard isCurrent(id, generation) else { throw MCPError.notAllowed }
            return live
        }
        // Revoked while connecting: never keep it.
        // Revoked while connecting: answered at once, closed on its own.
        guard isCurrent(id, generation) else { Task.detached { await client.close() }; throw MCPError.notAllowed }
        clients[id] = client
        validated[id] = nil
        lastUsed[id] = Date()
        scheduleIdleStop()
        return client
    }

    private func bearer(_ id: String, _ service: ConnectorService) async throws -> String {
        guard isEnabled, let source = record(id), source.enabled, source.service == service else {
            throw MCPError.notAllowed
        }
        let current = generation(id)
        let token = try await credentials.bearer(id, service, mask: mask(id))
        guard isCurrent(id, current) else { throw MCPError.notAllowed }
        return token
    }

    /// Every await here can resume after a revocation; nothing is launched
    /// unless the source is still current right before the process or session starts.
    private func makeClient(_ record: SourceRecord, generation: Int) async throws -> MCPClient {
        func stillCurrent() throws {
            guard !Task.isCancelled, isCurrent(record.id, generation) else { throw MCPError.cancelled }
        }
        let secret = { (name: String) -> String? in
            self.keys?.read(account: SourceRecord.keychainAccount(source: record.id, name: name))
        }
        let transport: MCPTransport
        let timeout: TimeInterval
        if let service = record.service {
            guard let url = service.endpoint, record.transport == .http(url: url.absoluteString),
                  record.environment.isEmpty, record.headers.isEmpty, record.kind == .custom else {
                throw MCPError.notAllowed
            }
            let id = record.id
            let bearer: @Sendable () async throws -> String = { [weak self] in
                guard let self else { throw MCPError.notAllowed }
                return try await self.bearer(id, service)
            }
            if service == .slack {
                transport = SlackConnectorTransport(token: bearer)
            } else {
                var headers = [String: String]()
                if service == .gmail || service == .googleCalendar {
                    headers["Accept-Language"] = Locale.preferredLanguages.first ?? "en-US"
                }
                transport = MCPHTTPTransport(url: url, headers: headers, session: session, bearer: bearer)
            }
            timeout = 20
        } else {
            switch record.transport {
            case .folder: throw MCPError.notConnected
            case .stdio(let command, let arguments, let directory):
                // The same policy as at setup: no secret on the command line.
                guard SourceCredentialPolicy.problem(record.transport, sendsSecrets: false) == nil else { throw MCPError.notAllowed }
                guard let executable = await environment.resolve(command) else { throw MCPError.commandNotFound(command) }
                try stillCurrent()
                var workingDirectory = FileManager.default.homeDirectoryForCurrentUser
                if let directory {
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
                        throw MCPError.commandNotFound((directory as NSString).lastPathComponent + " (its working folder)")
                    }
                    workingDirectory = URL(fileURLWithPath: directory, isDirectory: true)
                }
                var values = await environment.base()
                try stillCurrent()
                var secrets: [String] = []
                for item in record.environment {
                    if item.secret {
                        guard let value = secret(item.name) else { throw MCPError.missingSecret(item.name) }
                        values[item.name] = value
                        secrets.append(value)
                    } else if let value = item.value { values[item.name] = value }
                }
                transport = MCPStdioTransport(launch: MCPStdioLaunch(executable: executable, arguments: arguments,
                                                                     environment: values, directory: workingDirectory,
                                                                     secrets: secrets))
                // A first `npx -y` or `uvx` run downloads the server.
                timeout = 90
            case .http(let address):
                let sendsSecrets = record.headers.contains(where: \.secret)
                guard SourceCredentialPolicy.problem(record.transport, sendsSecrets: sendsSecrets) == nil,
                      let url = URL(string: address) else { throw MCPError.insecureURL }
                var headers: [String: String] = [:]
                for item in record.headers {
                    if item.secret {
                        guard let value = secret("header." + item.name) else { throw MCPError.missingSecret(Self.displayName("header." + item.name)) }
                        headers[item.name] = value
                    } else if let value = item.value { headers[item.name] = value }
                }
                transport = MCPHTTPTransport(url: url, headers: headers, session: session)
                timeout = 20
            }
        }
        try stillCurrent()
        // Server text is masked with this source's values when decoded.
        let client = MCPClient(transport: transport, mask: mask(record.id),
                               gmail: record.service == .gmail, googleCalendar: record.service == .googleCalendar)
        // A failed connect retires its own transport; nobody waits for it to close.
        try await client.connect(timeout: timeout)
        return client
    }

    /// Stops this source's server and in-flight connection; earlier work of
    /// this source can no longer publish or call.
    func stop(_ id: String) async {
        bump(id)
        validated[id] = nil
        invalidateLiveStatus(id)
        credentials.cancel(id)
        masks[id] = nil
        connecting.removeValue(forKey: id)?.cancel()
        guard let client = clients.removeValue(forKey: id) else { return }
        await client.close()
    }

    /// Closes a client that ended (an expired session) without revoking the source.
    private func drop(_ id: String, _ client: MCPClient) async {
        guard clients[id] === client else { return }
        clients[id] = nil
        validated[id] = nil
        await client.close()
    }

    nonisolated static func summaryOf(_ record: SourceRecord) -> String { record.summary }

    /// Live and connecting servers (tests and diagnostics).
    var liveClientCount: Int { clients.count + connecting.count }

    /// An idle stop or sleep invalidates the last live check. A missing
    /// credential, user decision or failure still needs attention.
    private func invalidateLiveStatus(_ id: String) {
        switch statuses[id] {
        case .connected, .ready: statuses[id] = .notChecked
        default: break
        }
    }

    /// Revokes every source first, synchronously, then closes them together.
    func stopAll() async {
        var closing: [MCPClient] = []
        // Every source, including folders and ones loaded from disk that never
        // connected: their leases are revoked before anything is awaited.
        for id in Set(sources.map(\.id)).union(leases.keys).union(clients.keys).union(connecting.keys).union(generations.keys) {
            bump(id)
            validated[id] = nil
            if statuses[id] == .connecting { statuses[id] = .notChecked }
            invalidateLiveStatus(id)
            credentials.cancel(id)
            connecting.removeValue(forKey: id)?.cancel()
            if let client = clients.removeValue(forKey: id) { closing.append(client) }
        }
        await withTaskGroup(of: Void.self) { group in
            for client in closing { group.addTask { await client.close() } }
        }
    }

    private func scheduleIdleStop() {
        guard idle == nil else { return }
        idle = Task.detached { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                let now = Date()
                for (id, used) in self.lastUsed where now.timeIntervalSince(used) > Self.idleSeconds {
                    self.lastUsed[id] = nil
                    await self.stop(id)
                }
                if self.clients.isEmpty { self.idle = nil; return }
            }
        }
    }

    // MARK: - The Agent

    /// This snapshot includes only the actions allowed for each connector.
    /// Starting a question does not launch a server.
    func agentCatalog() -> AgentSourceCatalog? {
        guard isEnabled else { return nil }
        loadIfNeeded()
        var tools: [AgentSourceCatalog.Tool] = []
        var sends: [AgentSourceCatalog.SendTool] = []
        var queryPins: [String: String] = [:]
        var used = Set<String>()
        for record in sources where record.enabled {
            if case .needsValue = statuses[record.id] { continue }
            let prefix = Self.slug(record.name)
            func entry(_ tool: MCPToolInfo) -> AgentSourceCatalog.Tool {
                var id = String((prefix + "__" + Self.slug(tool.name, limit: 48)).prefix(64))
                var suffix = 2
                while used.contains(id) { id = String(id.prefix(60)) + "_\(suffix)"; suffix += 1 }
                used.insert(id)
                return .init(id: id, sourceID: record.id, sourceName: record.name, tool: tool.name,
                             signature: tool.signature, description: tool.description,
                             transient: record.service == .slack && tool.name == "search_messages")
            }
            for tool in record.queryTools {
                let item = entry(tool)
                queryPins[item.id] = tool.pinHash
                tools.append(item)
            }
            for tool in record.sendTools {
                sends.append(.init(tool: entry(tool), pin: tool.pinHash, generation: generation(record.id), service: record.service))
            }
        }
        guard !tools.isEmpty || !sends.isEmpty else { return nil }
        var catalog = AgentSourceCatalog(tools: tools) { [weak self, queryPins] tool, arguments in
            guard let self, let pin = queryPins[tool.id], self.approvedPin(tool.sourceID, tool: tool.tool) == pin else {
                throw MCPError.notAllowed
            }
            return try await self.callRead(sourceID: tool.sourceID, tool: tool.tool, arguments: arguments)
        }
        catalog.sends = sends
        catalog.slackDestination = { [weak self] item, channel in
            let id = item.tool.sourceID
            guard let self, item.service == .slack, self.record(id)?.service == .slack,
                  self.isCurrent(id, item.generation),
                  self.record(id)?.sendTools.contains(where: { $0.pinHash == item.pin }) == true else {
                throw MCPError.notAllowed
            }
            let client = try await self.client(for: id, generation: item.generation)
            let lease = self.lease(id)
            let destination = try await client.slackDestination(channel, lease: lease)
            guard lease.isValid, self.isCurrent(id, item.generation) else { throw MCPError.notAllowed }
            return self.mask(id).text(destination)
        }
        catalog.send = { [weak self] item, arguments in
            guard let self else { throw MCPError.notConnected }
            return try await self.sendConfirmed(item, arguments: arguments)
        }
        return catalog
    }

    /// Called only by the Agent after the matching one-time decision. An
    /// ambiguous failure must never replay a send on a replacement session.
    private func sendConfirmed(_ item: AgentSourceCatalog.SendTool, arguments: MCPValue) async throws -> MCPToolResult {
        let id = item.tool.sourceID
        let name = item.tool.tool
        guard isEnabled, isCurrent(id, item.generation),
              item.service == record(id)?.service, item.accepts(arguments),
              record(id)?.sendTools.contains(where: { $0.name == name && $0.pinHash == item.pin }) == true else {
            throw MCPError.notAllowed
        }
        let client = try await client(for: id, generation: item.generation)
        if !(await isValidated(id, client)) {
            try await validate(id, client: client, generation: item.generation)
        }
        return try await invoke(id, tool: name, arguments: arguments, client: client, generation: item.generation,
                                timeout: 60, limit: Self.resultLimit, approvedSend: item)
    }

    func callRead(sourceID: String, tool: String, arguments: MCPValue) async throws -> MCPToolResult {
        guard isEnabled, let record = record(sourceID), record.enabled, approvedPin(sourceID, tool: tool) != nil else {
            throw MCPError.notAllowed
        }
        guard arguments.object != nil else { throw MCPError.server(code: -32602, message: "arguments must be a JSON object") }
        if let action = ConnectorAction(name: tool) {
            guard action == .download, action.accepts(arguments) else { throw MCPError.notAllowed }
        }
        let generation = generation(sourceID)
        do {
            let result = try await performRead(record, tool: tool, arguments: arguments, generation: generation)
            guard isCurrent(sourceID, generation), let current = self.record(sourceID) else { throw MCPError.notAllowed }
            // Never project real query results or their error payloads into
            // Settings. Only a separate, controlled proof can show a summary.
            statuses[sourceID] = result.isError
                ? .failed("The last read failed. Try Check again.")
                : readyStatus(current, proof: .worked("Works"))
            return result
        } catch {
            if !(error is ConnectorActionDeclined), isCurrent(sourceID, generation), !Task.isCancelled {
                switch error as? MCPError {
                case .cancelled: break
                case .notAllowed: statuses[sourceID] = .notChecked
                case .missingSecret(let name): statuses[sourceID] = .needsValue([name])
                case .server: statuses[sourceID] = .failed("The last read failed. Try Check again.")
                default: statuses[sourceID] = .failed(message(error, id: sourceID))
                }
            }
            throw error
        }
    }

    private func performRead(_ record: SourceRecord, tool: String, arguments: MCPValue,
                             generation: Int) async throws -> MCPToolResult {
        let sourceID = record.id
        if case .folder = record.transport {
            guard let folder = FolderSource(record: record), let pin = approvedPin(sourceID, tool: tool) else { throw MCPError.notAllowed }
            let lease = lease(sourceID)
            lastUsed[sourceID] = Date()
            let result = try await folderReader(folder, tool, arguments)
            // The same result-time revocation check as a server call.
            guard lease.isValid, isCurrent(sourceID, generation), approvedPin(sourceID, tool: tool) == pin else {
                throw MCPError.notAllowed
            }
            return result
        }
        guard let originalPin = record.queryTools.first(where: { $0.name == tool })?.pinHash else {
            throw MCPError.notAllowed
        }
        var attempt = 0
        while true {
            attempt += 1
            let client = try await client(for: sourceID, generation: generation)
            do {
                if !(await isValidated(sourceID, client)) {
                    // A new connection, or the server said its tools changed: re-pin first.
                    do { try await validate(sourceID, client: client, generation: generation) }
                    catch {
                        if let failure = error as? MCPError, failure == .cancelled { throw MCPError.notAllowed }
                        throw error
                    }
                }
                guard approvedPin(sourceID, tool: tool) == originalPin else { throw MCPError.notAllowed }
                return try await invoke(sourceID, tool: tool, arguments: arguments, client: client, generation: generation,
                                        timeout: Self.readTimeout, limit: Self.resultLimit)
            } catch MCPError.sessionExpired where attempt == 1 && ConnectorAction(name: tool) == nil {
                await drop(sourceID, client)
            }
        }
    }

    /// A folder search or read with the same deadline as a server call. The
    /// deadline returns at once; the reader stops at its next cancellation check.
    nonisolated static func folderCall(_ folder: FolderSource, tool: String, arguments: MCPValue) async throws -> MCPToolResult {
        try await MCPDeadline.run(until: Date().addingTimeInterval(readTimeout), timeout: .timedOut(seconds: Int(readTimeout))) {
            try folder.call(tool, arguments: arguments, maxCharacters: resultLimit)
        }
    }

    // MARK: - Names

    static func slug(_ text: String, limit: Int = 16) -> String {
        let allowed = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
        let collapsed = String(allowed).split(separator: "_").joined(separator: "_")
        return String((collapsed.isEmpty ? "source" : collapsed).prefix(limit))
    }

    static func newID(name: String, existing: Set<String>) -> String {
        var id: String
        repeat { id = slug(name, limit: 12) + "-" + UUID().uuidString.prefix(6).lowercased() } while existing.contains(id)
        return id
    }

    static func uniqueName(_ name: String, existing: [String]) -> String {
        guard existing.contains(name) else { return name }
        var index = 2
        while existing.contains("\(name) \(index)") { index += 1 }
        return "\(name) \(index)"
    }
}
