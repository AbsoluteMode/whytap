import Foundation

/// One bounded edit in a finished word. The tap never waits for a spell
/// service, calls AppKit or scans the dictionary.
// WHY: docs/decisions/2026-12-26-switch-writing.md
enum LayoutSpelling {
    /// Some common mistakes are frequent enough to be in the corpus.
    /// Never override a real word just because its neighbour is more common.
    private static let slips = [
        "teh": "the", "hte": "the", "adn": "and", "taht": "that", "thier": "their",
        "jsut": "just", "waht": "what", "dont": "don't",
        "recieve": "receive", "becuase": "because", "beacuse": "because", "tahnks": "thanks",
        "thnak": "thank", "woudl": "would", "shoudl": "should", "coudl": "could",
        "plese": "please", "helllo": "hello", "yuo": "you", "tihs": "this", "tge": "the",
        "wrod": "word", "wrok": "work", "iwll": "will", "plaese": "please", "plase": "please",
        "writting": "writing", "comunication": "communication", "adress": "address",
        "seperate": "separate", "untill": "until", "occured": "occurred", "realy": "really",
        "enviroment": "environment", "goverment": "government", "accomodate": "accommodate",
        "noone": "no one", "actualy": "actually", "neccessary": "necessary", "necesary": "necessary",
        "reccomend": "recommend", "probabaly": "probably",
        "tommorow": "tomorrow", "tomorow": "tomorrow", "definately": "definitely",
        "пожалуста": "пожалуйста", "пожалуйсто": "пожалуйста", "спосибо": "спасибо",
        "превет": "привет", "привнт": "привет", "првет": "привет", "приветт": "привет",
        "приет": "привет", "пивет": "привет", "пршу": "прошу",
        "здарвствуйте": "здравствуйте", "здраствуйте": "здравствуйте",
        "сейчяс": "сейчас", "потмоу": "потому", "чтбы": "чтобы", "кка": "как",
        "вобще": "вообще", "кстате": "кстати", "вобщем": "в общем",
        "незнаю": "не знаю", "вообщем": "в общем", "немогу": "не могу", "нехочу": "не хочу",
        "небуду": "не буду", "ненадо": "не надо", "нинадо": "не надо", "ниразу": "ни разу",
        "ниодин": "ни один", "ниодна": "ни одна", "ниодно": "ни одно", "ниодного": "ни одного",
        "ниодной": "ни одной", "ниодному": "ни одному", "ниодну": "ни одну",
        "слушайно": "случайно", "здраствуй": "здравствуй", "чуствую": "чувствую",
        "сегодян": "сегодня", "севодня": "сегодня", "проблемма": "проблема", "правельно": "правильно",
        "пожалуйтса": "пожалуйста", "пердложение": "предложение", "опечтка": "опечатка", "опечатак": "опечатка",
    ]

    static func isCommonSlip(_ token: String) -> Bool {
        let key = token.prefix(while: \.isLetter).lowercased()
        return slips[key] != nil || particles[key] != nil
    }

    /// Decide the hyphen before considering spaces. A bare conjunction
    /// «либо» and the ending in «будто» are not indefinite pronouns.
    private static let particles: [String: String] = {
        let bases = ["кто", "кого", "кому", "кем", "ком", "что", "чего", "чему", "чем", "чём",
                     "какой", "какая", "какое", "какие", "какого", "какую", "какому", "каким", "каком",
                     "каких", "какими", "чей", "чья", "чьё", "чьи", "где", "куда", "откуда", "когда",
                     "как", "почему", "зачем", "сколько"]
        var results: [String: String] = [:]
        for base in bases {
            for suffix in ["нибудь", "либо", "то"] { results[base + suffix] = base + "-" + suffix }
        }
        for base in ["кто", "кого", "кому", "кем", "что", "чего", "чему", "чем", "где", "куда", "как",
                     "когда", "какой", "какая", "какое", "какие", "какую", "какого", "каких"] {
            results["кое" + base] = "кое-" + base
        }
        return results
    }()

