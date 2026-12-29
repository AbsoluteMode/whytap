import CryptoKit
import Foundation

/// Weighs repeated corrections without keeping their words: every key is an
/// HMAC under a random per-install salt, with day numbers. Local defaults,
/// outside backup and sync, never logged. A salted hash of a short word is a
/// pseudonym, not encryption.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
final class AdaptiveDictationLedger {
    static let key = "sidekey.adaptiveDictation.ledger.v1"
    /// Fixes and untouched uses count for this many days.
    static let windowDays = 30
    static let maxEntries = 2_000
    static let maxUses = 200
    /// Phrases of the usual use, per period of `windowDays` / 2.
    static let maxUsual = 10_000
    static let maxUsualWords = 2

    private struct Uses: Codable {
        /// Days of untouched uses in takes the user edited, and in the rest.
        var edited: [Int] = []
        var unedited: [Int] = []
    }

    private struct Stored: Codable {
        var salt: Data
        var submittedOnly: Bool? = true
        var fixes: [String: [Int]] = [:]
        /// Only for phrases that were corrected at least once.
        var kept: [String: Uses] = [:]
        var declined: Set<String> = []
        /// How often each short phrase was left alone in edited takes, in this
        /// period and the one before it. Counted from the start, so a word the
        /// user normally keeps ("не", "the") is known before its first cut:
        /// this is what protects meaning in every language, without word lists.
        var usual: [String: Int] = [:]
        var usualBefore: [String: Int] = [:]
        var period = 0
    }

    private let defaults: UserDefaults
    private let now: () -> Date
    private var stored: Stored

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.key), let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            // Older counts include unsent drafts. Keep explicit answers and
            // their salt so the same declined rules remain suppressed.
            stored = decoded.submittedOnly == true ? decoded : Stored(salt: decoded.salt, declined: decoded.declined)
        } else {
            stored = Stored(salt: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        }
    }

    /// Records one watched take (each correction counts once per take) and
    /// returns the candidates with enough proof, never a declined one.
    func observe(_ observation: AdaptiveObservation) -> [AdaptiveCandidate] {
        let today = Int(now().timeIntervalSince1970 / 86_400)
        prune(today: today)
        for candidate in observation.candidates {
            if let subject = candidate.subject, stored.kept[digest(subject)] == nil { stored.kept[digest(subject)] = Uses() }
        }
        if observation.edited {
            for phrase in observation.kept where phrase.split(separator: " ").count <= Self.maxUsualWords {
                let hash = short(phrase)
                if stored.usual[hash] != nil || stored.usual.count < Self.maxUsual { stored.usual[hash, default: 0] += 1 }
            }
        }
        if !stored.kept.isEmpty {
            for phrase in observation.kept {
                let hash = digest(phrase)
                guard var uses = stored.kept[hash] else { continue }
                if observation.edited { uses.edited = (uses.edited + [today]).suffix(Self.maxUses) }
                else { uses.unedited = (uses.unedited + [today]).suffix(Self.maxUses) }
                stored.kept[hash] = uses
            }
        }
        var ready: [AdaptiveCandidate] = []
        var counted = Set<String>()
        for candidate in observation.candidates where !stored.declined.contains(digest(candidate.suggestion.identity)) {
            let hash = digest(candidate.countKey)
            if counted.insert(hash).inserted { stored.fixes[hash, default: []].append(today) }
            if let evidence = candidate.vocabularyEvidence {
                let term = digest(evidence)
                if counted.insert(term).inserted { stored.fixes[term, default: []].append(today) }
            }
            if meets(candidate, fixes: stored.fixes[hash] ?? []) { ready.append(candidate) }
        }
        save()
        return ready
    }

    private func meets(_ candidate: AdaptiveCandidate, fixes: [Int]) -> Bool {
        let bar = candidate.bar
        guard fixes.count >= bar.fixes, Set(fixes).count >= bar.days else { return false }
        guard let subject = candidate.subject, let uses = stored.kept[digest(subject)] else { return true }
        let kept: Int
        switch bar.kept {
        case .ignored: return true
        case .inEditedTakes:
            let hash = short(subject)
            kept = max(uses.edited.count, (stored.usual[hash] ?? 0) + (stored.usualBefore[hash] ?? 0))
        case .inAllTakes: kept = uses.edited.count + uses.unedited.count
        }
        return Double(kept) <= Double(kept + fixes.count) * bar.maxKeptShare
    }

    /// Never offered again.
    func decline(_ candidate: AdaptiveCandidate) {
        stored.declined.insert(digest(candidate.suggestion.identity))
        reset(candidate)
    }

    /// Accepted, or let go: counting starts over.
    func reset(_ candidate: AdaptiveCandidate) {
        stored.fixes[digest(candidate.countKey)] = nil
        if let key = candidate.vocabularyEvidence { stored.fixes[digest(key)] = nil }
        save()
    }

    private func prune(today: Int) {
        let period = today / (Self.windowDays / 2)
        if period != stored.period {
            stored.usualBefore = period == stored.period + 1 ? stored.usual : [:]
            stored.usual = [:]
            stored.period = period
        }
        let first = today - Self.windowDays
        stored.fixes = stored.fixes.compactMapValues { days in
            let recent = days.filter { $0 > first }
            return recent.isEmpty ? nil : recent
        }
        stored.kept = stored.kept.mapValues { Uses(edited: $0.edited.filter { $0 > first }, unedited: $0.unedited.filter { $0 > first }) }
        for key in stored.fixes.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) })
            .prefix(max(0, stored.fixes.count - Self.maxEntries)).map(\.key) { stored.fixes[key] = nil }
        for key in stored.kept.sorted(by: { ($0.value.edited.last ?? 0) < ($1.value.edited.last ?? 0) })
            .prefix(max(0, stored.kept.count - Self.maxEntries)).map(\.key) { stored.kept[key] = nil }
    }

    private func digest(_ value: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: stored.salt))).base64EncodedString()
    }

    /// Enough to tell phrases apart, and small: there are thousands.
    private func short(_ value: String) -> String { String(digest(value).prefix(8)) }

    private func save() {
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.key) }
    }
}
