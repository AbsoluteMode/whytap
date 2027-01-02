import Foundation

/// The selected mode is a contract for the whole take, including recovery and
/// Retry. Smart never substitutes the raw transcript after a cleanup failure.
/// WHY: .project-docs/decisions/2026-10-19-strict-drop-modes.md
struct DropOutputPolicy {
    let mode: TranscriptionMode

    struct Prepared: Equatable {
        let text: String
        var fired = DropWords.Fired()
    }

    @MainActor
    func prepare(
        rawText: String,
        fillerTerms: DropWords,
        preservingMarkdown: () -> Bool = { false },
        cleanup: () async throws -> String
    ) async throws -> String {
        try await prepareDetailed(rawText: rawText, words: fillerTerms, preservingMarkdown: preservingMarkdown,
                                  cleanup: cleanup).text
    }

    /// `prepare` with what the user's lists changed.
    @MainActor
    func prepareDetailed(
        rawText: String,
        words: DropWords,
        preservingMarkdown: () -> Bool = { false },
        cleanup: () async throws -> String
    ) async throws -> Prepared {
        try Task.checkCancellation()
        let output: String
        switch mode {
        case .fast: output = rawText
        case .smart: output = try await cleanup()
        }
        try Task.checkCancellation()
        var fired = DropWords.Fired()
        let filter: (String) -> String = { words.apply($0, fired: &fired) }
        let markdown = mode == .smart && preservingMarkdown()
        let withoutFillers = markdown
            ? SmartMarkdownProtection.filtering(output, apply: filter) : filter(output)
        // Both modes: a provider can leave a space before a mark ("слово ?").
        // Run on the real text, not the masked one, so a mark right after
        // inline code is tightened while code bytes and links stay intact.
        let filtered = DropPunctuationSpacing.apply(
            withoutFillers,
            protecting: markdown ? SmartMarkdownProtection.codeRanges(in: withoutFillers) : []
        )
        if filtered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard mode == .fast else { throw OpenRouterLLMError.emptyContent }
            return Prepared(text: rawText)
        }
        return Prepared(text: filtered, fired: fired)
    }

    /// Provider bodies and URLs can include dictated content or credentials.
    /// Only fixed copy and the numeric HTTP status reach the island or log.
    static func failureMessage(for error: Error, feature: AIFeature = .dropSmartCleanup) -> String {
        let name = feature == .dropEdit ? "Edit" : "Smart"
        switch error as? OpenRouterLLMError {
        case .notConfigured, .missingKey, .missingBaseURL, .invalidBaseURL, .missingModel:
            return "Set up \(name) in Keys & models"
        case .unexpectedStatus(let status, _):
            return "\(name) failed (\(status))"
        case .emptyContent:
            return "\(name) returned no text"
        default:
            return "\(name) unavailable"
        }
    }

    static func requiresConfiguration(for error: Error) -> Bool {
        switch error as? OpenRouterLLMError {
        case .notConfigured, .missingKey, .missingBaseURL, .invalidBaseURL, .missingModel:
            return true
        case .unexpectedStatus(let status, _):
            return [400, 401, 402, 403, 404].contains(status)
        default:
            return false
        }
    }
}

/// A Drop take whose paste was refused (`AutoPasteEngine.PasteRefusal`):
/// its final text is kept in memory so Retry pastes it again without new
/// processing, until Retry succeeds, the user closes it or a new take
/// discards it.
struct DropPasteRetry {
    let text: String
    let rawTranscript: String
    let formatting: SmartFormattingProfile
    /// The app the refused take was bound to; Retry pastes only there.
    private(set) var target: AutoPasteEngine.RememberedTarget?
    private(set) var needsInputField = false

    mutating func bind(to recipient: AutoPasteEngine.RememberedTarget) {
        guard needsInputField else { return }
        target = recipient
        needsInputField = false
    }

    @MainActor static func verifiedRecipient(original: AutoPasteEngine.RememberedTarget?,
                                             current: AutoPasteEngine.RememberedTarget?) -> AutoPasteEngine.RememberedTarget? {
        guard let original, current?.pid == original.pid,
              let field = original.returnedField, field.focused() else { return nil }
        return original
    }

    /// A later partial Retry must not create another history row.
    private(set) var historyID: Int64?

    @discardableResult
    mutating func recordHistoryIfNeeded(using recorder: DropHistoryRecorder?, targetApp: String?) -> Bool {
        if historyID == nil {
            historyID = recorder?.recordID(
                rawTranscript: rawTranscript, formattedText: text, targetApp: targetApp
            )
        }
        return historyID != nil
    }

    /// The kept take after `engine` refused its paste in a retryable way,
    /// or nil when the last paste was not a retryable refusal (it pasted,
    /// or stopped for quit, held modifiers or a failed write).
    static func make(
        from outcome: AutoPasteEngine.PasteOutcome,
        text: String,
        rawTranscript: String,
        formatting: SmartFormattingProfile
    ) -> (retry: DropPasteRetry, refusal: AutoPasteEngine.PasteRefusal)? {
        guard !outcome.pasted, !outcome.partialUnicode, let refusal = outcome.refusal else { return nil }
        let retry = DropPasteRetry(
            text: text, rawTranscript: rawTranscript, formatting: formatting, target: outcome.target,
            needsInputField: refusal == .noInputField
        )
        return (retry, refusal)
    }

    /// The same from the engine's most recently finished paste; only valid
    /// right after the caller's own awaited paste returned.
    @MainActor
    static func make(
        after engine: AutoPasteEngine,
        text: String,
        rawTranscript: String,
        formatting: SmartFormattingProfile
    ) -> (retry: DropPasteRetry, refusal: AutoPasteEngine.PasteRefusal)? {
        engine.lastOutcome.flatMap { make(from: $0, text: text, rawTranscript: rawTranscript, formatting: formatting) }
    }

    /// The short reason shown next to Retry.
    static func message(for refusal: AutoPasteEngine.PasteRefusal) -> String {
        switch refusal {
        case .noInputField: return "Focus the text field, then retry"
        case .targetNotInFront: return "Couldn't paste — app not in front"
        case .whytapHasFocus: return "Whytap has focus"
        case .fieldChanged: return "Refocus the field"
        case .remoteClipboard: return "Clipboard from another device — retry later"
        case .clipboardChanged: return "Couldn't paste — clipboard changed"
        }
    }
}

/// A later take detaches the transcript for copy-only recovery.
struct DropProcessingRetry {
    let rawText: String
    let targetApp: String?
    let targetPID: pid_t?
    let mode: TranscriptionMode
}

/// Carries one take's raw-partial paste outcome from `pasteRaw` to
/// `parkRefusedPartial` within the same delivery sink.
@MainActor
final class DropPasteOutcomeBox {
    var value: AutoPasteEngine.PasteOutcome?
}
