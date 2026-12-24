#if WHYTAP_OWNER_SWITCH_JOURNAL
import Foundation

struct OwnerSwitchContext: Equatable, Sendable {
    let run = UUID()
    let language: String
    var pid: pid_t?
}

/// Only Metadata is encodable. The in-memory readings let us bind to the exact
/// word in a composer and distinguish keeping a correction from reverting it.
/// WHY: docs/decisions/2026-12-24-owner-switch-decisions.md
struct OwnerSwitchDecision: Equatable, Sendable {
    struct Metadata: Encodable, Equatable, Sendable {
        let event = "decision"
        let at = Date()
        let id = UUID()
        let run: UUID
        let action: String
        let rule: String
        let from: String
        let to: String
        let words: Int
        let local: Bool
    }

    let metadata: Metadata
    let pid: pid_t?
    let original: String
    let expected: String

    init(context: OwnerSwitchContext, local: Bool, prior: Int, word: String?, rule: String?,
         edit: SwitchEdit?, undo: Bool) {
        let action: String
        if rule != nil {
            action = edit != nil ? "replace" : (rule?.contains(":waits") == true ? "wait" : "keep")
        } else if undo {
            action = edit?.undoable == true ? "partialUndo" : "undo"
        } else {
            action = "manual"
        }
        original = (edit?.original ?? word ?? "").trimmingCharacters(in: .whitespaces)
        expected = edit?.text.trimmingCharacters(in: .whitespaces) ?? original
        pid = local ? nil : context.pid
        metadata = Metadata(run: context.run, action: action, rule: rule ?? action,
                            from: prior == 0 ? "en" : context.language,
                            to: (edit?.layout ?? prior) == 0 ? "en" : context.language,
                            words: expected.split(separator: " ").count, local: local)
    }
}

/// One decision can cover several words. No unsubmitted readings, rejected
/// candidates, drafts or neighbouring text go to disk.
struct OwnerSwitchSubmission: Encodable, Sendable {
    let event = "submission"
    let at: Date
    let message: UUID
    let id: UUID
    let app: String
    let trigger: String
    let outcome: String
    let final: String?

    init(decision: OwnerSwitchDecision, final text: String?, message: UUID, at: Date,
         app: String, trigger: String) {
        self.at = at
        self.message = message
        id = decision.metadata.id
        self.app = app
        self.trigger = trigger
        guard let text, !text.isEmpty else {
            outcome = "removedOrAmbiguous"
            final = nil
            return
        }
        outcome = text == decision.expected ? "asDecided" : (text == decision.original ? "original" : "edited")
        // Keep only lexical words within the span. Skip numbers, links,
        // identifiers, long opaque tokens and edits expanding into a sentence.
        let words = text.split(whereSeparator: \.isWhitespace)
        let allowed = CharacterSet.letters.union(.nonBaseCharacters)
            .union(CharacterSet(charactersIn: "-'’"))
        let safe = !words.isEmpty && words.count <= decision.metadata.words && words.allSatisfy {
            let word = String($0).trimmingCharacters(in: .punctuationCharacters)
            return !word.isEmpty && word.count <= 48 && word.unicodeScalars.allSatisfy(allowed.contains)
                && word.unicodeScalars.contains(where: CharacterSet.letters.contains)
        }
        final = safe ? words.joined(separator: " ") : nil
    }
}
#endif
