import Foundation
import OSLog

/// Correlate a repeat with the Drop turn, including a manual Retry after
/// the original turn trace ended. Only UUIDs, fixed labels and counts.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
struct DropEditDiagnostics: Sendable {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "drop-edit")
    let turnID: UUID

    private let journal: DropEditJournal?

    init(turnID: String? = nil, journal: DropEditJournal? = .owner) {
        self.turnID = turnID.flatMap(UUID.init(uuidString:)) ?? UUID()
        self.journal = journal
    }

    /// Only this file can construct a line. Callers supply typed events,
    /// never interpolated strings, an editor value or a provider error.
    struct Entry: Sendable {
        let line: String
        fileprivate init(_ name: StaticString, _ id: UUID, _ fields: String) {
            line = "\(name) turn_id=\(id.uuidString) \(fields)"
        }
    }

    private func log(_ name: StaticString, _ fields: String) {
        let entry = Entry(name, turnID, fields)
        os_log("%{public}@", log: Self.log, type: .default, entry.line)
        journal?.append(entry)
    }

    enum Live: String {
        case retry, confirmed, blocked, superseded, unconfirmed, cancelled, deferred, alreadyApplied, emptyRepeat
    }

    func live(_ event: Live) {
        log("live", "event=\(event.rawValue)")
    }

    enum Placeholder: String { case none, newline, marker }

    private static func saveVerification(turnID: String, check: DropEditTarget.Check, attempts: Int,
                                         lengthDelta: Int?, caretDelta: Int?, selectionLength: Int?,
                                         start: Int, tail: Int, placeholder: Placeholder) {
        guard let id = UUID(uuidString: turnID) else { return }
        func value(_ number: Int?) -> String { number.map(String.init) ?? "na" }
        DropEditJournal.owner?.append(Entry("verification", id,
            "check=\(check.rawValue) attempts=\(attempts) length_delta=\(value(lengthDelta)) " +
            "caret_delta=\(value(caretDelta)) selection_length=\(value(selectionLength)) " +
            "start=\(start) tail=\(tail) placeholder=\(placeholder.rawValue)"))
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
        private(set) var start = 0
        private(set) var tail = 0
        private(set) var placeholder: DropEditDiagnostics.Placeholder = .none

        func bind(start: Int, tail: Int, placeholder: DropEditDiagnostics.Placeholder) {
            self.start = start
            self.tail = tail
            self.placeholder = placeholder
        }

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
            DropEditDiagnostics.saveVerification(turnID: turnID, check: last, attempts: attempts,
                lengthDelta: lengthDelta, caretDelta: caretDelta, selectionLength: selectionLength,
                start: start, tail: tail, placeholder: placeholder)
            // A matching read can still be waiting for a stable trailing break.
            os_log("drop edit verification turn_id=%{public}@ status=unconfirmed first_check=%{public}@ check=%{public}@ attempts=%{public}d elapsed_ms=%{public}lld length_delta=%{public}@ caret_delta=%{public}@ selection_length=%{public}@ start=%{public}d tail=%{public}d placeholder=%{public}@",
                   log: log, type: .default, UUID(uuidString: turnID)?.uuidString ?? "unavailable",
                   first == .ready ? "pending_break" : first.rawValue,
                   last == .ready ? "pending_break" : last.rawValue, attempts, ms,
                   lengthDelta.map(String.init) ?? "na", caretDelta.map(String.init) ?? "na",
                   selectionLength.map(String.init) ?? "na", start, tail, placeholder.rawValue)
        }
    }

    struct Decision: Equatable, Sendable {
        enum Status: String, Sendable { case invalidInput, cancelled, failed, rejected, waiting, accepted }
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
        var elapsedMS: Int64 = 0
        var responseBytes = 0
        var repairedEnvelope = false
        var retry = false
    }

    func decision(_ event: Decision) {
        // A superseded or stopped request is not a provider failure.
        let status: Decision.Status = event.status == .failed && Task.isCancelled ? .cancelled : event.status
        log("decision", "mode=\(event.mode.rawValue) policy=\(event.correctionOnly ? "edit_only" : "automatic") " +
            "action=\(event.action?.rawValue ?? "unknown") status=\(status.rawValue) " +
            "previous_chars=\(event.previousCount) speech_chars=\(event.speechCount) output_chars=\(event.outputCount) " +
            "phase=\(event.phase.rawValue) reason=\(event.rejection?.rawValue ?? "none") " +
            "elapsed_ms=\(event.elapsedMS) response_bytes=\(event.responseBytes) " +
            "retry=\(event.retry ? 1 : 0) repaired_envelope=\(event.repairedEnvelope ? 1 : 0)")
    }

    enum Outcome: String {
        case confirmed, unchanged, blocked, unconfirmed, partial

        init(delivered: Bool, mayHavePosted: Bool) {
            if delivered { self = mayHavePosted ? .confirmed : .unchanged }
            else { self = mayHavePosted ? .unconfirmed : .blocked }
        }
    }

    func delivery(_ outcome: Outcome, action: DropEditRequest.Action, newDraft: Bool, cached: Bool) {
        log("delivery", "action=\(action.rawValue) outcome=\(outcome.rawValue) new_draft=\(newDraft ? 1 : 0) cached=\(cached ? 1 : 0)")
    }

    func fieldBlocked(_ check: DropEditTarget.Check, cached: Bool) {
        log("field_blocked", "check=\(check.rawValue) cached=\(cached ? 1 : 0)")
    }

    func ordinaryDrop(hadOffer: Bool) {
        log("ordinary", "reason=\(hadOffer ? "unverified" : "no_offer")")
    }

    // This is local pipeline metadata. Never inspect a field or a view
    // for logging. Report only transitions the existing checks observed.
    enum Capture: String { case local, noRoute, noRecipient, focus, inaccessible, notTextRole, notEditable, range }

    func missedCapture(_ reason: Capture) {
        log("capture", "reason=\(reason.rawValue)")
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
        log("offer", "check=\(check) eligible=\(eligible ? 1 : 0)")
    }

    enum Edge: String { case drop, otherWing, suppressed, requested, appeared, disappeared }

    static func edge(_ state: Edge) {
        os_log("edge_hint state=%{public}@", log: log, type: .default, state.rawValue)
    }

}
