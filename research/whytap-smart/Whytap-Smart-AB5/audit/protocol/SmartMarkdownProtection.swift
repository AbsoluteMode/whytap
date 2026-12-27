import Foundation
enum SmartMarkdownProtection {
    static func literalRanges(in text: String) -> [NSRange] {
        let code = codeRanges(in: text)
        let ns = text as NSString
        let urls = (try? NSRegularExpression(pattern: "https?://[^\\s<>()]+"))?
            .matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range) ?? []
        let bareURLs = urls.filter { range in
            // An explicit Markdown link has its own parser, which treats its
            // destination literally; splitting it would damage its syntax.
            if range.location >= 2, ns.substring(with: NSRange(location: range.location - 2, length: 2)) == "](" { return false }
            return !code.contains { NSIntersectionRange($0, range).length > 0 }
        }
        return (code + bareURLs).sorted { $0.location < $1.location }
    }

    /// Disjoint ranges, ordered by source offset. Unclosed fences are literal
    /// protected text rather than an excuse to discard the rest of the message.
    static func codeRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        var fenced: [NSRange] = []
        var opening: (start: Int, character: Character, count: Int)?
        var offset = 0
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let character = trimmed.first, character == "`" || character == "~" {
                let count = trimmed.prefix(while: { $0 == character }).count
                if count >= 3 {
                    if let start = opening {
                        let suffix = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
                        if character == start.character, count >= start.count, suffix.isEmpty {
                            fenced.append(NSRange(location: start.start, length: offset + (line as NSString).length - start.start))
                            opening = nil
                        }
                    } else { opening = (offset, character, count) }
                }
            }
            offset += (line as NSString).length + 1
        }
        if let opening { fenced.append(NSRange(location: opening.start, length: ns.length - opening.start)) }
        let inline = (try? NSRegularExpression(pattern: "(`+)([\\s\\S]*?)\\1"))?
            .matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range) ?? []
        return (fenced + inline.filter { range in !fenced.contains { NSIntersectionRange($0, range).length > 0 } })
            .sorted { $0.location < $1.location }
    }

    static func fencedBody(_ text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard lines.count >= 2, let first = lines.first?.trimmingCharacters(in: .whitespaces),
              let char = first.first, char == "`" || char == "~" else { return nil }
        let count = first.prefix(while: { $0 == char }).count
        let last = lines.last!.trimmingCharacters(in: .whitespaces)
        guard count >= 3, last.count >= count, last.allSatisfy({ $0 == char }) else { return nil }
        lines.removeFirst(); lines.removeLast()
        return lines.joined(separator: "\n")
    }

    static func filtering(_ text: String, apply: (String) -> String) -> String {
        let ranges = literalRanges(in: text)
        guard !ranges.isEmpty else { return apply(text) }
        let ns = text as NSString
        var masked = text
        var replacements: [(String, String)] = []
        for (index, range) in ranges.enumerated().reversed() {
            let digits = String(index, radix: 2).map { $0 == "0" ? "\u{E001}" : "\u{E002}" }.joined()
            let token = "\u{E000}\(digits)\u{E003}"
            guard !text.contains(token) else { return text }
            replacements.append((token, ns.substring(with: range)))
            masked = (masked as NSString).replacingCharacters(in: range, with: token)
        }
        var output = apply(masked)
        for (token, value) in replacements { output = output.replacingOccurrences(of: token, with: value) }
        return output
    }
}
