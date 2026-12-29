import Foundation

struct Modes: OptionSet {
    let rawValue: Int
    static let layout = Modes(rawValue: 1)
    static let typos = Modes(rawValue: 2)
    static let both: Modes = [.layout, .typos]
}
struct Alternative: Equatable {
    let word: String
    let modes: Modes
    init(_ word: String, _ modes: Modes) {
        self.word = word
        self.modes = modes
    }
}

enum Keyboard {
    static let ru = "йцукенгшщзхъфывапролджэячсмитьбюё"
    static let en = "qwertyuiop[]asdfghjkl;'zxcvbnm,.\\"
    static let alphabet = Set("abcdefghijklmnopqrstuvwxyz")
    static let cyrillic = Set(ru)
    static let mapping = Dictionary(uniqueKeysWithValues: zip(ru + en, en + ru))
    static func flip(_ word: String) -> String {
        String(word.map { mapping[$0] ?? $0 })
    }
}

let vowels = Set("аеёиоуыэюяaeiou")
private let onePart = Set(["а", "я", "и", "к", "в", "с", "о", "у", "ж", "б", "з", "a", "i"])
private let singleSplit = Set(["a", "i", "я", "и", "в", "о", "к", "с", "у", "а"])
private func deletions(_ a: [Character]) -> [String] {
    var items: [String] = []
    for i in a.indices where i == 0 || a[i - 1] != a[i] {
        var cut = a
        cut.remove(at: i)
        items.append(String(cut))
    }
    return items
}

