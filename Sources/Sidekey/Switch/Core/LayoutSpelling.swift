import Foundation

/// One bounded edit in a finished word. The tap never waits for a spell
/// service, calls AppKit or scans the dictionary.
// WHY: docs/decisions/2026-12-26-switch-writing.md
enum LayoutSpelling {
    /// Some common mistakes are frequent enough to be in the corpus.
    /// Never override a real word just because its neighbour is more common.
    private static let slips = [
        "teh": "the", "hte": "the", "adn": "and", "taht": "that", "thier": "their",
        "recieve": "receive", "becuase": "because", "beacuse": "because", "tahnks": "thanks",
        "thnak": "thank", "woudl": "would", "shoudl": "should", "coudl": "could",
        "plese": "please", "helllo": "hello", "yuo": "you", "tihs": "this", "tge": "the",
        "wrod": "word", "wrok": "work", "iwll": "will", "plaese": "please", "plase": "please",
        "writting": "writing", "comunication": "communication", "adress": "address",
        "tommorow": "tomorrow", "tomorow": "tomorrow", "definately": "definitely",
        "пожалуста": "пожалуйста", "пожалуйсто": "пожалуйста", "спосибо": "спасибо",
        "превет": "привет", "привнт": "привет", "првет": "привет", "приветт": "привет",
        "приет": "привет", "здарвствуйте": "здравствуйте", "здраствуйте": "здравствуйте",
        "сейчяс": "сейчас", "потмоу": "потому", "чтбы": "чтобы", "кка": "как",
        "слушайно": "случайно", "здраствуй": "здравствуй", "чуствую": "чувствую",
        "сегодян": "сегодня", "севодня": "сегодня", "проблемма": "проблема", "правельно": "правильно",
        "пожалуйтса": "пожалуйста", "пердложение": "предложение", "опечтка": "опечатка", "опечатак": "опечатка",
    ]

    static func corrected(_ word: String, model: LayoutLanguageModel) -> String? {
        guard (3...16).contains(word.count), word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let lower = word.lowercased()
        let fix: String
        if let known = slips[lower] {
            fix = known
        } else {
            guard !model.knows(lower), lower.count >= 5, model.hasUnseenSequence(in: lower),
                  let match = match(lower, model: model) else { return nil }
            fix = match
        }
        return word.first?.isUppercase == true ? fix.prefix(1).uppercased() + fix.dropFirst() : fix
    }

    private static func match(_ word: String, model: LayoutLanguageModel) -> String? {
        var letters = Array(word)
        let n = letters.count
        // Keep intentional emphasis. Two of the same letter can be one
        // accidental repeat. Longer runs are usually deliberate.
        for i in 2..<n where letters[i] == letters[i - 1] && letters[i] == letters[i - 2] { return nil }
        var best: (word: String, score: Float)?
        var runnerUp = -Float.infinity
        func consider(_ candidate: String, bonus: Float) {
            guard let frequency = model.words[candidate] else { return }
            let score = frequency + bonus
            if let winner = best, candidate == winner.word {
                if score > winner.score { best = (candidate, score) }
            } else if score > (best?.score ?? -Float.infinity) {
                runnerUp = best?.score ?? -Float.infinity
                best = (candidate, score)
            } else {
                runnerUp = max(runnerUp, score)
            }
        }

        // Swaps keep every character. Prefer that evidence over guessing
        // a missing letter, especially for shorter words.
        for i in 1..<n {
            if letters[i] == letters[i - 1] {
                let removed = letters.remove(at: i)
                consider(String(letters), bonus: 0.85)
                letters.insert(removed, at: i)
            } else {
                letters.swapAt(i - 1, i)
                consider(String(letters), bonus: 1.1)
                letters.swapAt(i - 1, i)
            }
        }
        // Guess only inside a word. Dropping or adding an ending silently
        // changes inflection. A short unknown is often a name or acronym.
        let alphabet = model.script == .latin ? "abcdefghijklmnopqrstuvwxyz" : "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
        for i in 1..<n {
            let original = letters[i]
            for letter in alphabet {
                if n >= 7, i < n - 2, letter != original {
                    letters[i] = letter
                    consider(String(letters), bonus: 0)
                    letters[i] = original
                }
                letters.insert(letter, at: i)
                consider(String(letters), bonus: -0.15)
                letters.remove(at: i)
            }
        }
        guard let best, best.score >= -4.5, best.score - runnerUp >= 1.0 else { return nil }
        // A missing dictionary entry is weak evidence in inflected text.
        // A rare adjective can be one vowel away from a common one. Demand
        // a large improvement in the letter sequences outside familiar slips.
        let gain = model.spelling(best.word) - model.spelling(word)
        // A candidate with a missing letter restored has one additional
        // log probability in the sum. Account for that extra term.
        let threshold: Float = best.word.count > n ? 1 : (n == 5 ? 2.7 : 2.4)
        guard gain >= threshold else { return nil }
        return best.word
    }
}
