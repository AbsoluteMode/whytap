import Foundation

/// Deterministically strips user-defined filler words from drop text
/// before paste, tidying adjacent punctuation/whitespace. Pure and
/// side-effect free. See docs/specs/filler.md.
enum DropFillerFilter {
    /// Noncharacter sentinel left where a sentence-initial filler was
    /// removed, so `restoreSentenceCase` knows to capitalize the next word.
    /// U+FFFF never appears in real transcripts.
    private static let capMarker: Character = "\u{FFFF}"

    static func apply(_ text: String, removing terms: [String]) -> String {
        let prepared = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !prepared.isEmpty, let regex = makeRegex(prepared) else { return text }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var result = text
        // Replace from the end so earlier ranges stay valid.
        for match in matches.reversed() {
            let initial = isSentenceInitial(ns, location: match.range.location)
            // Deleting both pause commas in "word,э-э,word" must leave a word boundary.
            let separator = UnicodeScalar(ns.character(at: match.range.location)) == "," ? " " : ""
            result = (result as NSString).replacingCharacters(
                in: match.range,
                with: initial ? String(capMarker) : separator
            )
        }
        result = normalize(result)
        return restoreSentenceCase(result)
    }

    private static func makeRegex(_ terms: [String]) -> NSRegularExpression? {
        // Longest-first so multi-word phrases win over their substrings.
        var pauses: [String] = []
        let alternation = terms.sorted { $0.count > $1.count }.map { term in
            let literal = NSRegularExpression.escapedPattern(for: term)
            // Only a configured repetition of one letter ("э-э") can
            // consume more copies of that same hyphenated sound.
            let parts = term.lowercased().split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count > 1, let first = parts.first, first.count == 1,
                  first.first?.isLetter == true, parts.allSatisfy({ $0 == first })
            else { return literal }
            let letter = NSRegularExpression.escapedPattern(for: String(first))
            let run = literal + "(?:-\(letter))*+"
            pauses.append(run)
            return run
        }.joined(separator: "|")

        // ICU treats a hyphen as a word boundary, including in "как-то".
        // Exclude the inside edges of compounds on both sides.
        var pattern = #"(?<!\w[-\u2010\u2011])\b(?:\#(alternation))\b(?![-\u2010\u2011]\w)"#
        if !pauses.isEmpty {
            // A pause can carry its own pair of commas or a comma before a full stop.
            let pause = #",[ \t]*+(?:\#(pauses.joined(separator: "|")))[ \t]*+(?:,|(?=[.!?]))"#
            pattern = pause + "|" + pattern
        }
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// True when only whitespace separates `location` from the start of
    /// text or a sentence terminator (`.`, `!`, `?`).
    private static func isSentenceInitial(_ ns: NSString, location: Int) -> Bool {
        // A new paragraph or a plain list item can begin without a sentence
        // terminator on the previous line. Consume the removed filler's comma
        // there too, instead of leaving "-, text" or an orphan leading comma.
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        let prefix = ns.substring(with: NSRange(location: line.location, length: location - line.location))
        if prefix.range(of: "^[ \\t]*(?:(?:[-•]|[0-9]+[.)])[ \\t]+)?$", options: .regularExpression) != nil {
            return true
        }
        var i = location - 1
        while i >= 0 {
            guard let scalar = UnicodeScalar(ns.character(at: i)) else { return false }
            let c = Character(scalar)
            if c == " " || c == "\t" || c == "\n" { i -= 1; continue }
            return c == "." || c == "!" || c == "?"
        }
        return true
    }

    private static func normalize(_ input: String) -> String {
        var s = input
        // Marker swallows punctuation/space immediately to its right.
        s = s.replacingOccurrences(of: "\(capMarker)[ \\t,;:]*", with: String(capMarker), options: .regularExpression)
        // Space(s) before punctuation -> drop the space.
        s = s.replacingOccurrences(of: "[ \\t]+([,.!?;:])", with: "$1", options: .regularExpression)
        // Doubled separator left by removal -> single.
        s = s.replacingOccurrences(of: "([,;:])\\1+", with: "$1", options: .regularExpression)
        // Runs of spaces/tabs -> one.
        s = s.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        // Orphan leading punctuation/space.
        s = s.replacingOccurrences(of: "^[ \\t,;:]+", with: "", options: .regularExpression)
        // Orphan trailing comma/semicolon/colon left by a removal at the very
        // end. Keep . ! ? — those are legitimate sentence enders / ellipsis.
        s = s.replacingOccurrences(of: "[ \\t]*[,;:]+[ \\t]*$", with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func restoreSentenceCase(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        var capitalizeNext = false
        for char in input {
            if char == capMarker {
                capitalizeNext = true
                continue
            }
            if capitalizeNext, char.isLetter {
                result.append(contentsOf: char.uppercased())
                capitalizeNext = false
            } else {
                if char != " " && char != "\t" && char != "\n" {
                    capitalizeNext = false
                }
                result.append(char)
            }
        }
        return result
    }
}
