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

    struct Decision: Equatable, Sendable {
        enum Status: String, Sendable { case invalidInput, failed, rejected, accepted }
        let mode: TranscriptionMode
        let correctionOnly: Bool
        let previousCount: Int
        let speechCount: Int
        var action: DropEditRequest.Action?
        var status: Status = .invalidInput
        var outputCount: Int = 0
    }

    func decision(_ event: Decision) {
        os_log("decision turn_id=%{public}@ mode=%{public}@ policy=%{public}@ action=%{public}@ status=%{public}@ previous_chars=%{public}d speech_chars=%{public}d output_chars=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, event.mode.rawValue,
               event.correctionOnly ? "edit_only" : "automatic", event.action?.rawValue ?? "unknown",
               event.status.rawValue, event.previousCount, event.speechCount, event.outputCount)
    }

    enum Outcome: String {
        case confirmed, unchanged, blocked, unconfirmed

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

    func ordinaryDrop(hadOffer: Bool) {
        os_log("ordinary turn_id=%{public}@ reason=%{public}@", log: Self.log, type: .default,
               turnID.uuidString, hadOffer ? "unverified" : "no_offer")
    }

    func unconfirmed(_ check: DropEditTarget.Check, singlePatch: Bool, originalSelected: Bool) {
        os_log("unconfirmed turn_id=%{public}@ check=%{public}@ single_patch=%{public}d original_selected=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, check.rawValue,
               singlePatch ? 1 : 0, originalSelected ? 1 : 0)
    }
}
