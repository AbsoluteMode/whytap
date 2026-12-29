import Foundation

/// Spelling only. Keep the frequency table used for choosing a keyboard unchanged.
/// The compiler in tools/layout-switcher/build_forms.py shares identical suffixes.
/// WHY: docs/decisions/2026-12-26-switch-writing.md
struct SpellingWordForms: Sendable {
    // Each node is a run of sorted edges. Bits 0...4 encode а...я (ё as е)
    // or a...z, bits 5...6 mark a protected or suggestible spelling, bit 7 ends
    // the run. The high 24 bits point to a previously emitted node, or zero.
    private let edges: [UInt32]
    private let root: UInt32
    private let first: UInt32
    private let alphabet: UInt32
    var count: Int { Int(edges[2]) }

    init?(_ data: Data, script: LayoutScript = .native) {
        first = script == .latin ? 0x61 : 0x430
        alphabet = script == .latin ? 26 : 32
        guard data.count >= 16, data.count.isMultiple(of: 4), data.count <= 1 << 26,
              data.starts(with: (script == .latin ? "WEF1" : "WRF1").utf8) else { return nil }
        let words: [UInt32] = data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).map {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))
            }
        }
        // Validate every offset and bound the search to 32 edges per node.
        var start = 3
        for i in 3..<words.count {
            let edge = words[i], child = Int(edge >> 8)
            guard edge & 31 < alphabet, (i == start || (words[i - 1] & 31) < (edge & 31)), edge & 0x60 != 0x60,
                  child == 0 || (child >= 3 && child < start && (child == 3 || words[child - 1] & 0x80 != 0))
            else { return nil }
            if edge & 0x80 != 0 {
                if i == words.count - 1, start != Int(words[1]) { return nil }
                start = i + 1
            }
        }
        guard start == words.count, words[2] > 0 else { return nil }
        edges = words
        root = words[1] << 8
    }

    private func label(_ scalar: Unicode.Scalar) -> UInt32 {
        scalar == "ё" && first == 0x430 ? 5 : scalar.value &- first
    }

    private func next(_ node: UInt32, _ label: UInt32) -> UInt32 {
        var i = Int(node >> 8)
        guard i != 0 else { return 0 }
        while true {
            let edge = edges[i]
            if edge & 31 == label { return edge }
            if edge & 31 > label || edge & 0x80 != 0 { return 0 }
            i += 1
        }
    }

    private func lookup(_ word: String) -> UInt32 {
        var node = root
        for scalar in word.unicodeScalars {
            node = next(node, label(scalar))
            if node == 0 { break }
        }
        return node
    }

    func contains(_ word: String) -> Bool { lookup(word) & 0x60 != 0 }
    func canSuggest(_ word: String) -> Bool { lookup(word) & 0x40 != 0 }

    // Quarter-key offsets account for stagger. A near key is only one
    // piece of evidence, never a reason to change a recognized word.
    private static let positions: [Character: (x: Int, y: Int)] = {
        var result: [Character: (Int, Int)] = [:]
        for rows in [["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбю"], ["qwertyuiop", "asdfghjkl", "zxcvbnm"]] {
            for (y, row) in rows.enumerated() {
                for (x, letter) in row.enumerated() { result[letter] = (4 * x + [0, 1, 3][y], y) }
            }
        }
        return result
    }()

    static func adjacent(_ x: Character, _ y: Character) -> Bool {
        guard let a = positions[x], let b = positions[y] else { return false }
        return abs(a.x - b.x) <= 4 && abs(a.y - b.y) <= 1
    }

    enum Change { case swap, extra, missing, substitute }

    /// The ordinary search avoids changing the initial or the inflection.
    /// Those readings can still make an interior repair ambiguous. Visit
    /// only complete words reached by adding one letter at either end.
    func completions(of word: String, visit: (String, Bool) -> Void) {
        let labels = word.unicodeScalars.map(label)
        guard labels.allSatisfy({ $0 < alphabet }) else { return }
        for initial in [true, false] {
            let node = initial ? root : lookup(word)
            var i = Int(node >> 8)
            guard i != 0 else { continue }
            while true {
                let edge = edges[i]
                var result = edge
                if initial {
                    for label in labels {
                        result = next(result, label)
                        if result == 0 { break }
                    }
                }
                if result & 0x40 != 0 {
                    let letter = String(Unicode.Scalar(first + (edge & 31))!)
                    visit(initial ? letter + word : word + letter, initial)
                }
                if edge & 0x80 != 0 { break }
                i += 1
            }
        }
    }

    /// Follow the typed prefix once. Try one change and require the exact
    /// remaining suffix. Only allocate strings for complete dictionary hits.
    func candidates(for word: String, includeProtected: Bool = false, includeLastKey: Bool = false,
                    visit: (String, Change, Int) -> Void) {
        let letters = Array(word.unicodeScalars)
        let labels = letters.map(label)
        guard (3...16).contains(labels.count), labels.allSatisfy({ $0 < alphabet }) else { return }
        let n = letters.count
        func finishes(_ edge: UInt32, from index: Int) -> Bool {
            var node = edge
            for j in index..<n {
                node = next(node, labels[j])
                if node == 0 { return false }
            }
            return node & (includeProtected ? 0x60 : 0x40) != 0
        }
        var prefix = root
        for i in letters.indices {
            if i + 1 < n, labels[i] != labels[i + 1],
               finishes(next(next(prefix, labels[i + 1]), labels[i]), from: i + 2) {
                var fixed = letters
                fixed.swapAt(i, i + 1)
                visit(String(String.UnicodeScalarView(fixed)), .swap, i)
            }
            if i > 0, (i + 1 == n || labels[i] != labels[i + 1]), finishes(prefix, from: i + 1) {
                var fixed = letters
                fixed.remove(at: i)
                visit(String(String.UnicodeScalarView(fixed)), .extra, i)
            }
            var j = Int(prefix >> 8)
            if j == 0 { break }
            prefix = 0
            while true {
                let edge = edges[j], label = edge & 31
                if label == labels[i] {
                    prefix = edge
                } else if (includeLastKey || i + 1 < n), finishes(edge, from: i + 1) {
                    var fixed = letters
                    fixed[i] = Unicode.Scalar(first + label)!
                    visit(String(String.UnicodeScalarView(fixed)), .substitute, i)
                }
                if i > 0, label != labels[i - 1], finishes(edge, from: i) {
                    var fixed = letters
                    fixed.insert(Unicode.Scalar(first + label)!, at: i)
                    visit(String(String.UnicodeScalarView(fixed)), .missing, i)
                }
                if edge & 0x80 != 0 { break }
                j += 1
            }
            if prefix == 0 { break }
        }
    }
}

