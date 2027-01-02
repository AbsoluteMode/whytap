import Foundation

/// A retry is scoped to a single inference. Native messages already contain
/// the replies to completed tool calls. Never restart the tool loop, submit
/// a connector action again, or rerun a background assignment here.
extension NativeAgentModel {
    @MainActor mutating func nextRecovering(
        tools: [[String: Any]], structuredCompletion: Bool, allowed: Bool,
        lumi: String? = nil, allowSearchFallback: Bool = false,
        confirm: (@MainActor (ModelRecovery) async -> Bool)? = nil,
        readKey: () throws -> String?
    ) async throws -> (String, [NativeAgentToolCall]) {
        while true {
            try Task.checkCancellation()
            let before = self
            do { return try await next(tools: tools, structuredCompletion: structuredCompletion) }
            catch {
                guard allowed, !Task.isCancelled, confirm != nil || ModelRecoveryCenter.shared.settings != nil,
                      let fault = Self.recoverableFailure(error),
                      !(allowSearchFallback && fault.status == 403) else { throw error }
                let account = options.openCodeProvider.account
                if confirm == nil { fault.record(for: account) }
                let item = ModelRecovery(.agent, failure: fault, original: lumi, account: account)
                item.lumi = lumi != nil
                item.russian = lumi?.unicodeScalars.contains { (0x0400...0x04ff).contains($0.value) } ?? false
                item.caption = item.russian ? "Вопрос сохранён. Можно повторить только запрос к модели."
                    : "The request is paused. Completed steps won’t run again."
                item.action = item.russian ? "Повторить" : "Retry"
                let resume = confirm ?? { await ModelRecoveryCenter.shared.waitForRetry($0) }
                guard await resume(item) else { throw error }
                try Task.checkCancellation()
                try options.checkLiveTurn()
                self = before
                key = try readKey()
            }
        }
    }

    static func recoverableFailure(_ error: Error) -> ModelFailure? {
        if let failure = error as? ModelFailure { return failure }
        if let url = error as? URLError, url.code != .cancelled { return ModelFailure(error: url) }
        if case NativeAgentError.service(_, let status, _) = error,
           [401, 402, 403, 404, 408, 429].contains(status) || (500...599).contains(status) {
            return ModelFailure.http(status)
        }
        if case NativeAgentError.message(let text) = error, text == Self.outputLimitMessage {
            return ModelFailure(.incomplete)
        }
        return nil
    }
}

extension ModelRecoveryCenter {
    func waitForRetry(_ item: ModelRecovery) async -> Bool {
        let (stream, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        item.operation = { _ in
            signal.yield(true)
            signal.finish()
            return nil
        }
        item.onDiscard = { signal.finish() }
        offer(item)
        defer { remove(item); signal.finish() }
        for await value in stream { return value && !Task.isCancelled }
        return false
    }
}
