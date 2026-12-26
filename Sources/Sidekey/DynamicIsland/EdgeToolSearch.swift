import Foundation

/// Edge reads the same catalog as the Notch, including unpinned tools. Only
/// the lookup changes. The field editor keeps the text and caret as typed.
enum EdgeToolSearch {
    struct Results: Equatable {
        let tools: [HoverTool]
        let shotQuery: String
    }

    private static let catalog = HoverTool.allCases.map(Entry.init)

    static func results(for query: String) -> Results? {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).compactMap(Term.init)
        guard !terms.isEmpty else { return nil }

        // "ввода" and "вывода" differ by a single letter. Only suggest
        // typos when no tool explains the whole query in either layout.
        let literal = search(terms, allowTypos: false)
        return literal.tools.isEmpty ? search(terms, allowTypos: true) : literal
    }

    private static func search(_ terms: [Term], allowTypos: Bool) -> Results {
        var matches: [(tool: HoverTool, rank: Int)] = []
        var shotQuery = ""
        for entry in catalog {
            var rank = 0
            var words: [String] = []
            for term in terms {
                guard let hit = entry.bestMatch(term, allowTypos: allowTypos) else { break }
                rank = max(rank, hit.rank)
                words.append(hit.text)
            }
            guard words.count == terms.count else { continue }
            if entry.tool == .screenshot { shotQuery = words.joined(separator: " ") }
            matches.append((entry.tool, rank))
        }
        // Stable ties keep the catalog's order, including shared aliases.
        return Results(tools: matches.sorted { $0.rank < $1.rank }.map(\.tool), shotQuery: shotQuery)
    }

    // Map before folding diacritics (й and и are different keys) and
    // splitting punctuation (e.g. the comma in ",eath" is the б in буфер).
    private static let latin = "qwertyuiop[]asdfghjkl;'zxcvbnm,."
    private static let cyrillic = "йцукенгшщзхъфывапролджэячсмитьбю"
    private static let toRussian = Dictionary(uniqueKeysWithValues:
        zip(latin + "`\\{}:\"<>", cyrillic + "ёёхъжэбю"))
    private static let toEnglish = Dictionary(uniqueKeysWithValues: zip(cyrillic, latin).filter { $1.isLetter })

    /// Read each word independently, even if the layout changed inside it.
    private struct Term {
        let variants: [[String]]

        init?(_ word: Substring) {
            let original = IslandHoverToolSearch.tokens(String(word))
            guard !original.isEmpty else { return nil }
            var readings = [original]
            for table in [toEnglish, toRussian] {
                let mapped = String(word.map { table[$0] ?? $0 })
                guard mapped != word else { continue }
                let tokens = IslandHoverToolSearch.tokens(mapped)
                if !tokens.isEmpty && !readings.contains(tokens) { readings.append(tokens) }
            }
            variants = readings
        }
    }

    private struct Entry {
        let tool: HoverTool
        let title: [String]
        let aliases: [String]
        let details: [String]

        init(_ tool: HoverTool) {
            self.tool = tool
            let info = HoverToolRegistry.info(for: tool)
            title = IslandHoverToolSearch.tokens(info.title)
            aliases = IslandHoverToolSearch.tokens(IslandHoverToolSearch.searchAliases(for: tool))
            details = IslandHoverToolSearch.tokens(info.description)
        }

        func bestMatch(_ word: Term, allowTypos: Bool) -> (rank: Int, text: String)? {
            var best: (rank: Int, text: String)?
            for (index, terms) in word.variants.enumerated() {
                var worst = 0
                var matched: [String] = []
                for term in terms {
                    guard let hit = match(term, allowTypos: allowTypos) else { break }
                    worst = max(worst, hit.rank)
                    matched.append(hit.text)
                }
                guard matched.count == terms.count else { continue }
                // Prefer the typed spelling for equally good matches.
                let rank = worst * 2 + (index == 0 ? 0 : 1)
                if let best, best.rank <= rank { continue }
                best = (rank, matched.joined(separator: " "))
            }
            return best
        }

        private func match(_ term: String, allowTypos: Bool) -> (rank: Int, text: String)? {
            if title.contains(term) { return (0, term) }
            if title.contains(where: { $0.hasPrefix(term) }) { return (1, term) }
            if aliases.contains(term) { return (2, term) }
            if title.contains(where: { $0.contains(term) }) { return (3, term) }
            if aliases.contains(where: { $0.hasPrefix(term) }) { return (4, term) }
            if aliases.contains(where: { $0.contains(term) }) { return (5, term) }
            if details.contains(where: { $0.contains(term) }) { return (6, term) }

            // Do not guess short prefixes or correct against incidental prose.
            guard allowTypos, term.count >= 4 else { return nil }
            if let word = title.first(where: { oneEdit(term, $0) }) { return (7, word) }
            if let word = aliases.first(where: { oneEdit(term, $0) }) { return (8, word) }
            return nil
        }
    }

    /// One insertion, deletion, replacement or adjacent transposition.
    private static func oneEdit(_ a: String, _ b: String) -> Bool {
        guard abs(a.count - b.count) <= 1 else { return false }
        let common = zip(a, b).prefix(while: ==).count
        let x = a.dropFirst(common), y = b.dropFirst(common)
        if x.count > y.count { return x.dropFirst() == y }
        if y.count > x.count { return y.dropFirst() == x }
        if x.dropFirst() == y.dropFirst() { return true }
        return x.first == y.dropFirst().first && y.first == x.dropFirst().first
            && x.dropFirst(2) == y.dropFirst(2)
    }
}
