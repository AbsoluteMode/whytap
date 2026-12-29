import AppKit
import NaturalLanguage

/// Is a word an ordinary dictionary word of its language?
@MainActor
protocol AdaptiveLexicon {
    func isKnownWord(_ word: String) -> Bool
}

/// The system spelling dictionaries of the languages the user speaks: the
/// take's own language, the Mac's preferred ones and English for terms. Local;
/// nothing leaves the Mac. Without a dictionary for the word's script the word
/// counts as known, so nothing is offered on a guess.
@MainActor
final class SystemAdaptiveLexicon: AdaptiveLexicon {
    private let checker = NSSpellChecker.shared
    private let latin: [String]
    private let other: [String]

    init(take text: String = "") {
        let spoken = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        let wanted = Set(([spoken].compactMap { $0 } + Locale.preferredLanguages + ["en"]).map { String($0.prefix(2)) })
        let languages = NSSpellChecker.shared.availableLanguages.filter { wanted.contains(String($0.prefix(2))) }
        let isLatin = { (id: String) in Locale.Language(identifier: id).maximalIdentifier.contains("Latn") }
        latin = languages.filter(isLatin)
        other = languages.filter { !isLatin($0) }
    }

    func isKnownWord(_ word: String) -> Bool {
        let languages = AdaptiveSound.script(of: word) == .latin ? latin : other
        return languages.isEmpty || languages.contains { language in
            checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                  inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }
}

/// Whether a correction sounds like what was heard. Deterministic.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
enum AdaptiveSound {
    enum Script { case latin, other, mixed, none }

    static func script(of text: String) -> Script {
        var latin = false, other = false
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            if scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value) { latin = true } else { other = true }
        }
        return latin ? (other ? .mixed : .latin) : (other ? .other : .none)
    }

    /// One script: only close spellings ("Петя" is not a misheard "Митя").
    /// Another script heard for a Latin name: written by ear it loses its
    /// vowels, so its consonants count, and spelled-out letters count as the
    /// abbreviation ("ю ай" is "UI").
    static func alike(_ heard: String, _ wanted: String) -> Bool {
        if spelledLetters(heard, wanted) { return true }
        let x = latin(heard), y = latin(wanted)
        guard !x.isEmpty, !y.isEmpty else { return false }
        let spelling = distance(x, y)
        let sx = skeleton(x), sy = skeleton(y)
        let consonants = sx.count >= 2 && sy.count >= 2 ? distance(sx, sy) : 1
        if script(of: heard) == script(of: wanted) { return spelling <= 0.34 || (consonants == 0 && spelling <= 0.5) }
        return spelling <= 0.5 || consonants <= 0.34 || spelling + consonants <= 1
    }

    /// A recognizer can miss the initial sound or collapse vowels inside a
    /// name. Only used for a novel word before an unchanged initialism.
    /// A single letter inserted elsewhere or a transposition is too ambiguous.
    static func expandedName(_ heard: String, _ wanted: String) -> Bool {
        guard script(of: heard) == script(of: wanted), heard.allSatisfy(\.isLetter),
              wanted.allSatisfy(\.isLetter), wanted.count > heard.count else { return false }
        let a = latin(heard), b = latin(wanted)
        let consonants = skeleton(a)
        if wanted.count == heard.count + 1 {
            return b.hasSuffix(a) && consonants.count >= 2 && skeleton(b).count >= 3 && distance(a, b) <= 0.34
        }
        return consonants.count >= 3 && consonants == skeleton(b) && distance(a, b) <= 0.5
    }

    /// 0 is the same sound; for choosing between phrases that are `alike`.
    static func closeness(_ heard: String, _ wanted: String) -> Double {
        if spelledLetters(heard, wanted) { return 0 }
        return distance(latin(heard), latin(wanted)) + distance(skeleton(latin(heard)), skeleton(latin(wanted)))
    }

    /// An abbreviation said letter by letter, in any language: as many short
    /// words as it has letters ("эл эл эм", LLM).
    static func spelledLetters(_ heard: String, _ wanted: String) -> Bool {
        let words = heard.split(whereSeparator: \.isWhitespace)
        return (2...6).contains(wanted.count) && wanted.allSatisfy { $0.isUppercase && $0.isASCII }
            && words.count == wanted.count && words.allSatisfy { $0.count <= 4 }
    }

    /// The consonants of a word, voiced and voiceless pairs as one sound:
    /// Russian spelling of a heard name keeps them and swaps voicing.
    static func skeleton(_ latin: String) -> String {
        var s = latin
        // "Дж" transliterates to "dz" once the caron is folded away.
        for (from, to) in [("dzh", "j"), ("dz", "j"), ("ph", "f"), ("ck", "k"), ("qu", "kv"), ("x", "ks"),
                           ("c", "k"), ("q", "k"), ("w", "v"), ("j", "dj"), ("h", "")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        let voiceless: [Character: Character] = ["b": "p", "d": "t", "g": "k", "v": "f", "z": "s"]
        var out = ""
        for raw in s where !"aeiouy'".contains(raw) {
            let ch = voiceless[raw] ?? raw
            if out.last != ch { out.append(ch) }
        }
        return out
    }

    private static func latin(_ text: String) -> String {
        // "й" is a vowel glide here ("бейс" is "base"), not the English "j".
        let glided = text.lowercased().replacingOccurrences(of: "й", with: "и")
        let latin = glided.applyingTransform(.toLatin, reverse: false) ?? glided
        let folded = latin.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static func distance(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 1 }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + [Int](repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return Double(previous[y.count]) / Double(max(x.count, y.count))
    }
}
