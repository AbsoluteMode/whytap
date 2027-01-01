import Foundation

private func rule(_ a: String, _ b: String, _ third: String, _ previous: String) -> Bool {
    if b == "что" && ["то", "нибудь", "либо", "угодно"].contains(third) { return false }
    if previous.isEmpty && Pattern.greet.contains(a) && Pattern.follow.contains(b) { return true }
    if Pattern.that.contains(a) && b == "что" && !third.isEmpty && previous != "вот" { return true }
    if Pattern.wish.contains(a) && b == "чтобы" { return true }
    if Pattern.ask.contains(a) && ["как", "где", "когда", "почему", "зачем", "пожалуйста"].contains(b) { return true }
    return previous.isEmpty && ["hi", "hello", "hey"].contains(a)
        && ["how", "can", "could", "are", "i", "we", "world"].contains(b)
}

/// The live editor owns spacing, punctuation already typed and all deletions.
/// Return only new commas at spaces between complete words.
func commaLocations(_ block: TextBlock, net: WordNetwork) -> Set<Int> {
    let protected = Set<String>()
    var edits = [Change]()
    for segment in block.segments(protected) {
        let terms = segment.map(\.low)
        var scores: [Float]?
        for j in 0..<(segment.count - 1) {
            let a = segment[j]
            let b = segment[j + 1]
            if block.part(a.end, b.start) != " " { continue }
            if b.end < block.length && block.part(b.end, b.end + 1) == "-" { continue }
            let third = j + 2 < terms.count ? terms[j + 2] : ""
            let prev = j == 0 ? "" : terms[j - 1]
            if !rule(a.low, b.low, third, prev) {
                if terms.count < 3 && !terms.contains("пожалуйста") { continue }
                if scores == nil { scores = net.commas(terms) }
                guard let p = scores, p.count == terms.count - 1,
                    commaDecision(terms, j, p)
                else { continue }
            }
            edits.append(Change(NSRange(location: a.end, length: 0), ","))
        }
    }
    completeParenthetical(block, net, protected, &edits)
    // An opening comma may already have been committed one boundary ago.
    let tokens = block.tokens(Pattern.groups)
    if tokens.count >= 3 {
        let last = tokens.count - 1
        let prior = tokens[last - 1]
        if prior.low == "пожалуйста", tokens[last - 2].text.hasSuffix(","),
            block.free(prior.range), tokens[last].text.first?.isLetter == true
        {
            edits.append(Change(NSRange(location: prior.end, length: 0), ","))
        }
    }
    Conjunctions.apply(to: block, protected: protected, edits: &edits)
    return Set(
        edits.compactMap { change in
            change.replacement == "," || change.replacement == ", " ? change.range.location : nil
        })
}
