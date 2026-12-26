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
