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
        enum Status: String, Sendable { case invalidInput, cancelled, failed, rejected, accepted }
        enum Phase: String, Sendable { case single, preview, final }
        let mode: TranscriptionMode
        let correctionOnly: Bool
        let previousCount: Int
        let speechCount: Int
        var phase: Phase = .single
        var rejection: DropEditRequest.Rejection?
        var action: DropEditRequest.Action?
        var status: Status = .invalidInput
        var outputCount: Int = 0
    }

    func decision(_ event: Decision) {
        // A superseded or stopped request is not a provider failure.
        let status: Decision.Status = event.status == .failed && Task.isCancelled ? .cancelled : event.status
        os_log("decision turn_id=%{public}@ mode=%{public}@ policy=%{public}@ action=%{public}@ status=%{public}@ previous_chars=%{public}d speech_chars=%{public}d output_chars=%{public}d phase=%{public}@ reason=%{public}@",
               log: Self.log, type: .default, turnID.uuidString, event.mode.rawValue,
               event.correctionOnly ? "edit_only" : "automatic", event.action?.rawValue ?? "unknown",
               status.rawValue, event.previousCount, event.speechCount, event.outputCount,
               event.phase.rawValue, event.rejection?.rawValue ?? "none")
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
    // This is local pipeline metadata. Never inspect a field or a view
    // for logging. Report only transitions the existing checks observed.
    enum Capture: String { case local, noRoute, noRecipient, focus, inaccessible, notTextRole, notEditable, range }

    func missedCapture(_ reason: Capture) {
        os_log("capture turn_id=%{public}@ reason=%{public}@", log: Self.log, type: .default,
               turnID.uuidString, reason.rawValue)
    }

    enum Offer: Equatable {
        case field(DropEditTarget.Check, eligible: Bool)
        case expired, disabled, stopped
    }

    func offer(_ state: Offer) {
        let check: String
        let eligible: Bool
        switch state {
        case .field(let observed, let available): check = observed.rawValue; eligible = available
        case .expired: check = "expired"; eligible = false
        case .disabled: check = "disabled"; eligible = false
        case .stopped: check = "stopped"; eligible = false
        }
        os_log("offer turn_id=%{public}@ check=%{public}@ eligible=%{public}d",
               log: Self.log, type: .default, turnID.uuidString, check, eligible ? 1 : 0)
    }

    enum Edge: String { case drop, otherWing, suppressed, requested, appeared, disappeared }

    static func edge(_ state: Edge) {
        os_log("edge_hint state=%{public}@", log: log, type: .default, state.rawValue)
    }

}
