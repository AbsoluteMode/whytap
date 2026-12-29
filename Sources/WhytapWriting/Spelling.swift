import Foundation

private let adverbs = Set(
    "не уже ещё еще так очень реально просто часто сейчас тут там иногда больше сегодня плохо хорошо вместе снова тоже давно опять"
        .components(separatedBy: " "))
private let singular = Set("это он она оно кто никто каждый".components(separatedBy: " "))
private let plural = Set("они люди ребята друзья коллеги".components(separatedBy: " "))
private let infinitive = Set(
    "надо нужно можно нельзя хочу хочет хочешь могу можешь пора давай хотел хотела буду будет будем должен должна должны придётся придется"
        .components(separatedBy: " "))
private let compoundPrefixes = Set(
    "non un anti pre post pro re auto back inter co out intra sub over under multi micro bio mis".components(
        separatedBy: " "))
private let delimiters = Set(".,!?;:…)]}’”'\"»")

private func agreement(_ q: Query) -> String? {
    let w = q.word
    guard script(w) == .ru else { return nil }
    if w.count >= 4 && w.hasSuffix("н"), let next = q.right.first {
        // Prefer an agreeing short predicate only when its competing forms are available.
        let family = Set(q.choices.filter { $0.modes == .typos }.map(\.word))
        let suffixes = [("ая", "а"), ("яя", "а"), ("ое", "о"), ("ее", "о"), ("ые", "ы"), ("ие", "ы")]
        if [w + "а", w + "о", w + "ы"].allSatisfy(family.contains),
            let suffix = suffixes.first(where: { next.count > 3 && next.hasSuffix($0.0) })
        {
            return w + suffix.1
        }
    }
    guard w.count >= 5, w.hasSuffix("ат") || w.hasSuffix("ят") else { return nil }
    let stem = String(w.dropLast())
    let variants = ["ет", "ют", "ть"].map { stem + $0 }
    let words = Set(q.choices.filter { $0.modes == .typos }.map(\.word))
    guard variants.allSatisfy(words.contains), let cue = q.left.suffix(5).last(where: { !adverbs.contains($0) }) else {
        return nil
    }
    if singular.contains(cue) { return variants[0] }
    if plural.contains(cue) { return variants[1] }
    if infinitive.contains(cue) { return variants[2] }
    return nil
}

private func expressiveOrLabel(_ x: String, _ left: [String], _ right: [String]) -> Bool {
    if Pattern.stretched.has(x) { return true }
    if script(x) == .en {
        let around = (Array(left.suffix(3)) + right.prefix(3)).map(script)
        if !around.contains(.en) && around.filter({ $0 == .ru }).count >= 2 { return true }
    }
    return false
}