extension SpellingWordForms {
    /// A single slip always costs less than two. The normal search requires
    /// both slips to be plausible on the keyboard. The wider one only checks
    /// whether another reading makes the proposed correction ambiguous.
    private enum Cost {
        static let swapOrRepeat = 8
        static let neighbour = 9
        static let extraNearKey = 10
        static let missing = 11
        // A distant key and even the cheapest other slip cost at least
        // 23. They can veto an automatic repair, never produce one.
        static let distant = 15
        static let limit = 2 * missing
    }

    struct Match {
        let word: String
        let cost: Int

        var isSingle: Bool { cost <= Cost.distant }
        var isSwapOrRepeat: Bool { cost == Cost.swapOrRepeat }
        var isNeighbour: Bool { cost == Cost.neighbour }
        var isDistant: Bool { cost == Cost.distant }
        var isDistantPair: Bool { cost > Cost.limit }
        var isTwoSwapsOrRepeats: Bool { cost == 2 * Cost.swapOrRepeat }
    }

    private static let neighbours: [Character: UInt32] = {
        var masks = [Character: UInt32]()
        for letter in positions.keys {
            for other in positions.keys where other.isASCII == letter.isASCII && other != letter && adjacent(letter, other) {
                // The two dictionaries use the same consecutive labels as label(_:).
                let zero: Unicode.Scalar = other.isASCII ? "a" : "а"
                masks[letter, default: 0] |= 1 << (other.unicodeScalars.first!.value - zero.value)
            }
        }
        return masks
    }()

