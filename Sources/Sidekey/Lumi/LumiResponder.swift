import Foundation

struct LumiTurn: Sendable {
    let isUser: Bool
    let text: String
}

/// The chat owns its context. Only reuse the Agent's model transport, never
/// the interactive Agent session, its working directory, selection or tools.
@MainActor
final class LumiResponder {
    private let connection: AgentProviderStore
    private let settings: AgentSettingsStore
    private let routing: AIRoutingStore
    private let keys: ProviderKeyStore
    private let http: NativeAgentHTTP
    private let usageSink: (AIUsageEvent) -> Void

    convenience init() {
        self.init(connection: .shared, settings: .shared, routing: .shared)
    }

    init(connection: AgentProviderStore, settings: AgentSettingsStore, routing: AIRoutingStore,
         keys: ProviderKeyStore = ProviderKeyStore(), configuration: URLSessionConfiguration = .ephemeral,
         usageSink: @escaping (AIUsageEvent) -> Void = AIUsageRecorder.record) {
        self.connection = connection
        self.settings = settings
        self.routing = routing
        self.keys = keys
        self.usageSink = usageSink
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        http = NativeAgentHTTP(session: URLSession(configuration: configuration,
                                                   delegate: LumiNoRedirect(), delegateQueue: nil))
    }

    deinit { http.session.invalidateAndCancel() }

    /// Includes the model and endpoint pin. Custom server addresses are
    /// represented by the same digest the native Agent uses for resumption.
    var routeID: String? { route?.id }

    private var route: (options: AgentRunOptions, id: String)? {
        guard connection.activeProvider == .native else { return nil }
        var options = settings.options(for: .native)
        guard let model = options.model else { return nil }
        options.allowActions = false
        options.bypassMode = false
        return (options, options.conversationRoute(model: model))
    }

    /// History is chronological, limited to this route's chat messages, and
    /// does not include the current question or local notifications.
    func reply(to text: String, history: [LumiTurn]) async throws -> String {
        try Task.checkCancellation()
        var prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw Failure.emptyMessage }
        guard let route else { throw Failure.unavailable }
        let revision = connection.connectionRevision
        let key: String?
        do { key = try route.options.nativeAPIKey(keys: keys, routing: routing) }
        catch { throw Failure.unavailable }

        // Reply can target the user's own earlier message. Keep it as quoted
        // context, without inventing an intervening assistant response.
        let quote = history.last.flatMap { $0.isUser ? String($0.text.prefix(8_000)) : nil }
        if let quote {
            let quotedLines = quote.split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> " + $0 }.joined(separator: "\n")
            prompt = "Earlier user message (quoted context only):\n\(quotedLines)\n\nCurrent message:\n\(prompt)"
        }
        var model = NativeAgentModel(options: route.options, key: key, system: Self.instructions,
                                     history: Self.recentPairs(history, reserved: quote?.count ?? 0), prompt: prompt,
                                     http: http, usageSink: usageSink)
        do {
            let (text, calls) = try await model.next(tools: [])
            try Task.checkCancellation()
            guard connection.connectionRevision == revision, routeID == route.id else { throw Failure.changed }
            let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard calls.isEmpty, !model.awaitingContinuation, model.searchesUsed == 0,
                  !answer.isEmpty else { throw Failure.failed }
            return answer
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            // Neither transport errors nor provider response bodies belong in chat.
            throw Failure.failed
        }
    }

    /// Keep complete exchanges in their original roles. Never pair an
    /// unanswered question with an unrelated assistant message.
    static func recentPairs(_ history: [LumiTurn], reserved: Int = 0) -> [NativeAgentConversation.Pair] {
        var pairs: [NativeAgentConversation.Pair] = []
        var remaining = NativeAgentConversation.maximumCharacters - reserved
        var messages = history.suffix(12)
        while let answer = messages.popLast() {
            guard !answer.isUser, let question = messages.last, question.isUser else { continue }
            messages.removeLast()
            remaining -= question.text.count + answer.text.count
            guard remaining >= 0 else { break }
            pairs.append(.init(user: question.text, assistant: answer.text))
        }
        return pairs.reversed()
    }

    private static let instructions = """
    You are Lumi, the personal chat assistant in Whytap. Reply in the language of the user's latest message.
    Be warm, concise and direct. Start with the answer. Use plain text, usually one or two sentences.
    Use the recent conversation to understand follow-ups. Ask one short question if the reference is unclear.
    You have only the messages in this conversation. No tools are available in this reply.
    Never claim to have checked an app, scheduled a reminder, sent anything or performed an action.
    """

    private enum Failure: LocalizedError {
        case emptyMessage, unavailable, changed, failed

        var errorDescription: String? {
            switch self {
            case .emptyMessage: return "Enter a message first."
            case .unavailable: return "The Whytap Agent model isn’t available."
            case .changed: return "The model connection changed. Please send your message again."
            case .failed: return "Lumi couldn’t get a reply. Please try again."
            }
        }
    }
}

/// A redirect must not replay the chat or provider credentials to another endpoint.
private final class LumiNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
