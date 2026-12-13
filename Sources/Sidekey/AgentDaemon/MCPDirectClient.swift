import Foundation

/// How the user's harness starts or reaches one of its MCP servers, read from
/// the harness so Whytap can ask the server itself, without a model. It holds
/// what the harness's own configuration holds (a command, its environment,
/// request headers), so it can carry tokens: it lives in memory only and is
/// never logged, stored or shown.
// WHY: .project-docs/decisions/2026-11-30-todo-polling.md
struct MCPLaunch: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    enum Transport: Equatable, Sendable {
        case stdio(command: String, args: [String], env: [String: String], cwd: String?)
        case http(url: URL, headers: [String: String])
    }

    let transport: Transport

    var description: String { "MCPLaunch(hidden)" }
    var debugDescription: String { description }

    /// Claude Code's `config` of a server in `mcp_status`. Nil for a server
    /// only Claude Code can reach (a claude.ai connector) or one it signs in
    /// to by itself (an http server without headers of its own).
    static func claude(config: Any?) -> MCPLaunch? {
        guard let config = config as? [String: Any] else { return nil }
        switch config["type"] as? String {
        case "stdio", nil:
            guard let command = config["command"] as? String, !command.isEmpty else { return nil }
            return MCPLaunch(transport: .stdio(command: command, args: config["args"] as? [String] ?? [],
                                               env: config["env"] as? [String: String] ?? [:], cwd: nil))
        case "http":
            guard let headers = config["headers"] as? [String: String], !headers.isEmpty,
                  let url = (config["url"] as? String).flatMap(URL.init(string:)), isAllowed(url) else { return nil }
            return MCPLaunch(transport: .http(url: url, headers: headers))
        default:
            return nil
        }
    }

    /// Codex's `transport` of a server in `codex mcp list --json`. Variables
    /// Codex passes through by name are taken from `environment`.
    static func codex(transport: Any?, environment: [String: String]) -> MCPLaunch? {
        guard let transport = transport as? [String: Any] else { return nil }
        switch transport["type"] as? String {
        case "stdio":
            guard let command = transport["command"] as? String, !command.isEmpty else { return nil }
            var env = transport["env"] as? [String: String] ?? [:]
            for name in transport["env_vars"] as? [String] ?? [] where env[name] == nil {
                env[name] = environment[name]
            }
            return MCPLaunch(transport: .stdio(command: command, args: transport["args"] as? [String] ?? [],
                                               env: env, cwd: transport["cwd"] as? String))
        case "streamable_http":
            guard let url = (transport["url"] as? String).flatMap(URL.init(string:)), isAllowed(url) else { return nil }
            var headers = transport["http_headers"] as? [String: String] ?? [:]
            for (header, variable) in transport["env_http_headers"] as? [String: String] ?? [:] {
                if let value = environment[variable] { headers[header] = value }
            }
            if let variable = transport["bearer_token_env_var"] as? String, let token = environment[variable] {
                headers["Authorization"] = "Bearer \(token)"
            }
            // Without headers of its own the server is public or signs in
            // through Codex; only the first can be asked directly.
            guard !headers.isEmpty else { return nil }
            return MCPLaunch(transport: .http(url: url, headers: headers))
        default:
            return nil
        }
    }

    /// https anywhere; plain http only to this Mac.
    static func isAllowed(_ url: URL) -> Bool {
        if url.scheme == "https" { return url.host != nil }
        return url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
    }
}

enum MCPDirectError: Error, Equatable {
    case cannotStart
    case timedOut
    case badAnswer
    /// The server answered with an error; its text is not kept.
    case refused
}

/// One request to an MCP server made by Whytap itself: start or reach the
/// server, initialize, ask, stop. Blocking; call it off the main thread.
// WHY: .project-docs/decisions/2026-11-30-todo-polling.md
enum MCPDirectClient {
    static let protocolVersion = "2025-06-18"
    static let maxAnswerBytes = 2 * 1024 * 1024

