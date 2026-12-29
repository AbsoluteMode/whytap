import Foundation

/// One thing Adaptive Dictation could offer. Plain text lives only in memory;
/// the ledger keeps salted hashes.
enum AdaptiveSuggestion: Equatable {
    case vocabAdd(term: String)
    case vocabRemove(term: String)
    /// The provider writes `heard`; the user wants `wanted`.
    case replaceAdd(DropReplacement)
    /// A rule the user keeps undoing.
    case replaceRemove(DropReplacement)
    /// `setOff`: cut only between pauses (AdaptiveFillerFilter); otherwise everywhere.
    case fillerAdd(term: String, setOff: Bool)
    /// A filler the user types back: stop cutting it.
    case fillerRemove(term: String)
    /// The term would help but the current route's list is full.
    case vocabFull(term: String, usage: VocabularyBudget.Usage)

    /// What a "never" answer is remembered for.
    var identity: String {
        switch self {
        case .vocabAdd(let term), .vocabFull(let term, _): return "vocab+|" + AdaptiveToken.key(term)
        case .vocabRemove(let term): return "vocab-|" + AdaptiveToken.key(term)
        case .replaceAdd(let rule): return "replace+|" + AdaptiveToken.key(rule.heard) + "|" + AdaptiveToken.key(rule.wanted)
        case .replaceRemove(let rule): return "replace-|" + AdaptiveToken.key(rule.heard)
        case .fillerAdd(let term, _): return "filler+|" + AdaptiveToken.key(term)
        case .fillerRemove(let term): return "filler-|" + AdaptiveToken.key(term)
        }
    }
}

/// How much proof a suggestion needs. The bar follows what a wrong answer
/// costs: a Vocab term is only a hint to the provider; Replace and Filler
/// rewrite every later take without asking.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
struct AdaptiveBar: Equatable {
    enum Kept: Equatable {
        /// Leaving the word alone is no evidence.
        case ignored
        /// Counts in takes where the user edited something: an untouched take
        /// may simply not have been read.
        case inEditedTakes
        /// Counts in every watched take: the word has an ordinary meaning.
        case inAllTakes
    }

    let fixes: Int
    var days = 1
    var kept = Kept.ignored
    /// The largest share of takes where the word was left as it was.
    var maxKeptShare = 1.0

    static let vocab = AdaptiveBar(fixes: 2)
    static let undo = AdaptiveBar(fixes: 2)
    /// `heard` is no dictionary word: only the provider writes it.
    static let replaceNonWord = AdaptiveBar(fixes: 3, kept: .inEditedTakes, maxKeptShare: 0.34)
    /// Another form of a rule the user already accepted ("клода" after "клод").
    static let replaceKnownForm = AdaptiveBar(fixes: 1, kept: .inEditedTakes, maxKeptShare: 0.34)
    /// `heard` is an ordinary word ("кодекс" for Codex).
    static let replaceForeignName = AdaptiveBar(fixes: 4, days: 2, kept: .inAllTakes, maxKeptShare: 0.1)
    /// One ordinary word for another of the same script.
    static let replaceOrdinary = AdaptiveBar(fixes: 5, days: 3, kept: .inAllTakes, maxKeptShare: 0.1)
    /// A word the user deletes before sending, whatever word it is: Whytap
    /// does not judge it and has no word lists in any language. It only
    /// compares how often the user deletes it with how often they leave it.
    static let filler = AdaptiveBar(fixes: 2, kept: .inEditedTakes, maxKeptShare: 0.25)
    /// A whole sentence the provider makes up after the speech.
    static let fillerTail = AdaptiveBar(fixes: 2, kept: .inAllTakes, maxKeptShare: 0.1)
}

struct AdaptiveCandidate: Equatable {
    let suggestion: AdaptiveSuggestion
    let bar: AdaptiveBar
    /// Vocab can pool sound-alike spellings. A replacement always needs its own pair.
    let countKey: String
    /// The phrase whose untouched uses speak against the suggestion.
    var subject: String?
    /// Evidence for the same spelling on a later Vocab-capable route.
    var vocabularyEvidence: String?
}

