import Foundation

/// The selected mode is a contract for the whole take, including recovery and
/// Retry. Smart never substitutes the raw transcript after a cleanup failure.
/// WHY: .project-docs/decisions/2026-10-19-strict-drop-modes.md
struct DropOutputPolicy {
    let mode: TranscriptionMode

    @MainActor
    func prepare(
        rawText: String,
        fillerTerms: [String],
        preservingMarkdown: () -> Bool = { false },
        cleanup: () async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        let output: String
        switch mode {
        case .fast: output = rawText
        case .smart: output = try await cleanup()
        }
        try Task.checkCancellation()
        let filter: (String) -> String = { DropFillerFilter.apply($0, removing: fillerTerms) }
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
            return rawText
        }
        return filtered
    }

}