    static func perform(_ launch: MCPLaunch, method: String, params: Data) async throws -> Data {
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            guard let object = try JSONSerialization.jsonObject(with: params) as? [String: Any] else {
                throw MCPDirectError.badAnswer
            }
            return try request(launch, method: method, params: object)
        }.value
    }

    /// The `result` of `method`, as JSON.
    static func request(_ launch: MCPLaunch, method: String, params: [String: Any],
                        baseEnvironment: [String: String] = ClaudeCodeProvider.childEnvironment(),
                        timeout: TimeInterval = 30) throws -> Data {
        switch launch.transport {
        case .stdio(let command, let args, let env, let cwd):
            return try stdio(command: command, args: args, env: baseEnvironment.merging(env) { _, new in new },
                             cwd: cwd, method: method, params: params, timeout: timeout)
        case .http(let url, let headers):
            return try http(url: url, headers: headers, method: method, params: params, timeout: timeout)
        }
    }

    static func message(id: Int?, method: String, params: [String: Any]) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { object["id"] = id }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
    }

    static var initializeParams: [String: Any] {
        ["protocolVersion": protocolVersion, "capabilities": [String: Any](),
         "clientInfo": ["name": "whytap", "version": "1"]]
    }

    /// The `result` of the answer to request `id` in one JSON-RPC line.
    static func result(in line: Data, id: Int) throws -> Data? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              (object["id"] as? Int) == id else { return nil }
        if object["error"] != nil { throw MCPDirectError.refused }
        guard let result = object["result"],
              let data = try? JSONSerialization.data(withJSONObject: result) else { throw MCPDirectError.badAnswer }
        return data
    }

    // MARK: stdio

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var total = 0
        private var lines: [Data] = []
        let signal = DispatchSemaphore(value: 0)

        func receive(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard !chunk.isEmpty else { signal.signal(); return }
            total += chunk.count
            guard total <= MCPDirectClient.maxAnswerBytes else { return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer.subdata(in: buffer.startIndex..<newline))
                buffer.removeSubrange(buffer.startIndex...newline)
                signal.signal()
            }
        }

        func take() -> [Data] {
            lock.lock()
            defer { lock.unlock() }
            let taken = lines
            lines = []
            return taken
        }
    }

    private static func stdio(command: String, args: [String], env: [String: String], cwd: String?,
                              method: String, params: [String: Any], timeout: TimeInterval) throws -> Data {
        let process = Process()
        if command.contains("/") {
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = args
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [command] + args
        }
        process.environment = env
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let lines = Lines()
        output.fileHandleForReading.readabilityHandler = { lines.receive($0.availableData) }
        do { try process.run() } catch { throw MCPDirectError.cannotStart }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = Date().addingTimeInterval(timeout)
        func send(_ data: Data) { try? input.fileHandleForWriting.write(contentsOf: data + Data([0x0A])) }
        func wait(for id: Int) throws -> Data {
            while true {
                for line in lines.take() {
                    if let result = try result(in: line, id: id) { return result }
                }
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { throw MCPDirectError.timedOut }
                if lines.signal.wait(timeout: .now() + min(left, 1)) == .timedOut, !process.isRunning {
                    for line in lines.take() {
                        if let result = try result(in: line, id: id) { return result }
                    }
                    throw MCPDirectError.cannotStart
                }
            }
        }
        send(message(id: 1, method: "initialize", params: initializeParams))
        _ = try wait(for: 1)
        send(message(id: nil, method: "notifications/initialized", params: [:]))
        send(message(id: 2, method: method, params: params))
        return try wait(for: 2)
    }

    // MARK: http

    private static func http(url: URL, headers: [String: String], method: String, params: [String: Any],
                             timeout: TimeInterval) throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var sessionID: String?
        func post(_ body: Data, id: Int?) throws -> Data? {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = body
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
            let done = DispatchSemaphore(value: 0)
            var answer: (Data?, URLResponse?) = (nil, nil)
            session.dataTask(with: request) { data, response, _ in
                answer = (data, response)
                done.signal()
            }.resume()
            guard done.wait(timeout: .now() + timeout) == .success else { throw MCPDirectError.timedOut }
            guard let response = answer.1 as? HTTPURLResponse else { throw MCPDirectError.cannotStart }
            guard (200..<300).contains(response.statusCode) else { throw MCPDirectError.refused }
            if let value = response.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = value }
            guard let id else { return nil }
            guard let data = answer.0, data.count <= maxAnswerBytes else { throw MCPDirectError.badAnswer }
            for line in jsonLines(in: data) {
                if let result = try result(in: line, id: id) { return result }
            }
            throw MCPDirectError.badAnswer
        }
        _ = try post(message(id: 1, method: "initialize", params: initializeParams), id: 1)
        _ = try post(message(id: nil, method: "notifications/initialized", params: [:]), id: nil)
        guard let result = try post(message(id: 2, method: method, params: params), id: 2) else {
            throw MCPDirectError.badAnswer
        }
        return result
    }

    /// A plain JSON body, or the `data:` lines of an event stream.
    static func jsonLines(in body: Data) -> [Data] {
        if (try? JSONSerialization.jsonObject(with: body)) != nil { return [body] }
        return body.split(separator: 0x0A).compactMap { line -> Data? in
            let prefix = Data("data:".utf8)
            guard line.starts(with: prefix) else { return nil }
            return Data(line.dropFirst(prefix.count))
        }
    }
}