    /// Inserting one space must explain the entire token. A valid word
    /// always wins. Don't guess between similarly frequent readings such
    /// as "number seven" and "numbers even".
    /// WHY: docs/decisions/2026-12-26-switch-writing.md
    static func missingSpace(_ word: String, model: LayoutLanguageModel) -> (String, String)? {
        let n = word.count
        let limit = LayoutLanguageModel.maxFragmentLength
        guard (5...2 * limit).contains(n), word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let lower = word.lowercased()
        guard !model.acceptsSpelling(lower), !model.protectsInput(lower), particles[lower] == nil else { return nil }
        // The first letter can be a preposition. Deleting the next
        // letter instead can change the speaker's meaning («с тобой»).
        if model.russianForms != nil, lower.first == "с",
           ["тобой", "вами", "нами", "ними"].contains(lower.dropFirst()) {
            return (String(word.prefix(1)), String(lower.dropFirst()))
        }
        let firstPerson = lower.first == "я" && (lower.last == "у" || lower.last == "ю")
        guard n >= 6 || firstPerson else { return nil }
        var best: (left: String, right: String, a: Float, b: Float)?
        var top = -Float.infinity, next = -Float.infinity
        for i in max(firstPerson ? 1 : 2, n - limit)...min(limit, n - 2) {
            let left = String(lower.prefix(i))
            guard let a = model.words[left] else { continue }
            let right = String(lower.dropFirst(i))
            guard let b = model.words[right] else { continue }
            if a + b > top {
                next = top
                top = a + b
                best = (left, right, a, b)
            } else {
                next = max(next, a + b)
            }
        }
        guard let (left, right, a, b) = best, top - next >= 1, left != right,
              min(a, b) >= -5.9, max(a, b) >= -4.35, right.count >= 3,
              !hasLongRepeat(Array(lower)), left != "кое", right != "нибудь", right != "либо" else { return nil }
        // A pair of known words can also be a name or an inflected
        // compound. Require independent word use and a better explanation
        // of the letters at the boundary. English compounds need stronger
        // evidence than ordinary Russian question and pronoun phrases.
        let start = model.standaloneScore(left, frequency: a, prefix: true)
        let end = model.standaloneScore(right, frequency: b, prefix: false)
        let gain = model.spelling(left) + model.spelling(right) - model.spelling(lower)
        if model.script == .latin {
            // The base verb can be in the dictionary without its third
            // person form. Splitting "outruns" into "out runs" loses it.
            if lower.hasSuffix("s"), model.knows(String(lower.dropLast())) { return nil }
            guard left.count >= 3, min(a, b) >= -4.6, max(a, b) >= -3.8,
                  max(a, b) >= -3.35 || gain >= 1, !model.knows(lower + "s") else { return nil }
            if ["hello", "thank", "thanks"].contains(left) {
                guard b >= -3.5, end >= 0.5, gain >= -1 else { return nil }
            } else {
                guard min(start, end) >= 0.3, word.first?.isUppercase != true || start + end >= 3.5,
                      start + end >= 3.5 || (max(a, b) >= -2.75 && start + end >= 1.5),
                      gain >= 0.25 || (n > 6 && top >= -6.8 && gain >= -1) else { return nil }
            }
        } else if left == "я" {
            // For a rarer form, look for its matching second person
            // ("пишу" / "пишешь"). Leave names like "Язону" intact.
            guard firstPerson, b >= -5, end >= -0.25, gain >= -1,
                  b >= -4.6 || model.knows(String(right.dropLast()) + "ешь") else { return nil }
        } else if left == "не" {
            // Negation often belongs to the word. Only separate it before
            // common verb forms, never by the prefix alone.
            let present = ["ет", "ёт", "ит", "ешь", "ишь", "ется", "ётся", "ится", "ают", "уют",
                           "аю", "ешься", "ишься"].contains(where: right.hasSuffix)
            let other = ["ть", "ться", "ал", "ел", "ил", "ала", "ела", "ила", "али", "ели", "или",
                         "ался", "ился", "алась", "илась", "ались", "ились"].contains(where: right.hasSuffix)
            guard gain >= -2, (present && right.count >= 5 && b >= -4.6)
                    || (other && b >= -4.9 && model.russianForms?.canSuggest(right) == true) else { return nil }
        } else if ["ты", "мы", "он", "она", "они", "ну", "это", "как", "что", "где", "почему", "когда",
                   "если", "привет", "мне", "всем", "очень", "будет", "может", "нужно",
                   "можно", "сложно", "надо"].contains(left) {
            guard b >= -4.6, end >= -0.25, gain >= -1.3 else { return nil }
        } else {
            // A thousandfold improvement across the boundary can also
            // explain a rarer second word after a common first word.
            let strong = gain >= 3 && a >= -4.35 && min(start, end) >= 0 && start + end >= 0.8
            let independent = min(start, end) >= 0.3 && start + end >= 2.8 && (max(a, b) >= -3.8 || start >= 2)
            let clearer = gain >= 0.5 || (top >= -8.6 && gain >= 0.2) || (top >= -7.5 && gain >= -0.45)
            guard left.count >= 3, strong || (independent && clearer) else { return nil }
        }
        return (String(word.prefix(left.count)), right)
    }

