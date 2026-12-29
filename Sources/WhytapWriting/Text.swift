import Foundation

extension NSRegularExpression {
    func matches(in text: String) -> [NSTextCheckingResult] {
        matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }
    func has(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }
}

extension String {
    var lowerCaseOnly: Bool { self == lowercased() && self != uppercased() }
    var upperCaseOnly: Bool { self == uppercased() && self != lowercased() }
    var titleCaseOnly: Bool {
        var cap = true
        var letter = false
        for ch in self {
            if ch.isUppercase {
                if !cap { return false }
                letter = true
                cap = false
            } else if ch.isLowercase {
                if cap { return false }
                cap = false
            } else {
                cap = true
            }
        }
        return letter
    }
    func withCase(of original: String) -> String {
        if original.upperCaseOnly && original.count > 1 { return uppercased() }
        if original.titleCaseOnly || original.first?.isUppercase == true {
            return prefix(1).uppercased() + dropFirst()
        }
        return self
    }
    func withoutSuffix(from chars: Set<Character>) -> String {
        var t = self[...]
        while let ch = t.last, chars.contains(ch) { t = t.dropLast() }
        return String(t)
    }
    var simpleWords: [String] {
        let ns = self as NSString
        return Pattern.words.matches(in: self).map { ns.substring(with: $0.range).lowercased() }
    }
}

struct Change {
    let range: NSRange
    let replacement: String
    init(_ range: NSRange, _ replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

struct Token {
    let range: NSRange, text: String, low: String
    var start: Int { range.location }
    var end: Int { range.upperBound }
    init(_ range: NSRange, _ source: NSString) {
        self.range = range
        text = source.substring(with: range)
        low = text.lowercased()
    }
}

struct TextBlock {
    let value: String, ns: NSString, locked: [NSRange]
    var length: Int { ns.length }
    init(_ text: String, extra: [NSRange] = []) {
        value = text
        ns = text as NSString
        var ranges = extra
        for pattern in [
            Pattern.lock, Pattern.url, Pattern.command, Pattern.syntax, Pattern.source, Pattern.pathlike,
            Pattern.combining,
        ] {
            ranges.append(contentsOf: pattern.matches(in: text).map(\.range))
        }
        locked = ranges.sorted { $0.location < $1.location }
    }
    func free(_ range: NSRange) -> Bool {
        for lock in locked {
            if lock.location >= range.upperBound { break }
            if lock.upperBound > range.location { return false }
        }
        return true
    }
    func part(_ a: Int, _ b: Int) -> String { ns.substring(with: NSRange(location: a, length: b - a)) }
    func tokens(_ expression: NSRegularExpression = Pattern.basic) -> [Token] {
        expression.matches(in: value).map { Token($0.range, ns) }
    }
    func segments(_ protected: Set<String>) -> [[Token]] {
        var segments = [[Token]]()
        var current = [Token]()
        for token in tokens() {
            if let prev = current.last {
                let gap = part(prev.end, token.start)
                if (gap != " " && gap != ", ") || script(prev.low) != script(token.low) {
                    if current.count >= 2 { segments.append(current) }
                    current = []
                }
            }
            if !free(token.range) || script(token.low) == nil || protected.contains(token.low) {
                if current.count >= 2 { segments.append(current) }
                current = []
            } else {
                current.append(token)
            }
        }
        if current.count >= 2 { segments.append(current) }
        return segments
    }
    func context(_ token: Token, left: Int, right: Int) -> ([String], [String]) {
        let before =
            part(max(0, token.start - 200), token.start).split(
                separator: "\n", omittingEmptySubsequences: false
            ).last ?? ""
        let after =
            part(token.end, min(length, token.end + 130)).split(
                separator: "\n", omittingEmptySubsequences: false
            ).first ?? ""
        return (Array(String(before).simpleWords.suffix(left)), Array(String(after).simpleWords.prefix(right)))
    }
    func applying(_ edits: [Change]) -> (text: String, protected: [NSRange]) {
        if edits.isEmpty { return (value, []) }
        var out = ""
        var cursor = 0
        var shift = 0
        var spans = [NSRange]()
        for change in edits.sorted(by: { $0.range.location < $1.range.location }) {
            let r = change.range
            guard cursor <= r.location && r.upperBound <= length else { return (value, []) }
            let count = change.replacement.utf16.count
            out += part(cursor, r.location)
            out += change.replacement
            spans.append(NSRange(location: r.location + shift, length: count))
            cursor = r.upperBound
            shift += count - r.length
        }
        out += part(cursor, length)
        return (out, spans)
    }
}
