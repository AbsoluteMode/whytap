import Foundation

/// The user's own word lists as one take applies them after recognition and
/// Smart: Replace first, then Filler.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
struct DropWords: Equatable, ExpressibleByArrayLiteral {
    var fillers: [String]
    /// Fillers cut only where speech set them off with pauses.
    var betweenPauses: [String] = []
    var replacements: [DropReplacement] = []

    init(fillers: [String], betweenPauses: [String] = [], replacements: [DropReplacement] = []) {
        self.fillers = fillers
        self.betweenPauses = betweenPauses
        self.replacements = replacements
    }

    /// Fillers only.
    init(arrayLiteral elements: String...) { self.init(fillers: elements) }

    static func current(_ defaults: UserDefaults = .standard) -> DropWords {
        let store = FillerTermsStore(defaults: defaults)
        return DropWords(fillers: store.everywhere(), betweenPauses: store.betweenPauses(),
                         replacements: DropReplacementStore(defaults: defaults).replacements())
    }

    /// What the lists changed in one take, so undoing it is recognised.
    struct Fired: Equatable {
        var replacements: [DropReplacement] = []
        var fillers: [String] = []
    }

    func apply(_ text: String, fired: inout Fired) -> String {
        let replaced = DropReplaceFilter.apply(text, rules: replacements)
        for rule in replaced.fired where !fired.replacements.contains(rule) { fired.replacements.append(rule) }
        guard !(fillers.isEmpty && betweenPauses.isEmpty) else { return replaced.text }
        let result = AdaptiveFillerFilter.apply(DropFillerFilter.apply(replaced.text, removing: fillers), removing: betweenPauses)
        guard result != replaced.text else { return result }
        let before = AdaptiveToken.tokenize(replaced.text).map(\.key), after = AdaptiveToken.tokenize(result).map(\.key)
        for term in fillers + betweenPauses where !fired.fillers.contains(term) {
            let phrase = AdaptiveToken.tokenize(term).map(\.key)
            if Self.count(phrase, in: before) > Self.count(phrase, in: after) { fired.fillers.append(term) }
        }
        return result
    }

    private static func count(_ phrase: [String], in words: [String]) -> Int {
        guard !phrase.isEmpty, words.count >= phrase.count else { return 0 }
        return (0...(words.count - phrase.count)).filter { Array(words[$0..<($0 + phrase.count)]) == phrase }.count
    }
}
