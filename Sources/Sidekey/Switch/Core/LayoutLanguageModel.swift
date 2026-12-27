import Foundation

/// Which characters count as letters of a model's language.
public enum LayoutScript: String, Sendable {
    /// English: ASCII letters only.
    case latin
    /// Any other language of a pair: letters and combining marks outside ASCII.
    case native

    @inline(__always)
    public func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            guard self == .latin else { return false }
            let v = scalar.value | 0x20
            return v >= 97 && v <= 122
        }
        guard self == .native else { return false }
        if scalar.properties.isAlphabetic { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark: return true
        default: return false
        }
    }
}

/// Word frequencies plus a character n-gram model for words outside the list.
/// Layout scores depend on counts in the frequency file. The optional
/// spelling resources are used only when evaluating writing edits.
public struct LayoutLanguageModel: Sendable {
    public static let order = 4
    static let backoff: Float = -0.4  // log10(0.4), "stupid backoff"

    public private(set) var script: LayoutScript
    public private(set) var totalTokens: Double = 1
    public private(set) var unknownLog: Float = -2
    var words: [String: Float] = [:]
    /// Optional spelling evidence. Never contributes to layout scores.
    private(set) var russianForms: SpellingWordForms?
    private(set) var modernForms: SpellingWordForms?
    private(set) var spellingContext: SpellingContext?
    private(set) var spellingRanker: SpellingRanker?
    public var hasSpellingRanker: Bool { spellingRanker != nil }
    private var pairs: [String: UInt16] = [:]
    var grams: [String: Float] = [:]     // n-gram -> count
    var contexts: [String: Float] = [:]  // n-gram minus its last character -> count
    var alphabet: Float = 40

    /// How often a standalone word also starts or ends a longer dictionary
    /// word. Keep only matching fragments. Build this with the model, off
    /// the keyboard thread, so testing a boundary needs just two lookups.
    static let maxFragmentLength = 15
    private struct Extensions {
        var prefix: Float = 0
        var suffix: Float = 0
    }
    private var extensions: [String: Extensions] = [:]

    func standaloneScore(_ word: String, frequency: Float, prefix: Bool) -> Float {
        let longer = extensions[word]
        let count = prefix ? longer?.prefix : longer?.suffix
        return frequency + log10(Float(totalTokens) / (5 + (count ?? 0)))
    }

    public var wordCount: Int { words.count }
    public var gramCount: Int { grams.count }

    /// log10 probability of a lowercased word.
    public func score(word: String) -> Float {
        if let known = words[word] { return known }
        return unknownLog + spelling(word)
    }

    public func knows(_ word: String) -> Bool { words[word] != nil }

    // Technical terms can resemble a word on the Russian keys.
    private static let englishTerms: Set<String> = ["kbd", "dlsym", "dsym"]