    /// Follow each exact prefix once. After the last affordable edit only
    /// an exact suffix can finish the word. Never promote a partial search
    /// to a confident decision on a dense or unexpected dictionary.
    func nearby(_ word: String, includingDistantPairs: Bool = false) -> [Match] {
        let limit = includingDistantPairs ? 2 * Cost.distant : Cost.limit
        let input = word.unicodeScalars.map(label)
        let n = input.count
        guard (6...18).contains(n), input.allSatisfy({ $0 < alphabet }) else { return [] }
        let neighbours = word.map { Self.neighbours[$0] ?? 0 }
        var extra = [Int]()
        for i in input.indices {
            let repeated = i > 0 && input[i] == input[i - 1]
            let near = (i > 0 && neighbours[i] & (1 << input[i - 1]) != 0)
                || (i + 1 < n && neighbours[i] & (1 << input[i + 1]) != 0)
            extra.append(repeated ? Cost.swapOrRepeat : near ? Cost.extraNearKey : Cost.distant)
        }

        var path = [UInt32](repeating: 0, count: n + 2)
        var found = [String: Int]()
        // Bound both traversal and the amount of downstream n-gram scoring.
        // Dense neighbourhoods are a poor reason for an automatic change.
        let matchLimit = 64
        var remaining = 16_384
        func walk(_ edge: UInt32, _ start: Int, _ depth: Int, _ cost: Int) {
            if edge == 0 || cost > limit || remaining < 0 { return }
            var node = edge, count = depth
            for i in start...n {
                // Keep protected spellings as competing readings. Only the
                // caller's canSuggest check can admit a replacement.
                if i == n && node & 0x60 != 0 {
                    let scalars = path.prefix(count).map { Unicode.Scalar(first + $0)! }
                    let candidate = String(String.UnicodeScalarView(scalars))
                    found[candidate] = min(cost, found[candidate] ?? Int.max)
                    if found.count > matchLimit { remaining = -1; return }
                }
                // Every single edit costs at most 15 and any two cost
                // at least 16. Never recurse for a third change.
                if cost < Cost.distant || (cost == Cost.distant && includingDistantPairs) {
                    if i < n {
                        walk(node, i + 1, count, cost + extra[i])
                    }
                    if i + 1 < n && input[i] != input[i + 1] {
                        let swapped = next(next(node, input[i + 1]), input[i])
                        path[count] = input[i + 1]
                        path[count + 1] = input[i]
                        walk(swapped, i + 2, count + 2, cost + Cost.swapOrRepeat)
                    }
                    var j = Int(node >> 8)
                    while j != 0 {
                        let branch = edges[j], key = branch & 31
                        remaining -= 1
                        if remaining < 0 { return }
                        // Equal keys can be followed for free. A missing
                        // repeated letter is tried after that matching key.
                        if i == n || key != input[i] {
                            path[count] = key
                            let missing = count > 0 && path[count - 1] == key ? Cost.swapOrRepeat : Cost.missing
                            walk(branch, i, count + 1, cost + missing)
                            if i < n {
                                let adjacent = neighbours[i] & (1 << key) != 0
                                walk(branch, i + 1, count + 1, cost + (adjacent ? Cost.neighbour : Cost.distant))
                            }
                        }
                        if branch & 0x80 != 0 { break }
                        j += 1
                    }
                }
                if i == n { return }
                node = next(node, input[i])
                if node == 0 { return }
                path[count] = input[i]
                count += 1
            }
        }
        walk(root, 0, 0, 0)
        return remaining < 0 ? [] : found.map { Match(word: $0.key, cost: $0.value) }
    }
}