/// What one watched take showed.
struct AdaptiveObservation: Equatable {
    var candidates: [AdaptiveCandidate] = []
    /// Phrases (comparison keys, up to `maxPhraseWords` words) the user left as pasted.
    var kept: Set<String> = []
    /// The user changed something, so the take was read.
    var edited = false
}

/// What one delivered take looked like, kept in memory until the field is read.
struct AdaptiveTake {
    /// Exactly what reached the field (the plain text of a rich paste).
    let pasted: String
    /// The provider's transcript before Smart, Replace and Filler.
    let raw: String
    let mode: TranscriptionMode
    /// Smart translated the take: its words cannot be compared with speech.
    let translated: Bool
    let firedReplacements: [DropReplacement]
    let firedFillers: [String]
    /// The original speech route, even after recovery or Retry. A new term
    /// should help the next live take. Parakeet uses Vocab without a network transport.
    let speechAccount: ProviderAccount?
}

/// The user's current lists, read when the field is read.
struct AdaptiveLists {
    var vocabulary: [String]
    /// Cut everywhere.
    var fillers: [String]
    /// Cut only between pauses.
    var betweenPauses: [String] = []
    var replacements: [DropReplacement]
}

/// Turns the user's edits of one take into candidates. Pure apart from the
/// lexicon; no model, no network.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
enum AdaptiveDictationRules {
    static let maxHeardWords = 5
    static let maxWantedWords = 3
    static let maxPhraseWords = 6

    /// `note` hears why each edit did or did not become a candidate, as fixed
    /// reason names with no words.
    static func observe(
        take: AdaptiveTake, field: String, context: AdaptiveEditDiff.Context? = nil,
        lists: AdaptiveLists, lexicon: AdaptiveLexicon, note: (String) -> Void = { _ in }
    ) -> AdaptiveObservation {
        guard !take.translated else { note("take.translated"); return AdaptiveObservation() }
        guard let diff = AdaptiveEditDiff.diff(pasted: take.pasted, field: field, context: context, forLearning: true) else {
            note("take.rewrite")
            return AdaptiveObservation()
        }
        let removed = diff.hunks.flatMap(\.removed)
        let inserted = diff.hunks.flatMap(\.inserted)
        // A moved word is neither an unwanted word nor evidence of a
        // spelling correction. An incidental match in a rewritten short
        // message cannot justify learning its separate fragments either.
        guard Set(removed.map(\.key)).isDisjoint(with: inserted.map(\.key)),
              !diff.mostlyChanged || diff.hunks.count == 1 else {
            note("take.ambiguous")
            return AdaptiveObservation()
        }
        let anchored = context != nil && !diff.mostlyChanged && removed.count < diff.pastedWordCount
        let pasted = AdaptiveToken.tokenize(take.pasted)
        var result = AdaptiveObservation(edited: !diff.hunks.isEmpty)
        result.kept = keptPhrases(pasted, text: take.pasted, hunks: diff.hunks)
        if diff.hunks.isEmpty { note("take.unchanged") }
        let raw = Raw(take.raw)
        func add(_ candidate: AdaptiveCandidate?) {
            guard let candidate,
                  !result.candidates.contains(where: { $0.suggestion.identity == candidate.suggestion.identity }) else { return }
            result.candidates.append(candidate)
        }
        let addedElsewhere = diff.hunks.contains { $0.removed.isEmpty }
        var fieldOffset = context?.before.count ?? 0
        for hunk in diff.hunks {
            defer { fieldOffset += hunk.inserted.count - hunk.removed.count }
            switch (hunk.removed.isEmpty, hunk.inserted.isEmpty) {
            case (false, false):
                guard hunk.removed.count <= maxHeardWords, hunk.inserted.count <= maxWantedWords else {
                    note("edit.tooLong"); continue
                }
                guard let change = anchored ? uniqueCorrection(hunk) : hunk else {
                    note("edit.ambiguous"); continue
                }
                let single = anchored && hunk.removed.count == 1
                let suffix = single ? nameSuffix(hunk, pasted: pasted, take: take, field: field,
                                                 fieldOffset: fieldOffset, lexicon: lexicon) : nil
                add(substitution(change, take: take, raw: raw, lists: lists, lexicon: lexicon,
                                 anchored: single, nameSuffix: suffix, note: note))
            // A short take changed as a whole tells nothing about single words.
            case (false, true) where !diff.mostlyChanged:
                // Do not mine isolated words from a removed paragraph, or
                // from a sentence that was also expanded somewhere else.
                guard hunk.removed.count <= maxPhraseWords, !addedElsewhere else {
                    note("del.ambiguous"); continue
                }
                deletions(hunk, take: take, pasted: pasted, raw: raw, lists: lists, note: note).forEach(add)
            case (true, false) where !diff.mostlyChanged:
                guard hunk.inserted.count <= maxWantedWords else { note("typed.long"); continue }
                add(insertion(hunk.inserted, take: take, note: note))
            default:
                note("take.mostlyChanged")
            }
        }
        // A filler typed back right before or after the take.
        for edge in [diff.wordBefore, diff.wordAfter].compactMap({ $0 }) {
            add(insertion([edge], take: take, note: { _ in }))
        }
        // The same take cannot both fix a word and speak for leaving it.
        result.kept.subtract(result.candidates.compactMap(\.subject))
        return result
    }

