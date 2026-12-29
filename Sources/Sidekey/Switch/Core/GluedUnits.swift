import Foundation

/// A unit typed straight after a number: "4pm", "4:30pm", "10кг", "5го".
/// The digits are the same in both layouts, so the letters alone decide.
// WHY: docs/decisions/2026-12-29-switch-mixed-lines.md
enum GluedUnits {
    enum Evidence: Equatable {
        /// A unit in the other layout and none on screen: enough alone.
        case certain
        /// None on screen, but a single letter could be a label as well.
        case neighbours
        /// A unit both ways ("5in" and "5шт" are the same keys). It turns
        /// only after a word that turns: in "100р iphone" typed on Russian
        /// keys the price was meant.
        case ambiguous
    }

    struct Reading: Equatable {
        /// The token with its unit in the other layout.
        let text: String
        let evidence: Evidence
    }

    /// Single letters are listed only where the other key is never a label:
    /// "ь" and "ы" start no Russian word, but "5з" can be a school class.
    private static let latin: Set<String> = [
        "am", "pm", "m", "s", "ms", "sec", "min", "mins", "hr", "hrs", "yo", "yrs", "th", "nd",
        "kb", "mb", "gb", "tb", "kg", "mg", "km", "cm", "mm", "ml", "ft", "lb", "lbs", "px", "pt", "fps", "hz", "khz", "mhz", "ghz",
        "mph", "kwh", "usd", "eur",
    ]
    private static let russian: Set<String> = [
        "го", "му", "ом", "ый", "ой", "ая", "ое", "ых", "ми", "ти", "й", "я",
        "кг", "гр", "км", "см", "мм", "мл", "мин", "сек", "час", "лет", "руб", "тыс", "млн", "млрд", "квт",
    ]
    /// Read as they stand after a number, though too short or too ambiguous
    /// to turn anything into: "5in" and "5шт" are the same keys.
    private static let latinOnScreen = latin.union([
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "k", "l", "n", "p", "r", "t", "u", "v", "w", "x", "y", "in", "st", "rd", "sq",
    ])
    private static let russianOnScreen = russian.union([
        "а", "б", "в", "г", "д", "е", "ж", "з", "к", "л", "м", "н", "п", "р", "с", "т", "х", "ч", "ю",
        "шт", "ые", "кв", "вт", "гб", "мб", "кб", "тб", "га", "дн",
    ])
    private static let separators: Set<Character> = [":", ".", ","]
    private static let marks: Set<Character> = [".", ",", "!", "?", "…"]
    /// Keys that print a letter in the Russian layout and next to never
    /// touch a word in English.
    private static let rareMarks: Set<Character> = ["[", "]", ";", "`"]

    /// Nil when the token is not a number with a unit in the other layout.
    static func reading(of shown: String, other: String, toLatin: Bool) -> Reading? {
        let from = Array(shown), to = Array(other)
        guard from.count == to.count, from.count <= 16, let first = from.first, isDigit(first) else { return nil }
        // The number, with "4:30" and "4.5" whichever layout printed the mark.
        var text: [Character] = []
        var index = 0
        while index < from.count {
            if isDigit(from[index]), from[index] == to[index] {
                text.append(from[index])
            } else if index + 1 < from.count, isDigit(from[index + 1]), from[index + 1] == to[index + 1],
                      let mark = [from[index], to[index]].first(where: separators.contains) {
                text.append(mark)
            } else {
                break
            }
            index += 1
        }
        guard index < from.count else { return nil }
        let (units, loose, readable) = toLatin
            ? (latin, latinOnScreen, russianOnScreen) : (russian, russianOnScreen, latinOnScreen)
        // Try the whole rest first: in "100he," the comma key is the last
        // letter of «руб». Then leave punctuation at the end as punctuation.
        var end = from.count
        while true {
            let typed = String(from[index..<end]), unit = String(to[index..<end])
            let letters = typed.filter { !rareMarks.contains($0) && !marks.contains($0) }.lowercased()
            if loose.contains(unit.lowercased()), !letters.isEmpty, letters.allSatisfy(\.isLetter) {
                var tail: [Character] = []
                for position in end..<from.count {
                    guard let mark = [from[position], to[position]].first(where: marks.contains) else { return nil }
                    tail.append(mark)
                }
                // "2пи" is a number too, and "1Q" a quarter of a year.
                let onScreen = readable.contains(typed.lowercased()) || (toLatin && shown.lowercased() == "2пи")
                    || (typed.count == 1 && typed != typed.lowercased())
                let alone = units.contains(unit.lowercased())
                return Reading(text: String(text) + unit + String(tail),
                               evidence: onScreen ? .ambiguous : alone ? .certain : .neighbours)
            }
            // A unit on screen keeps its last letter: "5гб" is not "5u,".
            guard end - 1 > index, !readable.contains(typed.lowercased()),
                  marks.contains(from[end - 1]) || marks.contains(to[end - 1]) else { return nil }
            end -= 1
        }
    }

    private static func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
}
