import Foundation

struct Query {
    let left: [String]
    let word: String
    let right: [String]
    let choices: [Alternative]
    var rows: [Alternative] { [Alternative(word, [])] + choices }
}

private func flag(_ value: Bool) -> Double { value ? 1 : 0 }
private func logCount(_ n: Int) -> Double { log1p(Double(n)) }

extension Lexicon {
    func cluster(_ w: String) -> [Double] {
        if w.isEmpty { return Array(repeating: 0, count: 7) }
        if let old = clusters[w] { return old }
        let a = Array("^^^" + w + "$")
        let values = (0..<(a.count - 3)).map { grams.lookup(String(a[$0...($0 + 3)])) }
        let n = Double(values.count)
        let record = [
            logCount(info(w).occurrences),
            logCount(values.min()!),
            values.reduce(0) { $0 + logCount($1) } / n,
            Double(values.filter { $0 == 0 }.count) / n,
            Double(values.filter { $0 <= 3 }.count) / n,
            logCount(values.first!),
            logCount(values.last!),
        ]
        if clusters.count >= 8192 { clusters.removeAll(keepingCapacity: true) }
        clusters[w] = record
        return record
    }
    private func association(_ a: String, _ b: String, _ c: String = "") -> [Double] {
        if a.isEmpty || b.isEmpty { return [0, 0, 0, 0] }
        let isRussian = Keyboard.cyrillic.contains(a.first!)
        let table = isRussian ? ruContext : enContext
        func id(_ s: String) -> UInt64 {
            guard let ch = s.first, Keyboard.cyrillic.contains(ch) == isRussian else { return 0 }
            return UInt64(info(s.contains("ё") ? s.replacingOccurrences(of: "ё", with: "е") : s).id)
        }
        let i = id(a)
        let j = id(b)
        let k = id(c)
        let triple = !c.isEmpty
        var bits = 0
        if !triple || (i != 0 && j != 0 && k != 0) {
            let u = (i << 17) | j
            let key = triple ? ((u << 17) | k) : u
            var l = 0
            var r = table.count
            while l < r {
                let m = (l + r) >> 1
                if table[m] >> 13 < key { l = m + 1 } else { r = m }
            }
            if l < table.count && table[l] >> 13 == key { bits = Int(table[l] & 8191) }
        }
        return [
            triple ? 0 : logCount(pairs.lookup(a + " " + b)), Double(bits & 255) / 12,
            Double((bits >> 8) & 15), flag(bits & 4096 != 0),
        ]
    }
    private func facts(_ word: String) -> [Double] {
        let w = info(word)
        return [
            flag(w.ranked), flag(knownForm(word)), logCount(w.rank(260000)),
            flag(config.slips[word] != nil), flag(config.protected.contains(word)),
        ]
    }
    private func channel(_ w: String, _ proposed: String) -> [Double] {
        let a = Array(w)
        let b = Array(proposed)
        let n = a.count
        let m = b.count
        let z = Double(max(1, n, m))
        var head = 0
        var tail = 0
        while head < min(n, m) && a[head] == b[head] { head += 1 }
        while tail < min(n, m) - head && a[n - tail - 1] == b[m - tail - 1] { tail += 1 }
        let x = Array(a[head..<(n - tail)])
        let y = Array(b[head..<(m - tail)])
        let swap = x.count == 2 && y.count == 2 && x[0] == y[1] && x[1] == y[0]
        let sub = x.count == 1 && y.count == 1
        let gap = x.isEmpty && y.count == 1
        let extra = x.count == 1 && y.isEmpty
        var around: [Character] = []
        if head > 0 { around.append(a[head - 1]) }
        if tail > 0 { around.append(a[n - tail]) }
        let v = (x.first ?? y.first) ?? "\0"
        let (e, d) = edit(w, proposed)
        func adjacent(_ u: Character, _ v: Character) -> Bool {
            neighbors[u]?.contains(v) == true
        }
        func repeats(_ row: [Character]) -> Double {
            var total = 0
            for i in row.indices.dropFirst() where row[i - 1] == row[i] { total += 1 }
            return Double(total)
        }
        var out = [
            e, Double(d), flag(d > 1), Double(head) / z, Double(tail) / z, flag(head == 0), flag(tail == 0),
            Double(x.count), Double(y.count), flag(swap), flag(sub), flag(gap), flag(extra),
        ]
        out += [
            flag((gap || extra) && around.contains(v)),
            flag((gap || extra) && around.contains { adjacent(v, $0) }),
            flag(sub && adjacent(y[0], x[0])), flag(sub && vowels.contains(x[0]) && vowels.contains(y[0])),
            flag(gap && (vowels.contains(v) || v == "ь")), flag(gap && v == " "), flag(gap && v == "'"),
            flag(swap && adjacent(x[1], x[0])),
        ]
        out += [
            flag(a.prefix(2) == b.prefix(2)), flag(a.suffix(2) == b.suffix(2)),
            flag(a.first == b.first), flag(a.last == b.last), flag(x.count > 1 && Set(x).count == 1),
            Double(m - n), Double(n), Double(m), repeats(a), repeats(b),
        ]
        return out
    }
    func features(_ q: Query) -> [Float] {
        let w = q.word
        let prev = q.left.dropLast().last ?? ""
        let adj = q.left.last ?? ""
        let next = q.right.first ?? ""
        let later = q.right.dropFirst().first ?? ""
        var before = facts(w) + cluster(w)
        before += [
            Double(q.left.count), Double(q.right.count), flag(adj.isEmpty), flag(next.isEmpty),
            flag(script(w) == .ru), Double(q.choices.count),
            logCount(info(adj).occurrences), logCount(info(next).occurrences),
        ]
        func pair(_ x: String, _ y: String) -> Double { logCount(pairs.lookup(x + " " + y, 1)) }
        let ww = info(w).freq
        let orig = script(adj)
        let after = script(next)
        var table = [Float]()
        table.reserveCapacity(123 * (q.choices.count + 1))
        for choice in q.rows {
            let z = choice.word
            let mode = choice.modes
            let text = mode.contains(.layout) ? Keyboard.flip(w) : w
            let tokens = z.split(separator: " ")
            let u = String(tokens.first!)
            let v = String(tokens.last!)
            let l = script(u)
            var f = before
            f += [
                flag(mode.isEmpty), flag(mode == .layout), flag(mode == .typos), flag(mode == .both),
                flag(l == .ru), flag(tokens.count > 1), flag(config.slips[text] == z), flag(l == orig),
                flag(l == after), flag(q.left.contains(z)), flag(q.right.contains(z)),
                flag(config.protected.contains(z)), flag(z == adj), flag(z == next),
            ]
            f += channel(text, z)
            f += facts(u)
            f += cluster(u)
            f += association(adj, u)
            f += association(v, next)
            f += association(prev, adj, u).dropFirst()
            f += association(v, next, later).dropFirst()
            f += association(adj, u, next).dropFirst()
            f += tokens.count > 1 ? cluster(v) + association(u, v) : Array(repeating: 0.0, count: 11)
            let uw = info(u).freq
            let vw = info(v).freq
            f += [logCount(ww), logCount(uw), logCount(vw), flag(ww > 0), flag(uw > 0), flag(vw > 0)]
            f += [
                pair(adj, w), pair(w, next), pair(adj, u), pair(v, next), logCount(pairs.lookup(z, 1)),
                flag(uw >= 3), flag(vw >= 3), flag(ww >= 3),
            ]
            f += [
                flag(z.contains("'")), flag(config.contractions[w]?.contains(z) == true),
                flag(text == z.filter { $0 != "'" }), flag(z.contains(" ") && text == z.filter { $0 != " " }),
            ]
            precondition(f.count == 123)
            table.append(contentsOf: f.map(Float.init))
        }
        return HalfPrecision.rounded(table)
    }
}
