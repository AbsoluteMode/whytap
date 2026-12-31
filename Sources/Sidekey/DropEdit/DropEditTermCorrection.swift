import Foundation

/// Only the model can choose Edit and supply the replacement. A complete
/// contrast between two single terms can establish the scope of that edit.
/// WHY: docs/decisions/2026-12-30-edit-repeated-terms.md
struct DropEditTermCorrection {
    typealias Failure = DropEditRequest.Failure
    private let speechCommand: String
    private let source: Set<String>
    private let destination: Set<String>

    // Quotes, ordinals, surrounding sentences and other qualifiers must use
    // the usual unique, contextual patches. Never inspect earlier attempts.
    private static let contrast = try? NSRegularExpression(
        pattern: #"\A\s*не\s+([\p{L}\p{N}]+(?:[-‐‑][\p{L}\p{N}]+)*)\s*,?\s+а\s+([\p{L}\p{N}]+(?:[-‐‑][\p{L}\p{N}]+)*)[.!]?\s*\z"#,
        options: .caseInsensitive
    )

    init?(_ speech: String) {
        guard speech.utf16.count <= 160,
              let match = Self.contrast?.firstMatch(in: speech, range: NSRange(speech.startIndex..., in: speech)),
              let old = Range(match.range(at: 1), in: speech),
              let new = Range(match.range(at: 2), in: speech) else { return nil }
        speechCommand = speech.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        source = Self.spellings(String(speech[old]))
        destination = Self.spellings(String(speech[new]))
    }

    /// A transliteration is evidence for a spelling supplied independently
    /// by the model. Never manufacture draft text from a transliteration.
    private static func spellings(_ word: String) -> Set<String> {
        let literal = word.lowercased()
        var keys: Set = [literal]
        if literal.range(of: #"\p{Cyrillic}"#, options: .regularExpression) != nil,
           let latin = literal.applyingTransform(.toLatin, reverse: false) {
            keys.insert(literal.filter { !"-‐‑".contains($0) })
            keys.insert(latin)
            keys.insert(latin.filter { !"-‐‑".contains($0) })
        }
        return keys
    }

    // Punctuation can end a word, but a period in a filename or decimal
    // cannot. Omit code, URLs, addresses, identifiers and compounds.
    private static let isolated = try? NSRegularExpression(
        pattern: #"(?<![^\s(\[{«“‘"])[\p{L}\p{N}]+(?:[-‐‑][\p{L}\p{N}]+)*(?=$|[\s)\]}»”’"…]|[.,;:!?](?![\p{L}\p{N}_/]))"#
    )

    private func occurrences(in text: String) -> [Substring] {
        let protected = SmartMarkdownProtection.literalRanges(in: text)
        var index = 0
        let ranges = Self.isolated?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return ranges.compactMap { match in
            while index < protected.count && NSMaxRange(protected[index]) <= match.range.location { index += 1 }
            guard index == protected.count || NSMaxRange(match.range) <= protected[index].location,
                  let range = Range(match.range, in: text), source.contains(text[range].lowercased()) else { return nil }
            return text[range]
        }
    }

    /// nil delegates to the original exact, unique patch validator. That
    /// preserves inflections and names whose pronunciation is not a literal
    /// transliteration. Neither can authorize expanding an ambiguous quote.
    func apply(_ changes: [[String]], to previous: String, final: Bool) throws -> String? {
        guard changes.count == 1, let pair = changes.first, pair.count == 2 else {
            throw Failure.invalid(.patchShape)
        }
        let matches = occurrences(in: previous)
        guard let first = matches.first else {
            guard !source.contains(pair[0].lowercased()), destination.contains(pair[1].lowercased()) else {
                throw Failure.invalid(.missingAnchor)
            }
            return nil
        }
        guard matches.allSatisfy({ $0.lowercased() == first.lowercased() }) else {
            throw Failure.invalid(.ambiguousAnchor)
        }
        // In a preview, "only the second" can still follow the new term.
        guard final || matches.count == 1 else { throw Failure.waiting }
        if matches.count == 1, pair[0] != first {
            guard let quoted = previous.range(of: pair[0], options: .literal),
                  quoted.lowerBound <= first.startIndex, first.endIndex <= quoted.upperBound,
                  !pair[1].localizedCaseInsensitiveContains(speechCommand) else {
                throw Failure.invalid(.termMismatch)
            }
            return nil
        }
        guard matches.contains(where: { $0.utf8.elementsEqual(pair[0].utf8) }),
              destination.contains(pair[1].lowercased()) else { throw Failure.invalid(.termMismatch) }

        var result = ""
        var start = previous.startIndex
        for word in matches {
            result += previous[start..<word.startIndex]
            result += pair[1]
            start = word.endIndex
        }
        result += previous[start...]
        return result
    }
}
