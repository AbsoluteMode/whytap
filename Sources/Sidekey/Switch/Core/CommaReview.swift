import Foundation

/// A slot is one *space*, never a visible comma. A word arriving on the
/// right advances that slot once. Only a confirmed Russian conjunction can
/// use a fifth gap. No slot can survive a reset of its WritingWindow.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
struct CommaReview {
    static let modelReach = 4
    static let linkReach = 5

    private enum Pending { case rule, model }
    private struct Slot {
        var pending: Pending?
        var supported = false
        var blocked = false
    }
    private var recent: [Slot] = []
    private static let ambiguous: Set<String> = [
        "что", "кто", "как", "где", "когда", "куда", "откуда", "зачем", "сколько", "почему", "чем",
    ]

    private static let comparisons: Set<String> = [
        "меньше", "больше", "более", "менее", "раньше", "позже", "дольше",
    ]
    private static let prepositions: Set<String> = ["за", "через", "на", "в", "по", "до", "к", "от", "с", "из"]
    private static let measurements: Set<String> = [
        "секунду", "минуту", "час", "день", "сутки", "неделю", "месяц", "год", "полчаса", "полгода",
    ]
    private static let multipliers: Set<String> = [
        "один", "одну", "два", "две", "три", "четыре", "пять", "десять", "сто", "тысячу", "миллион",
    ]

    private static func numeric(_ s: String) -> Bool {
        s.first?.isNumber == true || multipliers.contains(s)
    }

    static func canWait(_ word: String) -> Bool {
        ambiguous.contains(bare(word).lowercased())
    }

    private static func bare(_ word: String) -> String {
        String(word.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "'" })
    }

    private static func isWord(_ word: String) -> Bool {
        if word.first?.isNumber == true { return word.count <= 6 && word.allSatisfy(\.isNumber) }
        return word.first?.isLetter == true && word.last?.isLetter == true
            && word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" }
    }

    /// Strip only for scoring. A command, identifier or sentence end breaks
    /// the sequence. The classifier must see at least one editable gap.
    static func input(_ words: [String]) -> [String] {
        var clean = [String]()
        for (i, word) in words.enumerated() {
            let token = bare(word)
            guard isWord(token), word.dropFirst(token.count).allSatisfy(LayoutWriting.marks.contains),
                  i == words.count - 1 || word.last.map({ !".!?…".contains($0) }) == true
            else { clean.removeAll(keepingCapacity: true); continue }
            clean.append(token)
        }
        guard clean.count > 1, words.dropLast().suffix(min(modelReach, clean.count - 1)).contains(where: isWord)
        else { return [] }
        return clean
    }

    /// Never undo a visible edit. Only reconcile new proposals from this
    /// boundary. The local speller remains the only source of letter changes.
    mutating func reconsider(
        _ words: [String], prediction: WritingPrediction, deferredRule: Bool, proposed: inout [String]
    ) {
        guard words.count > 1, proposed.count == words.count else { recent = []; return }
        recent.insert(Slot(), at: 0)
        recent = Array(recent.prefix(Self.linkReach))
        let last = words.count - 1
        let start = max(0, words.count - 4)
        for age in 1...min(last, recent.count) {
            let i = last - age
            let left = words[i]
            let right = words[i + 1]
            let b = Self.bare(right).lowercased()
            let c = age >= 2 ? Self.bare(words[i + 2]).lowercased() : ""
            let link = b == "и" || b == "или"
            let closed = link && WritingWindow.closedFragment(left)
            if age > Self.modelReach || closed {
                if closed && age <= 2 && prediction.vetoed.contains(i - start) { recent[age - 1].blocked = true }
                guard link, closed || Self.isWord(left), b == right.lowercased(),
                      proposed[i] == left || proposed[i] == left + "," else { continue }
                proposed[i] = left
                guard prediction.clauseGaps.contains(age), !recent[age - 1].blocked,
                      !words[(i + 1)..<last].contains(where: { $0.last.map(LayoutWriting.marks.contains) == true })
                else { continue }
                proposed[i] = left + ","
                continue
            }
            guard Self.isWord(left), Self.isWord(Self.bare(right)),
                  proposed[i] == left || proposed[i] == left + ","
            else { continue }
            if words[(i + 1)..<last].contains(where: { $0.last.map { ".!?…:;".contains($0) } == true }) {
                proposed[i] = left
                continue
            }
            if age <= 2, prediction.required.contains(i - start) { continue }
            if age <= 2, prediction.vetoed.contains(i - start) { recent[age - 1].blocked = true }
            if ["а", "но", "пожалуйста"].contains(b) || left.lowercased() == "пожалуйста" { continue }
            let probability = age <= prediction.scores.count ? prediction.scores[age - 1] : -1
            let scored = (0...1).contains(probability)
            if link && scored {
                // A high score on the conjunction itself is insufficient.
                // The clause pass can reject an idiom or a shared question.
                proposed[i] = prediction.clauseGaps.contains(age) && !recent[age - 1].blocked ? left + "," : left
                continue
            }
            let local = proposed[i] != left
            var add = local
            if scored {
                if age <= 2 {
                    let threshold: Float = local ? 0.50 : (age == 1 ? 0.94 : 0.90)
                    add = probability >= threshold
                } else {
                    add = probability >= (recent[age - 1].supported ? 0.90 : 0.97)
                }
                if probability >= 0.80 { recent[age - 1].supported = true }
            }
            if age == 1, Self.canWait(right) {
                if deferredRule { recent[0].pending = .rule }
                else if add { recent[0].pending = .model }
                add = false
            }
            if age == 2, Self.canWait(right) {
                if ["угодно", "нибудь", "либо"].contains(c)
                    || (b == "что" && (c == "попало" || words[i + 2].lowercased() == "то"))
                    || (["где", "как", "когда"].contains(b) && ["придется", "придётся"].contains(c))
                {
                    recent[1].blocked = true
                } else if let pending = recent[1].pending, !c.isEmpty {
                    add = add || pending == .rule || probability >= 0.50
                }
            }
            if prediction.clauseGaps.contains(age) { add = true }
            // A manual comma inside a multiword conjunction already marks
            // its boundary. Never add another one immediately to its left.
            if right.hasSuffix(","), ["потому", "так", "то", "того", "тем", "тогда"].contains(b) {
                recent[age - 1].blocked = true
            }
            // «меньше чем в два раза» vs «меньше, чем в мае». Do not
            // interpret a preposition or a bare duration as a quantity yet.
            if b == "чем", Self.comparisons.contains(left.lowercased()) {
                if Self.numeric(c) {
                    recent[age - 1].blocked = true
                } else if Self.prepositions.contains(c) || Self.measurements.contains(c) {
                    if age == 2 {
                        add = false
                    } else if age >= 3 {
                        let next = Self.bare(words[i + 3]).lowercased()
                        if Self.prepositions.contains(c) {
                            if Self.numeric(next) || Self.measurements.contains(next) { recent[age - 1].blocked = true }
                        } else if next != "назад" {
                            recent[age - 1].blocked = true
                        }
                    }
                }
            }
            if recent[age - 1].blocked { add = false }
            proposed[i] = add ? left + "," : left
        }
    }
}