    // MARK: - Substitution: a word was heard wrong

    private enum NameSuffix {
        /// The alignment left the unchanged initialism outside the edit.
        case separate(String)
        /// Splitting the word put the entire name on both sides of the edit.
        case joined
    }

    /// An unchanged initialism can be the second half of a corrected name.
    /// Keep it only at the aligned position, with no sentence break, and
    /// require the recognizer to have produced it with the name.
    private static func nameSuffix(
        _ change: AdaptiveHunk, pasted: [AdaptiveToken], take: AdaptiveTake, field: String,
        fieldOffset: Int, lexicon: AdaptiveLexicon
    ) -> NameSuffix? {
        let index = change.pastedIndex
        let heard = pasted[index], wanted = change.inserted[0]
        let suffix: AdaptiveToken, stem: String
        switch change.inserted.count {
        case 1 where pasted.indices.contains(index + 1):
            suffix = pasted[index + 1]
            stem = heard.text
        case 2:
            suffix = change.inserted[1]
            guard heard.text.hasSuffix(suffix.text) else { return nil }
            stem = String(heard.text.dropLast(suffix.text.count))
        default: return nil
        }
        guard (2...6).contains(suffix.text.count), suffix.text.allSatisfy(\.isUppercase),
              AdaptiveSound.expandedName(stem, wanted.text),
              !lexicon.isKnownWord(wanted.text.lowercased()) else { return nil }

        func adjacent(in text: String, at index: Int? = nil) -> Bool {
            let ranges = AdaptiveToken.ranges(text), ns = text as NSString
            // Only the raw transcript lacks an alignment to the paste.
            let positions = index.map { $0..<($0 + 1) } ?? ranges.indices
            return positions.contains { position in
                guard ranges.indices.contains(position), ranges.indices.contains(position + 1),
                      ns.substring(with: ranges[position + 1]) == suffix.text,
                      index != nil || AdaptiveToken.key(ns.substring(with: ranges[position])) == heard.key else { return false }
                let start = NSMaxRange(ranges[position])
                let gap = ns.substring(with: NSRange(location: start, length: ranges[position + 1].location - start))
                return gap.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains)
            }
        }
        guard adjacent(in: field, at: index + fieldOffset) else { return nil }
        if change.inserted.count == 2 {
            guard take.raw == take.pasted || AdaptiveToken.tokenize(take.raw).contains(where: {
                $0.key == heard.key && $0.text.hasSuffix(suffix.text)
            }) else { return nil }
            return .joined
        }
        guard adjacent(in: take.pasted, at: index),
              take.raw == take.pasted || adjacent(in: take.raw) else { return nil }
        return .separate(suffix.text)
    }

    private static func substitution(
        _ hunk: AdaptiveHunk, take: AdaptiveTake, raw: Raw, lists: AdaptiveLists,
        lexicon: AdaptiveLexicon, anchored: Bool, nameSuffix: NameSuffix?, note: (String) -> Void
    ) -> AdaptiveCandidate? {
        var heard = phrase(hunk.removed), wanted = phrase(hunk.inserted)
        var inRaw = raw.contains(hunk.removed.map(\.key))
        // Undoing our own change is judged on the whole words first: a rule
        // or Vocab term may be a whole hyphenated word.
        if let undo = undo(heard, wanted, take: take, lists: lists, lexicon: lexicon) { note("sub.undo"); return undo }
        // One part of a hyphenated word fixed ("клод-модели" -> "Claude-модели").
        if let (part, fixed) = changedHyphenPart(heard, wanted) {
            heard = part
            wanted = fixed
            inRaw = inRaw || raw.parts.contains(AdaptiveToken.key(part))
            if let undo = undo(heard, wanted, take: take, lists: lists, lexicon: lexicon) { note("sub.undo"); return undo }
        }
        var heardKey = AdaptiveToken.key(heard), wantedKey = AdaptiveToken.key(wanted)
        guard heardKey != wantedKey else { note("sub.sameWord"); return nil }
        // "15" -> "16", "2.3.4" -> "2.3.5": other facts, not other hearing.
        let digits = heard.filter(\.isNumber)
        guard digits.isEmpty || digits == wanted.filter(\.isNumber),
              wanted.contains(where: \.isLetter) else { note("sub.number"); return nil }
        guard !isInflection(heardKey, wantedKey) else { note("sub.inflection"); return nil }
        let soundsAlike = AdaptiveSound.alike(heard, wanted)
        let heardWords = AdaptiveToken.tokenize(heard)
        let heardIsOrdinary = heardWords.allSatisfy { lexicon.isKnownWord($0.text) }
        let spelled = AdaptiveSound.spelledLetters(heard, wanted)
        let otherScript = AdaptiveSound.script(of: heard) == .other && AdaptiveSound.script(of: wanted) != .other
        // Judge the changed word on its own. The shared suffix must not
        // inflate phonetic similarity or weaken the bar for ordinary words.
        if case .separate(let nameSuffix) = nameSuffix {
            heard += " " + nameSuffix
            wanted += " " + nameSuffix
            heardKey = AdaptiveToken.key(heard)
            wantedKey = AdaptiveToken.key(wanted)
            if let undo = undo(heard, wanted, take: take, lists: lists, lexicon: lexicon) { note("sub.undo"); return undo }
        }
        let wantedWords = AdaptiveToken.tokenize(wanted)
        let distinctiveCase = wantedWords.contains { $0.text.dropFirst().contains(where: \.isUppercase) }
        // A recognizer can repeatedly miss a technical name by more than
        // phonetic matching permits. Require an anchored single source word
        // and independent evidence of a term. Never pool these by target.
        let inVocab = lists.vocabulary.contains { AdaptiveToken.key($0) == wantedKey }
        let latinName = otherScript && wantedWords.allSatisfy { AdaptiveSound.script(of: $0.text) == .latin }
        guard soundsAlike || (anchored && inRaw && (latinName || distinctiveCase || inVocab)) else {
            note("sub.notSoundAlike")
            return nil
        }
        let wantedIsOrdinary = wantedWords.allSatisfy { lexicon.isKnownWord($0.text.lowercased()) }
        let addedCapital = wanted.first?.isUppercase == true && heard.first?.isUppercase != true
        // An ordinary word turned into a non-word without a new capital: the
        // user's own typo ("Проверь" -> "Порверь").
        if heardIsOrdinary, !wantedIsOrdinary, !otherScript, !addedCapital, nameSuffix == nil {
            note("sub.ownTypo"); return nil
        }
        // Two ordinary words that differ at the front only: another prefix is
        // another meaning ("включи" -> "выключи").
        if heardIsOrdinary, wantedIsOrdinary, !otherScript, differsInPrefixOnly(heardKey, wantedKey) {
            note("sub.prefix"); return nil
        }

        let replacement = replace(heard: heard, wanted: wanted, words: heardWords, ordinary: heardIsOrdinary && !spelled,
                                  otherScript: otherScript, lists: lists)
        // Smart can make its own mistakes; Vocab only helps with what the
        // provider wrote.
        guard inRaw else { note("sub.notInRaw"); return replacement }
        let isTerm = otherScript || !wantedIsOrdinary || distinctiveCase || addedCapital
            || wanted.contains(where: \.isNumber) || AdaptiveSound.script(of: wanted) == .mixed
        guard isTerm else { note("sub.notTerm"); return replacement }
        guard !inVocab else { note("sub.inVocab"); return replacement }
        // Sound-alike readings of the first word support the same complete
        // Vocab term. Replace still needs its own exact pair in replace().
        let vocabKey = soundsAlike ? "fix|" + wantedKey : "term|\(heardKey)|\(wantedKey)"
        var fallback = replacement
        fallback?.vocabularyEvidence = vocabKey
        guard let account = take.speechAccount else { note("sub.noVocabRoute"); return fallback }
        let transport = VocabularyTransport.realtime(for: account)
        // Parakeet's final pass needs at least three non-space characters.
        let local = account == .thisMac
        guard local ? wanted.filter({ !$0.isWhitespace }).count >= 3 : transport != .none else {
            note("sub.noVocabRoute")
            return fallback
        }
        let usage: VocabularyBudget.Usage
        switch VocabularyCache.validate(wanted, against: lists.vocabulary) {
        case .added:
            if local || VocabularyBudget.accepts(wanted, appendedTo: lists.vocabulary, on: transport) {
                return AdaptiveCandidate(suggestion: .vocabAdd(term: wanted), bar: .vocab, countKey: vocabKey)
            }
            guard let budget = VocabularyBudget.usage(lists.vocabulary, on: transport) else { return replacement }
            usage = budget
        case .rejected(.tooMany):
            usage = .init(used: lists.vocabulary.count, limit: VocabularyCache.maxTermCount, unit: .terms)
        case .rejected:
            note("sub.invalidTerm")
            return replacement
        }
        if let fallback { return fallback }
        return AdaptiveCandidate(suggestion: .vocabFull(term: wanted, usage: usage), bar: .vocab, countKey: vocabKey)
    }

    private static func replace(
        heard: String, wanted: String, words: [AdaptiveToken], ordinary: Bool, otherScript: Bool, lists: AdaptiveLists
    ) -> AdaptiveCandidate? {
        let rule = DropReplacement(heard: heard, wanted: wanted)
        guard !words.isEmpty, DropReplacementStore.validate(rule, against: lists.replacements) == .added else { return nil }
        let heardKey = AdaptiveToken.key(heard), wantedKey = AdaptiveToken.key(wanted)
        let bar: AdaptiveBar
        if ordinary {
            bar = otherScript ? .replaceForeignName : .replaceOrdinary
        } else {
            let known = lists.replacements.contains { AdaptiveToken.key($0.wanted) == wantedKey }
            bar = known ? .replaceKnownForm : .replaceNonWord
        }
        return AdaptiveCandidate(suggestion: .replaceAdd(rule), bar: bar,
                                 countKey: "swap|\(heardKey)|\(wantedKey)", subject: heardKey)
    }

    /// The user undoes one of our replacements, or a Vocab term made the
    /// provider write it where it was not said.
    private static func undo(
        _ wrong: String, _ right: String, take: AdaptiveTake, lists: AdaptiveLists, lexicon: AdaptiveLexicon
    ) -> AdaptiveCandidate? {
        let wrongKey = AdaptiveToken.key(wrong), rightKey = AdaptiveToken.key(right)
        guard wrongKey != rightKey, !isInflection(wrongKey, rightKey) else { return nil }
        // A fired rule put this word there, so any other word undoes it.
        if let rule = take.firedReplacements.first(where: { AdaptiveToken.key($0.wanted) == wrongKey }) {
            return AdaptiveCandidate(suggestion: .replaceRemove(rule), bar: .undo, countKey: "undo|" + AdaptiveToken.key(rule.heard))
        }
        // Only an ordinary word was "said instead"; a non-word is a typo made
        // in the term.
        guard AdaptiveSound.alike(wrong, right),
              AdaptiveToken.tokenize(right).allSatisfy({ lexicon.isKnownWord($0.text.lowercased()) }),
              let term = lists.vocabulary.first(where: { AdaptiveToken.key($0) == wrongKey }) else { return nil }
        return AdaptiveCandidate(suggestion: .vocabRemove(term: term), bar: .undo, countKey: "unvocab|" + wrongKey)
    }

    // MARK: - Deletion: words the user keeps deleting

    private static func deletions(
        _ hunk: AdaptiveHunk, take: AdaptiveTake, pasted: [AdaptiveToken], raw: Raw, lists: AdaptiveLists,
        note: (String) -> Void
    ) -> [AdaptiveCandidate] {
        let run = hunk.pastedIndex..<(hunk.pastedIndex + hunk.removed.count)
        let text = take.pasted as NSString, ranges = AdaptiveToken.ranges(take.pasted)
        func edges(_ words: Range<Int>) -> (AdaptiveFillerFilter.Edge, AdaptiveFillerFilter.Edge) {
            AdaptiveFillerFilter.edges(of: words, ranges: ranges, in: text)
        }
        func refusal(_ words: Range<Int>, maxWords: Int) -> String? {
            let keys = pasted[words].map(\.key), term = phrase(Array(pasted[words])), key = AdaptiveToken.key(term)
            // Widening an existing pause-only rule reuses its slot.
            if lists.fillers.count + lists.betweenPauses.count >= FillerTermsStore.maxTermCount,
               !lists.betweenPauses.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
                return "del.full"
            }
            let count = keys.count
            let repeated = (words.lowerBound >= count && pasted[(words.lowerBound - count)..<words.lowerBound].map(\.key) == keys)
                || (words.upperBound + count <= pasted.count && pasted[words.upperBound..<(words.upperBound + count)].map(\.key) == keys)
            return repeated ? "del.repeated"
                : count > maxWords || term.count > FillerTermsStore.maxTermLength ? "del.tooLong"
                : term.contains(where: \.isNumber) ? "del.hasNumber"
                : !raw.contains(keys) ? "del.notInRaw"
                : lists.vocabulary.contains(where: { AdaptiveToken.key($0) == key }) ? "del.inVocab"
                : lists.fillers.contains(where: { AdaptiveToken.key($0) == key }) ? "del.alreadyFiller"
                : take.firedReplacements.contains(where: { AdaptiveToken.key($0.wanted) == key }) ? "del.ourReplacement"
                : nil
        }
        // A closing sentence the provider made up goes as a whole.
        if run.upperBound == pasted.count, run.count >= 2, run.lowerBound > 0, edges(run).0 == .sentence,
           refusal(run, maxWords: maxPhraseWords) == nil {
            let term = phrase(hunk.removed).lowercased(), key = AdaptiveToken.key(term)
            return [AdaptiveCandidate(suggestion: .fillerAdd(term: term, setOff: false), bar: .fillerTail,
                                      countKey: "cut|" + key, subject: key)]
        }
        // "Ну, короче, слушай," is three fillers, not one phrase.
        var parts: [Range<Int>] = [], start = run.lowerBound
        for word in run where word + 1 == run.upperBound || edges(word..<(word + 1)).1 != .none {
            parts.append(start..<(word + 1))
            start = word + 1
        }
        return parts.compactMap { part in
            if let refusal = refusal(part, maxWords: 2) { note(refusal); return nil }
            let term = phrase(Array(pasted[part])).lowercased(), key = AdaptiveToken.key(term)
            let (left, right) = edges(part)
            let setOff = AdaptiveFillerFilter.isSetOff(left, right)
            // Already cut between pauses; deleted inside a sentence too, it can go everywhere.
            if setOff, lists.betweenPauses.contains(where: { AdaptiveToken.key($0) == key }) { note("del.alreadyFiller"); return nil }
            return AdaptiveCandidate(suggestion: .fillerAdd(term: term, setOff: setOff), bar: .filler,
                                     countKey: "cut|" + key, subject: (setOff ? setOffMark : "") + key)
        }
    }

    /// Marks a kept phrase that stood between pauses: "смотри" as a verb does
    /// not speak for keeping ", смотри,".
    static let setOffMark = "|"

    // MARK: - Insertion: a cut filler typed back

    private static func insertion(
        _ inserted: [AdaptiveToken], take: AdaptiveTake, note: (String) -> Void
    ) -> AdaptiveCandidate? {
        let key = AdaptiveToken.key(phrase(inserted))
        guard let term = take.firedFillers.first(where: { AdaptiveToken.key($0) == key }) else {
            note("ins.notACutFiller")
            return nil
        }
        return AdaptiveCandidate(suggestion: .fillerRemove(term: term), bar: .undo, countKey: "uncut|" + key)
    }

    // MARK: - Helpers

    /// A deletion next to a correction can share its span. Keep the
    /// uniquely closest sound-alike, without guessing what the rest meant
    /// or turning the remainder into a Filler suggestion.
    private static func uniqueCorrection(_ change: AdaptiveHunk) -> AdaptiveHunk? {
        let words = change.removed
        guard words.count > 1 else { return change }
        let wanted = phrase(change.inserted)
        var best: Range<Int>?
        var distance = Double.infinity
        for start in words.indices {
            for end in (start + 1)...words.count {
                let heard = phrase(Array(words[start..<end]))
                guard AdaptiveSound.alike(heard, wanted) else { continue }
                let score = AdaptiveSound.closeness(heard, wanted)
                if score < distance {
                    distance = score
                    best = start..<end
                } else if score == distance {
                    best = nil
                }
            }
        }
        if distance.isInfinite { return change }
        guard let best else { return nil }
        return AdaptiveHunk(removed: Array(words[best]), inserted: change.inserted,
                            pastedIndex: change.pastedIndex + best.lowerBound)
    }

    static func phrase(_ tokens: [AdaptiveToken]) -> String { tokens.map(\.text).joined(separator: " ") }

    /// The provider's words, whole and by hyphenated part.
    private struct Raw {
        let keys: [String]
        let parts: Set<String>

        init(_ text: String) {
            let tokens = AdaptiveToken.tokenize(text)
            keys = tokens.map(\.key)
            parts = Set(tokens.flatMap { hyphenParts($0.text).map(AdaptiveToken.key) })
        }

        func contains(_ phrase: [String]) -> Bool {
            guard !phrase.isEmpty, keys.count >= phrase.count else { return false }
            return (0...(keys.count - phrase.count)).contains { Array(keys[$0..<($0 + phrase.count)]) == phrase }
        }
    }

    /// Every phrase of the paste that no edit touched.
    private static func keptPhrases(_ pasted: [AdaptiveToken], text: String, hunks: [AdaptiveHunk]) -> Set<String> {
        let removed = Set(hunks.flatMap { $0.removed.isEmpty ? [] : Array($0.pastedIndex..<($0.pastedIndex + $0.removed.count)) })
        let ns = text as NSString, ranges = AdaptiveToken.ranges(text)
        var result: Set<String> = []
        for start in pasted.indices {
            for length in 1...maxPhraseWords {
                let end = start + length
                guard end <= pasted.count, !removed.contains(end - 1) else { break }
                let key = AdaptiveToken.key(phrase(Array(pasted[start..<end])))
                result.insert(key)
                guard length <= 2 else { continue }
                let (left, right) = AdaptiveFillerFilter.edges(of: start..<end, ranges: ranges, in: ns)
                if AdaptiveFillerFilter.isSetOff(left, right) { result.insert(setOffMark + key) }
            }
        }
        return result
    }

    private nonisolated static func hyphenParts(_ word: String) -> [String] {
        word.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    }

    /// The one differing part of two single hyphenated words with the same
    /// number of parts; nil otherwise.
    static func changedHyphenPart(_ wrong: String, _ right: String) -> (String, String)? {
        guard !wrong.contains(" "), !right.contains(" ") else { return nil }
        let a = hyphenParts(wrong), b = hyphenParts(right)
        guard a.count > 1, a.count == b.count else { return nil }
        let differing = a.indices.filter { AdaptiveToken.key(a[$0]) != AdaptiveToken.key(b[$0]) }
        guard differing.count == 1, let index = differing.first, !a[index].isEmpty, !b[index].isEmpty else { return nil }
        return (a[index], b[index])
    }

    static func differsInPrefixOnly(_ a: String, _ b: String) -> Bool {
        let common = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        return common >= 4 && max(a.count, b.count) - common <= 3
    }

    /// Same stem, different ending ("Сева" / "Севой", "report" / "reports"):
    /// a grammar fix, not a recognition error.
    static func isInflection(_ a: String, _ b: String) -> Bool {
        guard !a.contains(" "), !b.contains(" ") else { return false }
        let common = zip(a, b).prefix { $0 == $1 }.count
        let shorter = min(a.count, b.count)
        return common >= 3 && common >= shorter - 3 && max(a.count, b.count) - common <= 4
    }
}