    /// Longer runs of one letter are usually intentional emphasis.
    private static func hasLongRepeat(_ letters: [Character]) -> Bool {
        for i in letters.indices.dropFirst(2) {
            if letters[i] == letters[i - 1] && letters[i] == letters[i - 2] { return true }
        }
        return false
    }

    static func corrected(_ word: String, model: LayoutLanguageModel, after previous: String? = nil) -> String? {
        guard (3...16).contains(word.count) else { return nil }
        let lower = word.lowercased()
        guard !model.protectsInput(lower) else { return nil }
        // "Noone" can be a surname. Only split the lowercase form.
        if lower == "noone", word != lower { return nil }
        // A late Shift release affects exactly the second character.
        // Leave initials, internal capitals and product names alone.
        if !word.dropFirst().allSatisfy(\.isLowercase) {
            guard word.count >= 4 || ["что", "как", "кто"].contains(lower),
                  word.prefix(2).allSatisfy(\.isUppercase), word.dropFirst(2).allSatisfy(\.isLowercase),
                  (model.words[lower] ?? -.infinity) >= -4.5, !["ipad", "ipod", "imac"].contains(lower)
            else { return nil }
            return String(word.prefix(1)) + lower.dropFirst()
        }
        if let fix = slips[lower] ?? particles[lower] {
            return word.first?.isUppercase == true ? fix.prefix(1).uppercased() + fix.dropFirst() : fix
        }
        // RusSpell includes generated spellings such as «интерсная».
        // Use it to corroborate repairs, without vetoing the primary
        // Russian dictionary's existing high-confidence correction.
        if model.script == .native || model.modernForms?.contains(lower) != true,
           let fix = inferred(lower, capitalized: word != lower, model: model, after: previous) {
            return word.first?.isUppercase == true ? fix.prefix(1).uppercased() + fix.dropFirst() : fix
        }
        return ContextualSpelling.correction(word, model: model, after: previous)
            ?? ContextualSpelling.distinctive(word, model: model)
    }

    private static func inferred(_ word: String, capitalized: Bool, model: LayoutLanguageModel,
                                 after previous: String?) -> String? {
        if word.count == 4, let forms = model.russianForms, !model.acceptsSpelling(word) {
            if let fixed = forms.orthographicRepair(word, model: model) { return fixed }
            guard !capitalized, !hasLongRepeat(Array(word)), model.rarestSequenceCount(in: word) == 0 else { return nil }
            return forms.correction(of: word, capitalized: false, rarest: 0, model: model)
        }
        guard word.count >= 5, (model.words[word] ?? -.infinity) < -5.5,
              model.russianForms?.contains(word) != true else { return nil }
        if let forms = model.russianForms, let repaired = forms.orthographicRepair(word, model: model) {
            return forms.hasCompetingInfinitive(word) ? nil : repaired
        }
        if !capitalized, !model.knows(word), !hasLongRepeat(Array(word)),
           let repaired = model.russianForms?.habitualRepair(word, model: model) { return repaired }
        guard !model.knows(word), !hasLongRepeat(Array(word)) else { return nil }
        let count = model.rarestSequenceCount(in: word)
        // A preceding word that predicts the dative gives extra evidence
        // for a substitution at the beginning of an unknown word.
        let dative = !capitalized && word.count >= 6 && word.hasSuffix("у")
            && previous.map { Self.dativeCues.contains($0.lowercased()) } == true
        func checked(_ candidate: String) -> String? {
            guard !dative, let forms = model.russianForms else { return candidate }
            // A repeated vowel can belong to two different stems.
            // A doubled consonant may be part of a name like «Маркку».
            if candidate.count < word.count {
                if capitalized && (model.words[candidate] ?? -.infinity) < -4.5 { return nil }
                if forms.hasCompoundBoundary(word, shortened: candidate) { return nil }
            }
            if capitalized { return candidate }
            return forms.disambiguate(candidate, for: word, model: model)
        }
        if count == 0 || dative || (model.script == .native && count <= 16),
           let common = match(word, model: model, unseen: count == 0, dative: dative) {
            // A unit or acronym such as kbps is weak evidence of a typo.
            if model.script == .latin, !common.contains(where: { "aeiouy".contains($0) }) { return nil }
            return checked(common)
        }
        return model.russianForms?.correction(of: word, capitalized: capitalized, rarest: count, model: model)
            .flatMap(checked)
    }

    private static let dativeCues: Set<String> = [
        "по", "этому", "тому", "такому", "какому", "любому", "каждому", "данному", "другому", "одному"
    ]

    private enum Change {
        case duplicate, swap, missing, initial, interior

        var bonus: Float {
            switch self {
            case .duplicate: return 0.85
            case .swap: return 1.1
            case .missing: return -0.15
            case .initial, .interior: return 0
            }
        }
    }

