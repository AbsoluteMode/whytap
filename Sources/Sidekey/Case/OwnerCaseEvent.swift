#if WHYTAP_OWNER_CASE_JOURNAL
import Foundation

// WHY: docs/decisions/2026-12-26-owner-case-protect.md
// A trigger explains why the reader ran. It does not attribute a leak.
struct OwnerCaseTrigger: Sendable {
    enum Reason: String, Encodable, Sendable {
        case unlock, reEnabled, poll, copy, keyAdded, keyRemoved, keyEdited, projectChange, accessChange, vaultChange
    }
    let reason: Reason
    // Only used in memory to distinguish a copy of another key.
    private let copied: UUID?

    init(_ reason: Reason, copied: UUID? = nil) {
        self.reason = reason
        self.copied = copied
    }

    func copiedSameKey(as key: UUID) -> Bool? { copied.map { $0 == key } }

    static func change(from old: CaseVaultPayload?, to new: CaseVaultPayload?) -> Self {
        guard let old, let new else { return Self(.vaultChange) }
        if new.secrets.count > old.secrets.count { return Self(.keyAdded) }
        if new.secrets.count < old.secrets.count { return Self(.keyRemoved) }
        for (before, after) in zip(old.secrets, new.secrets) where before != after {
            if before.id == after.id, after.copyCount > before.copyCount {
                return Self(.copy, copied: after.id)
            }
            return Self(.keyEdited)
        }
        if old.projects != new.projects { return Self(.projectChange) }
        if old.apps != new.apps || old.timedApprovalMinutes != new.timedApprovalMinutes { return Self(.accessChange) }
        return Self(.vaultChange)
    }
}

struct OwnerCaseOrigin: Encodable, Sendable {
    enum Clock: String, Encodable, Sendable { case record, fileModified, database }
    let at: Date
    let clock: Clock
    let field: CaseHistoryMatchKind
}

// No general text, payload, file path or stable identifier crosses the write queue.
// The correlation ID is the notice's freshly generated UUID, never the vault key ID.
struct OwnerCaseEvent: Encodable, Sendable {
    private enum Event: String, Encodable, Sendable { case start, detected, shown }
    private let event: Event
    private let at: Date
    private var build: Int?
    private var notice: UUID?
    private var source: String?
    private var origin: OwnerCaseOrigin?
    private var scanAt: Date?
    private var trigger: OwnerCaseTrigger.Reason?
    private var copiedSameKey: Bool?
    private var newKeys: Int?
    private var sameValueKeys: Int?
    private var waitedForSpace: Bool?

    static func start(build: Int) -> Self {
        Self(event: .start, at: Date(), build: build)
    }

    static func detected(notice: UUID, at: Date, source: CaseHistorySource, origin: OwnerCaseOrigin,
                         scanAt: Date, trigger: OwnerCaseTrigger.Reason, copiedSameKey: Bool?,
                         newKeys: Int, sameValueKeys: Int) -> Self {
        Self(event: .detected, at: at, notice: notice, source: source.rawValue, origin: origin,
             scanAt: scanAt, trigger: trigger, copiedSameKey: copiedSameKey,
             newKeys: newKeys, sameValueKeys: sameValueKeys)
    }

    static func shown(notice: UUID, waitedForSpace: Bool) -> Self {
        Self(event: .shown, at: Date(), notice: notice, waitedForSpace: waitedForSpace)
    }
}
#endif