    /// Real English terms that sit one key away from a common word. The
    /// spelling pass leaves them alone. The layout decision ignores this
    /// list: "ofc" and "ble" also print «щас» and «иду».
    // WHY: docs/decisions/2026-12-27-type-helper-measured-rules.md
    private static let englishJargon = Set("""
        abt args arn arns asic asics ble bool bools buf bufs cron crons exif func funcs guid guids hdr hodl hodler
        knick knicks lool lut luts memoize memoized memoizes merc mercs noped odf ofc orm orms parens pico repl repls
        roas sed smrt ssid ssids stans toml tsx uint uints vite wss yeet
        okey dokey wheee talkin frackin subdevelopment realzies hodlers vbucks wetworks fecking
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A word that also stays in the layout it was typed in.
    func keepsLayout(_ word: String) -> Bool {
        script == .native ? RussianProtectedWords.forms.contains(word) : Self.englishTerms.contains(word)
    }

    /// A word the spelling pass neither changes nor suggests.
    func protectsInput(_ word: String) -> Bool {
        keepsLayout(word) || (script == .latin && Self.englishJargon.contains(word))
    }

    func acceptsSpelling(_ word: String) -> Bool {
        knows(word) || russianForms?.contains(word) == true || modernForms?.contains(word) == true || keepsLayout(word)
    }

    func pairCount(_ left: String, _ right: String) -> Int {
        Int(pairs[left + " " + right] ?? 0)
    }

    // Optional, precomputed word bigrams. Never build or update them from
    // keystrokes. A truncated or wrong-language table supplies no evidence.
    private static func readPairs(_ text: String, script: LayoutScript) -> [String: UInt16] {
        guard text.utf8.count <= 8_000_000 else { return [:] }
        let rows = text.split(separator: "\n")
        let language = script == .latin ? "en" : "ru"
        guard rows.count <= 100_001, rows.first == "WP1\t\(language)\t\(rows.count - 1)" else { return [:] }
        var pairs = [String: UInt16](minimumCapacity: rows.count)
        for row in rows.dropFirst() {
            guard let tab = row.firstIndex(of: "\t"), let count = UInt16(row[row.index(after: tab)...]), count > 0,
                  row[..<tab].contains(" "), pairs.updateValue(count, forKey: String(row[..<tab])) == nil
            else { return [:] }
        }
        return pairs
    }

    /// Missing from the word list does not mean misspelled. A common
    /// ending on a rare stem can still consist entirely of familiar grams.
    func rarestSequenceCount(in word: String) -> Float {
        let padded = Array(String(repeating: "^", count: Self.order - 1) + word + "$")
        var minimum = Float.infinity
        for end in Self.order...padded.count {
            guard let count = grams[String(padded[(end - Self.order)..<end])] else { return 0 }
            minimum = min(minimum, count)
        }
        return minimum
    }

    /// log10 probability of the letter sequence under the n-gram model.
    public func spelling(_ word: String) -> Float {
        let padded = Array(String(repeating: "^", count: Self.order - 1) + word + "$")
        var total: Float = 0
        for end in (Self.order - 1)..<padded.count {
            var penalty: Float = 0
            var found = false
            for length in stride(from: Self.order, through: 2, by: -1) {
                let gram = String(padded[(end - length + 1)...end])
                if let count = grams[gram], let context = contexts[String(gram.dropLast())] {
                    total += penalty + log10(count / context)
                    found = true
                    break
                }
                penalty += Self.backoff
            }
            if !found { total += penalty - log10(alphabet * 50) }
        }
        return total
    }

    // MARK: File format (TSV): "T total unknown alphabet", "W word count", "G gram count".

    public init(script: LayoutScript) { self.script = script }

    public init(contentsOf url: URL, russianForms: Data? = nil, modernForms: Data? = nil, pairs: String? = nil,
                context: Data? = nil, ranker: Data? = nil) throws {
        self.init(tsv: try String(contentsOf: url, encoding: .utf8), russianForms: russianForms,
                  modernForms: modernForms, pairs: pairs, context: context, ranker: ranker)
    }

    public init(tsv text: String, russianForms: Data? = nil, modernForms: Data? = nil, pairs: String? = nil,
                context: Data? = nil, ranker: Data? = nil) {
        var script = LayoutScript.native
        var total = 1.0
        var counts: [(Substring, Double)] = []
        var model = LayoutLanguageModel(script: .native)
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            switch parts[0] {
            case "T":
                script = LayoutScript(rawValue: String(parts[1])) ?? .native
                total = Double(parts[2]) ?? 1
                if parts.count >= 5 {
                    model.unknownLog = Float(log10(max(Double(parts[3]) ?? 1, 1) / total))
                    model.alphabet = Float(parts[4]) ?? 40
                }
            case "W": counts.append((parts[1], Double(parts[2]) ?? 1))
            case "G": model.addGram(String(parts[1]), count: Float(parts[2]) ?? 1)
            default: break
            }
        }
        for (word, count) in counts { model.words[String(word)] = Float(log10(count / total)) }
        for (word, count) in counts {
            let length = min(Self.maxFragmentLength, word.count - 1)
            guard length >= 3 else { continue }
            var head = word.prefix(length), tail = word.suffix(length)
            for _ in 3...length {
                let first = String(head), last = String(tail)
                if model.knows(first) { model.extensions[first, default: Extensions()].prefix += Float(count) }
                if model.knows(last) { model.extensions[last, default: Extensions()].suffix += Float(count) }
                head.removeLast()
                tail.removeFirst()
            }
        }
        model.totalTokens = total
        model.script = script
        if let modernForms {
            model.modernForms = SpellingWordForms(modernForms, script: script)
            if model.modernForms != nil, let pairs {
                model.pairs = Self.readPairs(pairs, script: script)
            }
            if model.modernForms != nil, let context {
                model.spellingContext = SpellingContext(context, script: script, vocabulary: counts)
            }
        }
        if script == .native, let russianForms {
            model.russianForms = SpellingWordForms(russianForms)
            _ = RussianProtectedWords.forms // Prepare off the keyboard thread.
        }
        if let ranker, model.spellingContext != nil, !model.pairs.isEmpty, script == .latin || model.russianForms != nil {
            model.spellingRanker = SpellingRanker(ranker, script: script)
        }
        self = model
    }

    mutating func addGram(_ gram: String, count: Float) {
        grams[gram] = count
        contexts[String(gram.dropLast()), default: 0] += count
    }
}

/// Builds a model file from plain text, one sentence per line.
public struct LayoutModelBuilder {
    public var script: LayoutScript
    public var maxWords = 100_000
    public var minWordCount = 3
    public var minGramCount: Float = 2
    public private(set) var counts: [String: Int] = [:]
    public private(set) var tokens = 0

    public init(script: LayoutScript) { self.script = script }

    /// Lowercased words of a line made only of this script's letters. A word
    /// that touches a letter of the other script is dropped whole.
    public static func words(in line: String, script: LayoutScript) -> [String] {
        let other: LayoutScript = script == .latin ? .native : .latin
        let scalars = Array(line.unicodeScalars)
        var result: [String] = []
        var current = String.UnicodeScalarView()
        var foreign = false
        func flush() {
            if !current.isEmpty && !foreign { result.append(String(current).lowercased()) }
            current.removeAll(keepingCapacity: true)
            foreign = false
        }
        for (i, scalar) in scalars.enumerated() {
            if script.isLetter(scalar) {
                current.append(scalar)
            } else if other.isLetter(scalar) {
                foreign = true
                if current.isEmpty { current.append(scalar) }
            } else if scalar == "'", !current.isEmpty, i + 1 < scalars.count, script.isLetter(scalars[i + 1]) {
                current.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    public mutating func add(line: String) {
        for word in Self.words(in: line, script: script) {
            counts[word, default: 0] += 1
            tokens += 1
        }
    }

    public func serialized() -> String {
        let kept = counts.filter { $0.value >= minWordCount }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(maxWords)
        let known = kept.reduce(0) { $0 + $1.value }
        var grams: [String: Float] = [:]
        var letters: Set<Character> = []
        // One vote per distinct word seen at least twice: the n-gram model
        // describes how words of the language are spelled, not which are common.
        for (word, count) in counts where count >= 2 {
            let padded = Array(String(repeating: "^", count: LayoutLanguageModel.order - 1) + word + "$")
            letters.formUnion(word)
            for end in (LayoutLanguageModel.order - 1)..<padded.count {
                for length in 2...LayoutLanguageModel.order {
                    grams[String(padded[(end - length + 1)...end]), default: 0] += 1
                }
            }
        }
        var out = "T\t\(script.rawValue)\t\(tokens)\t\(max(tokens - known, 1))\t\(letters.count)\n"
        for (word, count) in kept { out += "W\t\(word)\t\(count)\n" }
        for (gram, count) in grams.sorted(by: { $0.key < $1.key }) where count >= minGramCount {
            out += "G\t\(gram)\t\(Int(count))\n"
        }
        return out
    }
}