    private static func match(_ word: String, model: LayoutLanguageModel, unseen: Bool, dative: Bool) -> String? {
        var letters = Array(word)
        let n = letters.count
        var best: (word: String, score: Float, change: Change)?
        var runnerUp = -Float.infinity
        func consider(_ candidate: String, _ change: Change) {
            guard let frequency = model.words[candidate] else { return }
            let score = frequency + change.bonus
            if let winner = best, candidate == winner.word {
                if score > winner.score { best = (candidate, score, change) }
            } else if score > (best?.score ?? -Float.infinity) {
                runnerUp = best?.score ?? -Float.infinity
                best = (candidate, score, change)
            } else {
                runnerUp = max(runnerUp, score)
            }
        }

        if let forms = model.russianForms {
            // Retain the existing high-frequency vocabulary (including
            // familiar names). Other forms need stronger spelling evidence.
            var competing = -Float.infinity
            forms.candidates(for: word, includeProtected: true) { candidate, change, i in
                switch change {
                case .swap: consider(candidate, .swap)
                case .extra:
                    if letters[i] == letters[i - 1] { consider(candidate, .duplicate) }
                case .missing: consider(candidate, .missing)
                case .substitute:
                    if i == 0 {
                        if dative { consider(candidate, .initial) }
                    } else if n >= 7 && i < n - 2 {
                        consider(candidate, .interior)
                    } else if i >= n - 2, let frequency = model.words[candidate] {
                        // A different ending cannot win, but it can
                        // make a swap ambiguous.
                        competing = max(competing, frequency)
                    }
                }
            }
            if best?.change == .swap { runnerUp = max(runnerUp, competing) }
        } else {
            unindexedCandidates(&letters, model: model, dative: dative, consider: consider)
        }
        guard let best, best.score >= -4.5, best.score - runnerUp >= 1.0 else { return nil }
        // A missing dictionary entry is weak evidence in inflected text.
        // A rare adjective can be one vowel away from a common one. Demand
        // a large improvement in the letter sequences outside familiar slips.
        let gain = model.spelling(best.word) - model.spelling(word)
        let margin = best.score - runnerUp
        if best.change == .initial {
            return gain >= 1.5 && margin >= 1.5 ? best.word : nil
        }
        // A swap in a frequent word can leave all sequences familiar. Do
        // not guess between plausible endings ("сказла": сказал / сказала).
        if best.change == .swap, model.script == .native, best.score >= -2.9, margin >= 2, gain >= 0.9 {
            return best.word
        }
        if !unseen {
            // Low counts alone also occur in real inflections. Require a
            // clear missing letter, not a substitution, deletion or ending.
            return best.change == .missing && margin >= 1.5 && gain >= 1.3 ? best.word : nil
        }
        // A candidate with a missing letter restored has one additional
        // log probability in the sum. Account for that extra term.
        let clear = best.score >= -4 && margin >= 2
        let threshold: Float
        if best.word.count > n {
            threshold = clear ? 0.75 : 1
        } else {
            threshold = clear ? 2.2 : (n == 5 ? 2.7 : 2.4)
        }
        guard gain >= threshold else { return nil }
        return best.word
    }

    // English and installations without a readable Russian form index.
    private static func unindexedCandidates(_ letters: inout [Character], model: LayoutLanguageModel,
                                            dative: Bool, consider: (String, Change) -> Void) {
        let n = letters.count
        let word = String(letters)
        // Swaps keep every character. Prefer that evidence over guessing
        // a missing letter, especially for shorter words.
        for i in 1..<n {
            if letters[i] == letters[i - 1] {
                let removed = letters.remove(at: i)
                consider(String(letters), .duplicate)
                letters.insert(removed, at: i)
            } else {
                letters.swapAt(i - 1, i)
                consider(String(letters), .swap)
                letters.swapAt(i - 1, i)
            }
        }
        // Keep the end of the word. Dropping or adding an ending silently
        // changes inflection. A short unknown is often a name or acronym.
        let alphabet = model.script == .latin ? "abcdefghijklmnopqrstuvwxyz" : "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
        if dative {
            for letter in alphabet where letter != letters[0] {
                consider(String(letter) + word.dropFirst(), .initial)
            }
        }
        for i in 1..<n {
            let original = letters[i]
            for letter in alphabet {
                if n >= 7, i < n - 2, letter != original {
                    letters[i] = letter
                    consider(String(letters), .interior)
                    letters[i] = original
                }
                letters.insert(letter, at: i)
                consider(String(letters), .missing)
                letters.remove(at: i)
            }
        }
    }
}
