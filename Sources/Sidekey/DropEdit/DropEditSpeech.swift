import Foundation

/// Narrow ASR repairs for a repeat. The model still owns intent and the
/// original transcript stays with the take for History and Retry.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
enum DropEditSpeech {
    // At least three matching initials before a full word. Keep the case
    // of the first letter. One hyphen can be an ordinary compound.
    private static let restart = try? NSRegularExpression(
        pattern: #"(?<!\S)([а-яё])(?:[-‐‑]\1){2,}(?=[а-яё]{2,}(?:[\s,.!?;:…]|$))"#,
        options: .caseInsensitive
    )

    // A standalone drawn-out hesitation must be set off with commas, or
    // introduce a sentence. Preserve exclamations and deliberate stretches.
    private static let hesitation = try? NSRegularExpression(
        pattern: #"(^[ \t]*|(?<=[.!?…])[ \t]+|,[ \t]+)([аэм])(?:[-‐‑]\2){2,},[ \t]+(?=[а-яё])"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )

    private static let quotes = try? NSRegularExpression(
        pattern: #"«[^«»\n]*»|"[^"\n]*"|“[^“”\n]*”|„[^„“\n]*“"#
    )

    static func prepare(_ text: String) -> String {
        guard text.contains(where: { "-‐‑".contains($0) }),
              let restart, let hesitation, let quotes else { return text }
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let matches = restart.matches(in: text, range: full) + hesitation.matches(in: text, range: full)
        guard !matches.isEmpty, !text.localizedCaseInsensitiveContains("дословно") else { return text }

        let protected = SmartMarkdownProtection.literalRanges(in: text)
            + quotes.matches(in: text, range: full).map(\.range)
        let result = NSMutableString(string: text)
        // The two patterns have disjoint spans. Work backwards so an opening
        // hesitation can capitalize a word whose restart we just removed.
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            var range = match.range
            guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
            let prefix = source.substring(with: match.range(at: 1))
            if prefix.first?.isLetter == true {
                result.replaceCharacters(in: range, with: prefix)
            } else if prefix.hasPrefix(",") {
                result.replaceCharacters(in: range, with: " ")
            } else {
                // The lookahead guarantees a single Cyrillic letter here.
                let next = result.substring(with: NSRange(location: NSMaxRange(range), length: 1))
                range.length += 1
                result.replaceCharacters(in: range, with: prefix + next.uppercased())
            }
        }
        let repaired = result as String
        guard repaired != text else { return text }
        return DropPunctuationSpacing.apply(repaired, protecting: SmartMarkdownProtection.codeRanges(in: repaired))
    }
}
