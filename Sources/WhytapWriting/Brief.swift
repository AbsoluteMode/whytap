import Foundation

extension Speller {
    /// Only accept an apostrophe placement proposed by the word tagger.
    /// No substitution of letters, no negative inference, no change to ID or IM.
    func apostrophe(_ seq: [Token], at j: Int, guess: Guess, block: TextBlock) -> String? {
        let t = seq[j]
        let w = t.low
        let z = guess.word
        guard !live, j + 1 < seq.count, guess.confidence >= 0.970,
            !t.text.upperCaseOnly, t.text.lowerCaseOnly || (j == 0 && t.text.titleCaseOnly),
            z.contains("'"), w == z.replacingOccurrences(of: "'", with: ""),
            db.config.contractions[w]?.contains(z) == true,
            !protected.contains(w), !protected.contains(z),
            !db.config.protected.contains(w),
            block.part(t.end, seq[j + 1].start) == " ",
            seq[j + 1].text.lowerCaseOnly, db.good(seq[j + 1].low),
            !db.stable(seq[j + 1].low, protected)
        else { return nil }
        let next = seq[j + 1].low
        let start = j == 0 && t.start == 0
        switch w {
        case "im":
            guard start, guess.confidence >= 0.985 else { return nil }
        case "lets":
            guard start, guess.confidence >= 0.98,
                !["me", "us", "him", "her", "you", "them", "the", "a", "an"].contains(next)
            else { return nil }
        case "ill":
            guard start, guess.confidence >= 0.99,
                [
                    "be", "see", "try", "send", "tell", "take", "keep", "have", "call", "make", "do", "need", "come",
                    "check", "let",
                ].contains(next)
            else { return nil }
        case "its":
            guard guess.confidence >= 0.995, ["a", "an", "the", "been", "not"].contains(next) else { return nil }
        case "thats", "whats", "heres", "wheres", "shes", "hes", "theyre", "youre", "weve", "ive", "itll", "theyve",
            "youve", "youll", "theyll":
            guard !db.stable(w, protected) else { return nil }
        case "wont", "wasnt", "hasnt", "havent", "isnt", "arent", "wouldnt", "shouldnt", "couldnt", "didnt", "doesnt",
            "hadnt", "werent":
            guard !db.stable(w, protected), guess.confidence >= 0.98 else { return nil }
        default: return nil
        }
        return z.withCase(of: t.text)
    }
}

private let mentions: Set<String> = [
    "за", "вот", "ну", "слово", "словом", "слова", "словах", "слову", "фраза", "фразу", "фразы", "звучит",
    "написано", "говорят", "говорит", "сказать", "говорить", "сказал", "сказала", "пишется", "произносится",
]

/// A medial parenthetical normally has a matched pair of commas. Keep the
/// model in charge of the choice and check both flanking gaps together.
func commaDecision(_ terms: [String], _ j: Int, _ p: [Float]) -> Bool {
    let i = terms[j] == "пожалуйста" ? j : (terms[j + 1] == "пожалуйста" ? j + 1 : -1)
    if i >= 0 {
        guard i == 0 || !mentions.contains(terms[i - 1]) else { return false }
        if i == 0 || i == terms.count - 1 { return p[j] >= 0.92 }
        return max(p[i - 1], p[i]) >= 0.84 && min(p[i - 1], p[i]) >= 0.46
    }
    guard terms.count >= 3 else { return false }
    // At the newest gap a continuation can change the interpretation.
    // With one more word of evidence we can accept a lower score.
    return p[j] >= (j + 2 == terms.count ? 0.988 : 0.972)
}

/// A Russian parenthetical may straddle a technical name. The ordinary
/// punctuation model runs on same-language spans. Rescore only the two
/// adjacent gaps, without changing any name, markup or other protected text.
func completeParenthetical(_ block: TextBlock, _ net: WordNetwork, _ protected: Set<String>, _ edits: inout [Change]) {
    let marker = "пожалуйста"
    guard !protected.contains(marker), block.value.range(of: marker, options: .caseInsensitive) != nil else { return }
    let referenceWords: Set<String> = [
        "перевод", "переводи", "переводится", "аналог", "пример", "выражение",
        "словаре", "языке", "вместо", "например", "означает", "значит", "синоним", "замени", "заменить",
    ]
    let items = block.tokens(Pattern.groups)
    var inserted = Set(edits.map(\.range.location))
    let endMarks = Set("?!….")
    func simple(_ raw: String) -> String? {
        if script(raw) != nil { return raw }
        var s = raw[...]
        if s.first == "`", s.last == "`", s.count > 2 { s = s.dropFirst().dropLast() }
        guard s.utf8.count <= 64, s.first.map(Keyboard.alphabet.contains) == true,
            s.allSatisfy({ Keyboard.alphabet.contains($0) || $0.isASCII && ($0.isNumber || "-_+.".contains($0)) })
        else { return nil }
        return String(s.prefix(while: Keyboard.alphabet.contains))
    }
    func before(_ i: Int) -> String? {
        guard i > 0, items[i - 1].end + 1 == items[i].start, block.part(items[i - 1].end, items[i].start) == " " else {
            return nil
        }
        let w = items[i - 1].low
        return w.hasSuffix(",") ? String(w.dropLast()) : w
    }
    for i in items.indices where i > 0 {
        let focus = items[i]
        let bare = focus.low.withoutSuffix(from: endMarks)
        guard bare == marker || bare == marker + ",", block.free(focus.range),
            let raw = before(i), let left = simple(raw), !mentions.contains(left), !referenceWords.contains(left)
        else { continue }
        let prior = items[i - 1]
        let commaLeft = prior.low.hasSuffix(",")
        let commaRight = bare.hasSuffix(",")
        let isFinal = focus.low != bare || i + 1 == items.count
        var right: String?
        if !isFinal {
            guard before(i + 1) != nil,
                let clean = simple(items[i + 1].low.withoutSuffix(from: Set(".,?!…:;")))
            else { continue }
            right = clean
        }
        let lat = script(left) == .en
        guard lat || right.map({ script($0) == .en }) == true else { continue }
        var terms = [left]
        if let context = before(i - 1), script(context) == .ru,
            !mentions.contains(context), !referenceWords.contains(context)
        {
            terms.insert(context, at: 0)
        }
        // A Latin token on the left must itself have a Russian context.
        if lat && terms.count == 1 { continue }
        let mid = terms.count
        terms.append(marker)
        if let word = right { terms.append(word) }
        let opened = commaLeft || inserted.contains(prior.end)
        let closed = commaRight || inserted.contains(focus.end)
        guard !opened || (!closed && right != nil) else { continue }
        if !opened && !closed {
            let p = net.commas(terms)
            guard p.count == terms.count - 1,
                commaDecision(terms, mid - 1, p)
            else { continue }
        }
        for edge in [!opened ? prior.end : nil, (!closed && right != nil) ? focus.end : nil].compactMap({ $0 }) {
            if inserted.insert(edge).inserted { edits.append(Change(NSRange(location: edge, length: 0), ",")) }
        }
    }
}
