import Foundation
import OSLog

/// Correlate a repeat with the Drop turn, including a manual Retry after
/// the original turn trace ended. Only UUIDs, fixed labels and counts.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
struct DropEditDiagnostics: Sendable {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "drop-edit")
    let turnID: UUID

    init(turnID: String? = nil) {
        self.turnID = turnID.flatMap(UUID.init(uuidString:)) ?? UUID()
    }

    /// One initial paste. Reuse the verification reads, never query the editor
    /// for logging. A later unreadable sample must not inherit earlier deltas.
    @MainActor final class PasteProbe {
        private(set) var attempts = 0
        private(set) var first: DropEditTarget.Check?
        private(set) var last: DropEditTarget.Check?
        private(set) var lengthDelta: Int?
        private(set) var caretDelta: Int?
        private(set) var selectionLength: Int?
        private var started: ContinuousClock.Instant?

        func beginAttempt() {
            if started == nil { started = .now }
            attempts += 1
            lengthDelta = nil
            caretDelta = nil
            selectionLength = nil
        }

        func observe(count: Int, expectedCount: Int, selection: NSRange?, expectedCaret: Int) {
            if count >= 0 { lengthDelta = count - expectedCount }
            if let selection, selection.location >= 0, selection.location != NSNotFound {
                caretDelta = selection.location - expectedCaret
                selectionLength = selection.length
            }
        }

        func record(_ result: DropEditTarget.Check) {
            if first == nil { first = result }
            last = result
        }

        func logFailure(turnID: String, log: OSLog) {
            guard let first, let last, let started else { return }
            let elapsed = started.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            // A matching read can still be waiting for a stable trailing break.
            os_log("drop edit verification turn_id=%{public}@ status=unconfirmed first_check=%{public}@ check=%{public}@ attempts=%{public}d elapsed_ms=%{public}lld length_delta=%{public}@ caret_delta=%{public}@ selection_length=%{public}@",
                   log: log, type: .default, UUID(uuidString: turnID)?.uuidString ?? "unavailable",
                   first == .ready ? "pending_break" : first.rawValue,
                   last == .ready ? "pending_break" : last.rawValue, attempts, ms,
                   lengthDelta.map(String.init) ?? "na", caretDelta.map(String.init) ?? "na",
                   selectionLength.map(String.init) ?? "na")
        }
    }

    struct Decision: Equatable, Sendable {
        enum Status: String, Sendable { case invalidInput, cancelled, failed, rejected, accepted }
        let mode: TranscriptionMode
        let correctionOnly: Bool
        let previousCount: Int
        let speechCount: Int
        var action: DropEditRequest.Action?
        var status: Status = .invalidInput
        var outputCount: Int = 0
    }

    func decision(_ event: Decision) {
        // A superseded or stopped request is not a provider failure.
        let status: Decision.Status = event.status == .failed && Task.isCancelled ? .cancelled : event.status
        os_log("decision turn_id=%{public}@ mode=%{public}@ policy=%{public}@ action=%{public}@ status=%{public}@ previous_chars=%{public}d speech_chars=%{public}d output_chars=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, event.mode.rawValue,
               event.correctionOnly ? "edit_only" : "automatic", event.action?.rawValue ?? "unknown",
               status.rawValue, event.previousCount, event.speechCount, event.outputCount)
    }

    enum Outcome: String {
        case confirmed, unchanged, blocked, unconfirmed, partial

        init(delivered: Bool, mayHavePosted: Bool) {
            if delivered { self = mayHavePosted ? .confirmed : .unchanged }
            else { self = mayHavePosted ? .unconfirmed : .blocked }
        }
    }

    func delivery(_ outcome: Outcome, action: DropEditRequest.Action, newDraft: Bool, cached: Bool) {
        os_log("delivery turn_id=%{public}@ action=%{public}@ outcome=%{public}@ new_draft=%{public}d cached=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, action.rawValue, outcome.rawValue,
               newDraft ? 1 : 0, cached ? 1 : 0)
    }

    func fieldBlocked(_ check: DropEditTarget.Check, cached: Bool) {
        os_log("field_blocked turn_id=%{public}@ check=%{public}@ cached=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, check.rawValue, cached ? 1 : 0)
    }

    func ordinaryDrop(hadOffer: Bool) {
        os_log("ordinary turn_id=%{public}@ reason=%{public}@", log: Self.log, type: .default,
               turnID.uuidString, hadOffer ? "unverified" : "no_offer")
    }
}