typealias Cost = (weighted: Double, distance: Int)
extension Lexicon {
    // Restricted Damerau distance and keyboard-weighted cost use the same traversal.
    func edit(_ w: String, _ z: String) -> Cost {
        if w == z { return (0, 0) }
        let a = Array(w)
        let b = Array(z)
        let n = b.count + 1
        var v = [Double](repeating: 0, count: 3 * n)
        var c = [Int](repeating: 0, count: 3 * n)
        for j in b.indices {
            v[j + 1] = v[j] + (vowels.contains(b[j]) ? 0.91 : 1.05)
            c[j + 1] = j + 1
        }
        var cur = 0
        var older = n
        var prev = n * 2
        for (i, x) in a.enumerated() {
            (older, prev, cur) = (prev, cur, older)
            let dup = i > 0 && x == a[i - 1]
            v[cur] = v[prev] + (dup ? 0.68 : 1.1)
            c[cur] = i + 1
            let near = neighbors[x]
            for (j, y) in b.enumerated() {
                let sub: Double = x == y ? 0 : (near?.contains(y) == true ? 0.97 : 1.45)
                let insert: Double = vowels.contains(y) ? 0.91 : (y == "'" ? 0.99 : 1.05)
                var value = min(v[prev + j] + sub, v[prev + j + 1] + (dup ? 0.55 : 1.11), v[cur + j] + insert)
                var d = min(c[prev + j] + (x == y ? 0 : 1), c[cur + j] + 1, c[prev + j + 1] + 1)
                if i > 0 && j > 0 && a[i - 1] == y && x == b[j - 1] {
                    value = min(value, v[older + j - 1] + 0.76)
                    d = min(d, c[older + j - 1] + 1)
                }
                v[cur + j + 1] = value
                c[cur + j + 1] = d
            }
        }
        return (v[cur + n - 1], c[cur + n - 1])
    }
    func close(_ w: String, extra: Bool = false) -> Set<String> {
        var out = Set<String>()
        let a = Array(w)
        func take(_ s: String) {
            if extra ? info(s).extra : info(s).ranked { out.insert(s) }
        }
        longer(w, extra: extra, into: &out)
        for s in deletions(a) {
            take(s)
            longer(s, extra: extra, into: &out)
        }
        for i in a.indices.dropFirst() {
            var tmp = a
            tmp.swapAt(i, i - 1)
            take(String(tmp))
        }
        out.remove(w)
        return out
    }
    private func primary(_ w: String) -> [String] {
        let a = Array(w)
        let n = a.count
        if n < 2 || n > 19 { return [] }
        let first = close(w)
        var found = first
        if n >= 5 {
            for i in 1..<n {
                var part = a
                if a[i] == a[i - 1] {
                    part.remove(at: i)
                } else if first.isEmpty {
                    part.swapAt(i, i - 1)
                } else {
                    continue
                }
                found.formUnion(close(String(part)))
            }
            if first.isEmpty {
                for x in deletions(a) { found.formUnion(close(x)) }
            }
        }
        var graded: [(Double, String)] = []
        for x in found where x != w && x.count >= 2 && config.slips[x] == nil {
            let d = edit(w, x).weighted
            if !first.contains(x) && d > 2.33 { continue }
            let score = d + 0.042 * log(Double(info(x).order + 1)) + (w.first == x.first ? 0 : 0.105)
            graded.append((score, x))
        }
        if n >= 6 && !info(w).ranked {
            for i in 2..<(n - 1) {
                let u = String(a[..<i])
                let v = String(a[i...])
                let x = info(u)
                let y = info(v)
                if x.ranked && y.ranked && config.slips[u] == nil && config.slips[v] == nil {
                    graded.append((0.95 + 0.05 * log(Double(x.order * y.order + 1)), u + " " + v))
                }
            }
        }
        var result = graded.sorted(by: <).map(\.1)
        if let slip = config.slips[w] { result = [slip] + result.filter { $0 != slip } }
        return result.prefix(6).filter { config.slips[w] == $0 || edit(w, $0).distance <= 2 }
    }
    func suggest(_ w: String) -> [String] {
        if let v = suggestions[w] { return v }
        let a = Array(w)
        let n = a.count
        var best = primary(w)
        defer {
            if suggestions.count >= 4096 { suggestions.removeAll(keepingCapacity: true) }
            suggestions[w] = best
        }
        if !(3...16).contains(n) || config.slips[w] != nil || info(w).rank() < 50_000 { return best }
        var extended: [(Double, String)] = []
        var seq = Set<String>()
        longer(w, extra: false, insertions: 2, into: &seq)
        for s in seq where config.slips[s] == nil && !best.contains(s) {
            let r = info(s).order
            if n < 5 && (s.first != w.first || s.last != w.last || r > 10000) { continue }
            var score = 0.085 * log(Double(r + 2)) + edit(w, s).weighted
            if w.first != s.first { score += 0.31 }
            if w.last != s.last { score += 0.16 }
            extended.append((score, s))
        }
        if n >= 5 {
            for i in [1, n - 1] {
                let u = String(a[..<i])
                let v = String(a[i...])
                let x = info(u)
                let y = info(v)
                if x.ranked && y.ranked && singleSplit.contains(i == 1 ? u : v) {
                    extended.append((1.02 + 0.05 * log(Double(x.order * y.order + 1)), u + " " + v))
                }
            }
        }
        if !extended.isEmpty {
            let offset = min(best.count, n >= 5 || vowels.isDisjoint(with: a) ? 4 : 5)
            best.insert(contentsOf: extended.sorted(by: <).prefix(2).map(\.1), at: offset)
            best = Array(best.prefix(6))
        }
        return best
    }
    func options(_ w: String, _ modes: Modes) -> [Alternative] {
        let mask = modes.intersection(.both)
        let a = Array(w)
        let n = a.count
        if mask.isEmpty || !(2...22).contains(n) || script(w) == nil || safe(w) { return [] }
        var results = [Alternative]()
        func add(_ v: String, _ flags: Modes) {
            if v != w && !v.isEmpty && flags.isSubset(of: mask) && !results.contains(where: { $0.word == v }) {
                results.append(Alternative(v, flags))
            }
        }
        let layout = Keyboard.flip(w)
        let wr = info(w)
        let mirror = script(layout) != nil && info(layout).rank() <= 70000
        if mirror && !wr.ranked && n >= 3 { add(layout, .layout) }
        if mask.contains(.typos) && !(mask == .typos && mirror && info(layout).rank() < 8000) {
            if let known = config.slips[w] { add(known, .typos) }
            for word in config.contractions[w] ?? [] { add(word, .typos) }
            var candidates = Set(suggest(w))
            if n < 6 { candidates.formUnion(close(w)) }
            if n >= 4 { candidates.formUnion(close(w, extra: true)) }
            var graded: [(Double, String)] = []
            var splits: [(Double, String)] = []
            for z in candidates where z != w && !z.contains(" ") && z.count >= 2 && config.slips[z] == nil {
                let record = info(z)
                let rank = record.rank(250000)
                if n <= 2 && rank > 12000 { continue }
                if config.protected.contains(z) && rank > 30000 { continue }
                if wr.ranked && knownForm(w) && rank > 40000 { continue }
                let (e, dist) = edit(w, z)
                if dist > 2 { continue }
                var score = e + 0.045 * log1p(Double(rank)) - 0.065 * log1p(Double(min(record.freq, 5000)))
                if a.first != z.first { score += 0.14 }
                if a.last != z.last { score += 0.06 }
                if dist == 2 && e > 2.35 { score += 0.5 }
                if rank > 150000 && record.freq == 0 { score += 0.2 }
                graded.append((score, z))
            }
            if n >= 3 && config.slips[w] == nil {
                for i in 1..<n {
                    let u = String(a[..<i])
                    let v = String(a[i...])
                    if (i == 1 && !onePart.contains(u)) || (n - i == 1 && !onePart.contains(v)) { continue }
                    if config.slips[u] != nil || config.slips[v] != nil { continue }
                    let ud = info(u)
                    let vd = info(v)
                    let x = ud.rank(250000)
                    let y = vd.rank(250000)
                    if (x > 210000 && !ud.extra) || (y > 210000 && !vd.extra) { continue }
                    if n < 5 && max(x, y) > 15000 { continue }
                    let text = u + " " + v
                    let score = 1.03 + 0.047 * log1p(Double(x * y)) - 0.09 * log1p(Double(pairs.lookup(text, 1)))
                    splits.append((score, text))
                }
            }
            graded.sort(by: <)
            for (_, v) in graded.prefix(4) { add(v, .typos) }
            for (_, v) in splits.sorted(by: <).prefix(2) { add(v, .typos) }
            for (_, v) in graded.dropFirst(4).prefix(4) { add(v, .typos) }
        }
        if mask == .both && !wr.ranked && !mirror && n >= 4 && script(layout) != nil {
            if results.isEmpty || config.slips[layout] != nil || cluster(w)[1] == 0 {
                for v in suggest(layout).prefix(2) {
                    if (info(v).rank() < 60000 || config.slips[layout] != nil) && edit(layout, v).distance <= 1 {
                        add(v, .both)
                    }
                }
            }
        }
        return Array(results.prefix(8))
    }
}
