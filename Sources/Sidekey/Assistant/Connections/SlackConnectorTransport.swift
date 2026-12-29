import Foundation

/// Adapts a user's Slack Web API connection to Whytap's existing tool pins,
/// lease and one-time send approval. No external MCP process sees the token.
final class SlackConnectorTransport: NSObject, MCPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let token: @Sendable () async throws -> String
    private let session: URLSession
    private let lock = NSLock()
    private var onEvent: (@Sendable (MCPTransportEvent) -> Void)?
    private var closed = false
    private var signedInUser: String?

    init(token: @escaping @Sendable () async throws -> String,
         configuration: URLSessionConfiguration = .ephemeral) {
        self.token = token
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        self.session = URLSession(configuration: configuration)
    }

    func start(onEvent: @escaping @Sendable (MCPTransportEvent) -> Void) async throws {
        try lock.withLock {
            guard !closed, self.onEvent == nil else { throw MCPError.notConnected }
            self.onEvent = onEvent
        }
    }

    func setProtocolVersion(_ version: String) {}

    func close() async {
        lock.withLock { closed = true; onEvent = nil }
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func send(_ message: Data, responseID: Int?, deadline: Date, authorize: @escaping @Sendable () -> Bool) async throws {
        guard let deliver = lock.withLock({ onEvent }) else { throw MCPError.notConnected }
        guard let id = responseID else { return } // Notifications stay local.
        guard let request = try? MCPValue.decode(message), request["id"]?.int == id else { throw MCPError.invalidResponse }

        func check() throws {
            guard !Task.isCancelled, !lock.withLock({ closed }) else { throw MCPError.cancelled }
            guard authorize() else { throw MCPError.notAllowed }
            guard deadline > Date() else { throw MCPError.timedOut(seconds: 1) }
        }

        try check()
        let result: MCPValue
        switch request["method"]?.string {
        case "initialize", "ping":
            let identity = try await call("auth.test", fields: [:], deadline: deadline, check: check)
            guard identity["user_id"]?.string != nil, identity["bot_id"]?.string == nil else {
                throw MCPError.unauthorized(status: 403)
            }
            if let account = identity["user"]?.string ?? identity["user_id"]?.string {
                let sender = [account, identity["team"]?.string].compactMap { $0 }.joined(separator: " · ")
                lock.withLock { signedInUser = sender }
            }
            result = .object([
                "protocolVersion": .string(MCPClient.requestedVersion),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("Slack"), "version": .string("1")])
            ])
        case "tools/list":
            result = .object(["tools": .array(Tool.allCases.map(\.definition))])
        case "tools/call":
            guard let params = request["params"], let name = params["name"]?.string, let tool = Tool(rawValue: name),
                  let arguments = params["arguments"]?.object else { throw MCPError.notAllowed }
            let fields = try tool.parameters(arguments)
            let response = try await call(tool.method, fields: fields, deadline: deadline, check: check)
            let output = try tool.output(response, fields: fields)
            result = .object([
                "isError": .bool(false),
                "content": .array([.object(["type": .string("text"), "text": .string(output.canonicalJSON)])])
            ])
        default: throw MCPError.notAllowed
        }
        let reply = try MCPValue.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "result": result]).encoded()
        try check()
        deliver(.message(reply))
    }

    /// Only Slack supplies the human-readable name. The opaque channel
    /// identifier stays visible and remains the sole routing value.
    func destination(_ channel: String, lease: SourceLease) async throws -> String {
        let deadline = Date().addingTimeInterval(10)
        func check() throws {
            guard !Task.isCancelled, !lock.withLock({ closed }), lease.isValid, deadline > Date() else {
                throw MCPError.notAllowed
            }
        }
        func label(_ raw: String?) throws -> String {
            guard let raw, !raw.isEmpty, raw.count <= 256,
                  raw.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw MCPError.invalidResponse
            }
            return raw
        }
        try check()
        guard channel.wholeMatch(of: #/[CGD][A-Z0-9]{1,31}/#) != nil else { throw MCPError.notAllowed }
        let sender = try label(lock.withLock { signedInUser })
        let value = try await call("conversations.info", fields: ["channel": channel], deadline: deadline, check: check)
        guard let info = value["channel"], info["id"]?.string == channel else { throw MCPError.invalidResponse }
        let name: String
        if channel.hasPrefix("D") {
            guard let user = info["user"]?.string, user.wholeMatch(of: #/[UW][A-Z0-9]{1,31}/#) != nil else {
                throw MCPError.invalidResponse
            }
            let data = try await call("users.info", fields: ["user": user], deadline: deadline, check: check)
            guard let profile = data["user"], profile["id"]?.string == user else { throw MCPError.invalidResponse }
            name = "@" + (try label(profile["name"]?.string))
        } else {
            name = "#" + (try label(info["name"]?.string))
        }
        try check()
        return "\(name) (\(channel))\n\(sender)"
    }

    /// All methods accept POST. Form bodies keep search terms and cursors out
    /// of URLs even for Slack methods that do not support JSON.
    private func call(_ method: String, fields: [String: String], deadline: Date,
                      check: () throws -> Void) async throws -> MCPValue {
        var request = URLRequest(url: URL(string: "https://slack.com/api/")!.appendingPathComponent(method),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: max(1, deadline.timeIntervalSinceNow))
        request.httpMethod = "POST"
        if method == "auth.test" || method == "chat.postMessage" {
            var body = fields.mapValues { MCPValue.string($0) }
            if method == "chat.postMessage" {
                body["unfurl_links"] = .bool(false)
                body["unfurl_media"] = .bool(false)
                body["mrkdwn"] = .bool(false)
            }
            request.httpBody = try MCPValue.object(body).encoded()
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        } else {
            var form = URLComponents()
            form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            let encoded = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
            request.httpBody = Data(encoded.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let bearer = try await token()
        guard !bearer.isEmpty, bearer.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw MCPError.unauthorized(status: 401)
        }
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        // A refresh can suspend. Re-check the same approval immediately before
        // the actual POST, and never replay an ambiguous chat.postMessage.
        try check()
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: self)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
            switch http.statusCode {
            case 200: break
            case 300..<400: throw MCPError.redirectRefused
            case 401, 403: throw MCPError.unauthorized(status: http.statusCode)
            default: throw MCPError.httpStatus(http.statusCode)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < MCPHTTPTransport.maxResponseBytes else {
                    throw MCPError.tooLarge(limit: MCPHTTPTransport.maxResponseBytes)
                }
                data.append(byte)
                if data.count % 4096 == 0 { try check() }
            }
            guard let value = try? MCPValue.decode(data), let ok = value["ok"]?.bool else { throw MCPError.invalidResponse }
            guard ok else {
                switch value["error"]?.string {
                case "invalid_auth", "not_authed", "account_inactive", "token_revoked", "token_expired":
                    throw MCPError.unauthorized(status: 401)
                case "missing_scope", "no_permission", "not_allowed_token_type": throw MCPError.unauthorized(status: 403)
                case "ratelimited", "rate_limited": throw MCPError.httpStatus(429)
                default: throw MCPError.server(code: -32000, message: "Slack declined the request.")
                }
            }
            return SourceSecretMask([bearer]).value(value)
        } catch let error as MCPError { throw error }
        catch is CancellationError { throw MCPError.cancelled }
        catch let error as URLError where error.code == .cancelled { throw MCPError.cancelled }
        catch { throw MCPError.network }
    }

    private enum Tool: String, CaseIterable {
        case conversations = "list_conversations"
        case history = "get_history"
        case replies = "get_replies"
        case user = "get_user"
        case search = "search_messages"
        case post = "slack_post_message"

        var method: String {
            switch self {
            case .conversations: return "conversations.list"
            case .history: return "conversations.history"
            case .replies: return "conversations.replies"
            case .user: return "users.info"
            case .search: return "assistant.search.context"
            case .post: return "chat.postMessage"
            }
        }

        var description: String {
            switch self {
            case .conversations: return "List Slack channels and direct conversations with IDs. Pass next_cursor as cursor."
            case .history: return "Read recent messages by Slack conversation ID. Pass next_cursor as cursor."
            case .replies: return "Read a thread by Slack conversation ID and parent timestamp ts. Pass next_cursor as cursor."
            case .user: return "Get the name of a Slack user by ID."
            case .search: return "Search Slack messages and return source links. Pass next_cursor as cursor."
            case .post: return "Send this exact plain text to an existing Slack conversation ID (C, G or D) after confirmation."
            }
        }

        var required: [String] {
            switch self {
            case .conversations: return []
            case .history: return ["channel"]
            case .replies: return ["channel", "ts"]
            case .user: return ["user"]
            case .search: return ["query"]
            case .post: return ["channel", "text"]
            }
        }

        var keys: [String] { required + (self == .user || self == .post ? [] : ["cursor"]) }

        var definition: MCPValue {
            let properties = Dictionary(uniqueKeysWithValues: keys.map { ($0, MCPValue.object(["type": .string("string")])) })
            return .object([
                "name": .string(rawValue), "description": .string(description),
                "annotations": .object(["readOnlyHint": .bool(self != .post), "destructiveHint": .bool(false)]),
                "inputSchema": .object(["type": .string("object"), "properties": .object(properties),
                                        "required": .array(required.map(MCPValue.string)), "additionalProperties": .bool(false)])
            ])
        }

        func parameters(_ arguments: [String: MCPValue]) throws -> [String: String] {
            guard Set(required).isSubset(of: arguments.keys), Set(arguments.keys).isSubset(of: keys) else {
                throw MCPError.notAllowed
            }
            var fields: [String: String] = [:]
            for (key, value) in arguments {
                guard let text = value.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !text.contains("\0"), text.unicodeScalars.count <= (key == "text" ? 40_000 : 4096) else {
                    throw MCPError.notAllowed
                }
                let pattern: String?
                switch key {
                case "channel": pattern = #"\A[CGD][A-Z0-9]{1,31}\z"#
                case "user": pattern = #"\A[UW][A-Z0-9]{1,31}\z"#
                case "ts": pattern = #"\A[0-9]+\.[0-9]+\z"#
                default: pattern = nil
                }
                if let pattern, text.range(of: pattern, options: .regularExpression) == nil { throw MCPError.notAllowed }
                fields[key] = text
            }
            let types = "public_channel,private_channel,im,mpim"
            switch self {
            case .conversations:
                fields["types"] = types
                fields["exclude_archived"] = "true"
                fields["limit"] = "100"
            case .history, .replies: fields["limit"] = "15"
            case .search:
                fields["channel_types"] = types
                fields["limit"] = "15"
            case .user, .post: break
            }
            return fields
        }

        /// Keep message links and threading metadata, omitting unrelated
        /// profile data, blocks, file URLs and other API response fields.
        func output(_ value: MCPValue, fields: [String: String]) throws -> MCPValue {
            func select(_ item: MCPValue, _ names: [String]) -> MCPValue {
                .object((item.object ?? [:]).filter { names.contains($0.key) })
            }
            var result: [String: MCPValue] = [:]
            switch self {
            case .post:
                guard value["channel"]?.string == fields["channel"], let ts = value["ts"]?.string,
                      ts.range(of: #"\A[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else {
                    throw MCPError.invalidResponse
                }
                return select(value, ["channel", "ts"])
            case .user:
                guard let user = value["user"], user["id"]?.string == fields["user"] else { throw MCPError.invalidResponse }
                return select(user, ["id", "name", "real_name"])
            case .conversations:
                guard let channels = value["channels"]?.array else { throw MCPError.invalidResponse }
                result["channels"] = .array(channels.map { select($0, ["id", "name", "user", "is_private", "is_mpim", "is_im"]) })
            case .history, .replies:
                guard let messages = value["messages"]?.array else { throw MCPError.invalidResponse }
                result["messages"] = .array(messages.map { select($0, ["user", "text", "ts", "thread_ts", "reply_count"]) })
            case .search:
                guard let messages = value["results"]?["messages"]?.array else { throw MCPError.invalidResponse }
                result["messages"] = .array(messages.map { select($0, ["author_user_id", "channel_id", "message_ts", "content", "permalink"]) })
            }
            if let cursor = value["response_metadata"]?["next_cursor"]?.string, !cursor.isEmpty {
                result["next_cursor"] = .string(cursor)
            }
            return .object(result)
        }
    }
}