struct Speller {
    let db: Lexicon, net: WordNetwork, protected: Set<String>
    let live: Bool
    private func standalone(_ t: Token, in block: TextBlock) -> Bool {
        func attached(_ i: Int) -> Bool {
            guard i >= 0, i < block.length, let ch = block.part(i, i + 1).first else { return false }
            return ch.isNumber || ch.isLetter || "-'’".contains(ch)
        }
        return !attached(t.start - 1) && !attached(t.end)
    }
    private func isLatest(_ t: Token, _ block: TextBlock) -> Bool {
        !live || block.part(t.end, block.length).allSatisfy(delimiters.contains)
    }
    private func query(_ token: Token, _ block: TextBlock, modes: Modes) -> Query? {
        let x = token.text
        let w = token.low
        if !(2...22).contains(w.count) || !isLatest(token, block) || !block.free(token.range)
            || !standalone(token, in: block)
        {
            return nil
        }
        if script(w) == nil || db.stable(w, protected) || db.safe(w) { return nil }
        let (l, r) = block.context(token, left: live ? 2 : 5, right: live ? 0 : 2)
        if x.upperCaseOnly { return nil }
        if db.config.slips[w] == nil {
            if !(x.lowerCaseOnly || x.titleCaseOnly) || Pattern.suffix.has(w) || Pattern.laugh.has(w) { return nil }
            if expressiveOrLabel(w, l, r) || (l.isEmpty && r.isEmpty && db.info(w).ranked) { return nil }
            if x.titleCaseOnly && (db.info(w).ranked || !l.isEmpty) { return nil }
            if !modes.contains(.layout) && !db.info(w).ranked && db.good(Keyboard.flip(w)) { return nil }
        }
        let choices = db.options(w, modes)
        if choices.isEmpty { return nil }
        return Query(left: l, word: w, right: r, choices: choices)
    }
    private func choose(_ q: Query) -> String? {
        let w = q.word
        if let v = db.config.slips[w], q.choices.contains(Alternative(v, .typos)) { return v }
        let p = net.score(q, with: db)
        guard p.count == q.choices.count + 1, p.allSatisfy(\.isFinite) else { return nil }
        if p[0] < 0.18, let form = agreement(q) { return form }
        guard let score = p.max(), let j = p.firstIndex(of: score), j > 0 else { return nil }
        let pick = q.choices[j - 1]
        let z = pick.word
        var cut: Float = db.info(w).ranked ? 0.94 : 0.85
        if db.knownForm(w) { cut = max(cut, 0.997) }
        if pick.modes == .both { cut = max(cut, 0.93) }
        if q.left.isEmpty && q.right.isEmpty { cut = max(cut, 0.88) }
        if pick.modes == .typos {
            let (cost, ed) = db.edit(w, z)
            if ed >= 2 && cost > 1.7 { cut = max(cut, 0.94) }
            if z.contains(" ") {
                if db.pairs.lookup(z) == 0 && db.pairs.lookup(z, 1) == 0 {
                    let parts = z.components(separatedBy: " ")
                    guard parts.count == 2 else { return nil }
                    let a = db.info(parts[0]).rank(500000)
                    let b = db.info(parts[1]).rank(500000)
                    if min(a, b) > 1500 || compoundPrefixes.contains(parts[0]) { return nil }
                    if max(a, b) > 80000 { cut = max(cut, 0.995) }
                }
            } else if !db.knownForm(w) && w.count >= 5 && db.info(w).freq == 0 && db.info(z).freq >= 10 {
                if ed == 1 && cost <= 0.78 {
                    cut = min(cut, 0.7)
                } else if ed == 1 && cost <= 1.11 && db.info(z).freq >= 80 {
                    cut = min(cut, 0.8)
                }
            }
            if w.count == 2 && q.left.isEmpty && q.right.isEmpty { return nil }
            if script(w) == .en {
                if w.hasSuffix("ize") && w.dropLast(3) + "ise" == z { return nil }
                if w.count <= 2 && db.info(w).ranked && (q.right.first?.count ?? 99) <= 2 { return nil }
                // An omitted vowel can give several common verbs with different tenses.
                if w.count <= 5 && score < 0.975 {
                    let readings = q.choices.filter {
                        let v = $0.word
                        return v.count == w.count + 1 && db.info(v).rank() <= 8000 && db.edit(w, v).distance == 1
                    }
                    if readings.count >= 2 || (q.left.isEmpty && !q.right.isEmpty && score < 0.925) { return nil }
                }
            }
            if q.right.isEmpty {
                if db.knownForm(w) && (live || score < 0.998 || ed != 1 || cost > 0.78) { return nil }
                if w.count <= 2 { cut = max(cut, 0.997) }
                if q.left.isEmpty {
                    if w.count <= 3 && db.info(w).freq > 0 { return nil }
                    if cost > 0.8 { cut = max(cut, 0.97) }
                }
            }
        }
        return score >= cut ? z : nil
    }
    private func allowed(_ token: Token, position: Int, suggestion: Guess, block: TextBlock) -> String? {
        let x = token.text
        let w = token.low
        let z = suggestion.word
        if z.isEmpty || w == z || suggestion.confidence < 0.995 || script(w) != script(z) { return nil }
        if !(x.lowerCaseOnly || x.titleCaseOnly) || w.count < 2 || z.count < 2 { return nil }
        if x.titleCaseOnly && (position > 0 || (w.count > 3 && db.knownForm(w))) { return nil }
        if db.stable(w, protected) || db.config.slips[w] != nil || db.config.slips[z] != nil
            || db.config.protected.contains(z) || protected.contains(z)
        {
            return nil
        }
        if db.config.contractions[w]?.contains(z) != true {
            if w.count > 7 || (z.contains("'") && !w.contains("'")) { return nil }
            let d = db.edit(w, z)
            if d.distance > 1 || d.weighted > 1.48 { return nil }
            if w.replacingOccurrences(of: "ё", with: "е") == z.replacingOccurrences(of: "ё", with: "е") { return nil }
        }
        let trusted = db.safe(w) || db.knownForm(w)
        if trusted && suggestion.confidence < 0.9995 { return nil }
        let (l, r) = block.context(token, left: live ? 2 : 5, right: live ? 0 : 2)
        if (r.isEmpty && (trusted || w.count <= 2)) || expressiveOrLabel(w, l, r) { return nil }
        if script(w) == .en && w.count <= 2 && db.info(w).ranked && (r.first?.count ?? 99) <= 2 { return nil }
        if x.first?.isUppercase == true && w.count < 4 && token.end < block.length
            && block.part(token.end, token.end + 1) == ","
        {
            return nil
        }
        return z.withCase(of: x)
    }
    func correct(_ block: TextBlock, modes: Modes) -> String {
        var current = block
        for iteration in 0..<(live ? 1 : 2) {
            var edits = [Change]()
            for token in current.tokens() {
                if let q = query(token, current, modes: modes), let word = choose(q),
                    !db.preserve(token.text, against: word)
                {
                    edits.append(Change(token.range, word.withCase(of: token.text)))
                }
            }
            if iteration == 0 {
                for seq in current.segments(protected) {
                    guard let last = seq.last, isLatest(last, current) else { continue }
                    if live && (last.low.count <= 2 || db.safe(last.low) || db.knownForm(last.low)) { continue }
                    let proposals = net.guesses(seq.map(\.low), lastOnly: live)
                    for (j, token) in seq.enumerated() {
                        if !isLatest(token, current) || proposals[j].confidence < 0.970 { continue }
                        if edits.contains(where: { $0.range.intersection(token.range)?.length ?? 0 > 0 }) { continue }
                        if let z = apostrophe(seq, at: j, guess: proposals[j], block: current)
                            ?? allowed(token, position: j, suggestion: proposals[j], block: current),
                            !db.preserve(token.text, against: z)
                        {
                            edits.append(Change(token.range, z))
                        }
                    }
                }
            }
            if edits.isEmpty { return current.value }
            let result = current.applying(edits)
            if live || iteration == 1 { return result.text }
            current = TextBlock(result.text, extra: result.protected)
        }
        return current.value
    }
}
