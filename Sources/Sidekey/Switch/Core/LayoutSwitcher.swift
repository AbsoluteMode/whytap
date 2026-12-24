import Foundation

/// What the switcher asks the host to do: delete the last `deleteCount`
/// characters before the cursor, type `insert`, make `layout` the active one.
public struct LayoutReplacement: Equatable, Sendable {
    public let deleteCount: Int
    public let insert: String
    public let layout: Int
    /// The text that `deleteCount` removes, so the host can put it back.
    public let original: String
    /// Set when the last word was replaced on its own evidence and the words
    /// before it only came along: the last word as typed and as replaced. A
    /// first undo then returns only the words that came along.
    public let anchorOriginal: String?
    public let anchorInsert: String?
    /// The layout was not changed: only this token was retyped.
    public let staysInLayout: Bool
    /// The layout that was on before this replacement.
    public var previousLayout: Int { staysInLayout ? layout : 1 - layout }

    public init(deleteCount: Int, insert: String, layout: Int, original: String = "",
                anchorOriginal: String? = nil, anchorInsert: String? = nil, staysInLayout: Bool = false) {
        self.staysInLayout = staysInLayout
        self.deleteCount = deleteCount
        self.insert = insert
        self.layout = layout
        self.original = original
        self.anchorOriginal = anchorOriginal
        self.anchorInsert = anchorInsert
    }
}

/// The decision core for one pair of layouts (index 0 and 1), each with the
/// model of its language. Feed it key presses; at a word boundary it may
/// answer with a replacement. It holds only the last few words, never the
/// text of the field.
public final class LayoutSwitcher {
    public struct Config: Sendable {
        /// log10 advantage the other layout needs for one word on its own.
        public var wordThreshold: Float = 3
        /// Summed advantage needed for a run of words that each lean the other way.
        public var runThreshold: Float = 4
        /// Smallest advantage a word needs to join a run.
        public var joinThreshold: Float = 0.5
        /// Words with fewer letters never trigger alone, only inside a run...
        public var minSoloLetters = 4
        /// Letters a known word needs to be turned right after the layout
        /// changed, when what is on screen is no word.
        public var minChosenLetters = 3
        /// ...unless the other reading is a known word and its advantage
        /// reaches this.
        public var shortThreshold: Float = 3.5
        /// A word on screen at least this probable (log10) is an established
        /// word of its language ("шт", "ща"), not corpus noise ("еру"): then a
        /// short word needs `solidThreshold` instead, and Roman numerals do
        /// not apply.
        public var solidFloor: Float = -6.2
        public var solidThreshold: Float = 5
        /// With no word before it that confirms the active layout, a short
        /// word is judged by frequency alone: "lf" is a token of English
        /// forums, "да" is several hundred times more frequent.
        public var openThreshold: Float = 2.5
        /// Short everyday words that frequency alone would give away to a
        /// far more frequent word on the same keys ("ща" -> "of", "шт" ->
        /// "in"). As typed, lowercased; they keep `solidThreshold` always.
        public var kept: Set<String> = [
            "ща", "щас", "шт", "чё", "че", "чо", "шо", "мб", "хз", "кст", "спс", "пж", "плз", "нзч",
            "тк", "тд", "тп", "др", "гг", "лс", "дз", "эт", "ага", "угу", "хм", "эх", "ох", "ах", "ух",
        ]
        /// The opposite: keys whose other reading is an everyday one-word
        /// answer, though what they print is a token of the layout on screen
        /// ("jr" is the Russian "ок"). As typed, lowercased; turned alone
        /// while nothing typed confirms the layout on screen.
        public var favoured: Set<String> = ["jr"]
        /// The same for one letter ("b" -> "и"), where less can be known.
        public var singleThreshold: Float = 1.5
        /// Capitals of up to five letters turn into Latin only with this much.
        public var acronymThreshold: Float = 5
        /// A token that is pure punctuation on screen, or one letter in the
        /// other layout, adds at most this much to a run.
        public var weakTokenCap: Float = 1
        /// An unknown word is believed only if its spelling scores at least
        /// this per letter (log10).
        public var minSpelling: Float = -1.6
        /// After the switcher itself left a layout the person had been typing
        /// in, words that lean back to it get this much extra for the next
        /// `homeWindow` words: a short foreign insert is usually followed by
        /// the language of the sentence, often in short words ("и", "в").
        public var homeBonus: Float = 1.5
        public var homeWindow = 4
        /// Inside that window a known word of the home language needs only
        /// this advantage, whatever its length ("vs" -> "мы", "b" -> "и").
        public var homeThreshold: Float = 1.5
        /// How many words back a decision may reach.
        public var maxRun = 4

        public init() {}
    }

    struct Token {
        let presses: [LayoutKeyPress]
        let shown: String     // as typed, in the layout active at that moment
        let other: String     // the same keys in the other layout
        let advantage: Float  // how much better `other` reads; 0 for neutral tokens
        let neutral: Bool
        /// An established word of the active language as typed.
        let solid: Bool
    }

    public let layouts: [KeyboardLayout]
    public let models: [LayoutLanguageModel]
    public var config: Config
    public private(set) var active: Int
    private var current: [LayoutKeyPress] = []
    #if WHYTAP_OWNER_SWITCH_JOURNAL
    /// Read at a word boundary only. The session never exports individual keys.
    var ownerCompletedWord: String? { current.isEmpty ? nil : layouts[active].render(current) }
    #endif
    private var run: [Token] = []
    /// Words accepted in the active layout since it became active.
    private var streak = 0
    /// Words in a row that stayed and read as the active language better
    /// than as the other one: the layout is the person's real choice.
    private var confirmed = 0
    /// "a или b": 1 after one Latin letter was left as typed, 2 when the
    /// word after it was turned into the other language and took the layout
    /// along. One letter typed then is the second label, not a word.
    private var label = 0
    /// Set by `decide()` for a word that stays: it confirms the layout.
    private var confirming = false
    /// The layout the switcher left on its own, while its bonus still applies.
    private var home: Int?
    /// Words after a manual switch that are left exactly as typed.
    private var grace = 0
    /// The last finished word that stayed as typed, for `flipLast()`.
    private var lastWord: (presses: [LayoutKeyPress], layout: Int)?
    /// Tokens as typed (lowercased) that are never converted: the person's
    /// saved exceptions plus everything they undid in this session.
    public var exceptions: Set<String> = []
    /// Tokens as typed (lowercased) that are always turned to the other
    /// layout, whatever the models say: the person's own list.
    public var forced: Set<String> = []
    /// Why each word was or was not replaced, as numbers and rule names only
    /// (never the word): for finding misses while the feature is tried.
    public var trace: ((String) -> Void)?
    public private(set) var undone: Set<String> = []

    public init(layouts: [KeyboardLayout], models: [LayoutLanguageModel], active: Int, config: Config = Config()) {
        precondition(layouts.count == 2 && models.count == 2)
        self.layouts = layouts
        self.models = models
        self.active = active
        self.config = config
    }

    /// The person changed the layout by hand: that is their decision, forget
    /// everything that could still be rewritten.
    public func layoutChanged(to layout: Int, keepingWord: Bool = false) {
        // Leaving a layout after a few words in it is most often a short
        // insert in the other language; forgetting to switch back is the
        // classic slip, so the way back gets the same help as after an
        // automatic switch.
        home = layout != active && streak >= 2 ? active : nil
        active = layout
        label = 0
        lastWord = nil
        // A change by hand in the middle of a token (a bracket, then the other
        // layout) starts the word anew. A late notice does not: macOS switches
        // the layout with the app and says so a moment after, so the keys
        // typed meanwhile were already printed in the new layout. Dropping
        // them left the first letter of the owner's word behind and turned
        // the rest without it.
        if !keepingWord { current.removeAll() }
        run.removeAll()
        streak = 0
        confirmed = 0
        // The first word after a manual switch is the person's own choice.
        grace = 1
        // Choosing the layout by hand says as much as a word typed in it.
        confirmed = 1
    }

    /// The person took a replacement back: the layout it left is active
    /// again, and those words are not touched again until `forgetUndone()`.
    public func didUndo(_ replacement: LayoutReplacement) {
        remember(undone: replacement.original)
        active = replacement.previousLayout
        label = 0
        lastWord = nil
        current.removeAll()
        run.removeAll()
        streak = 0
        confirmed = 0
        home = nil
        grace = 0
    }

    /// Words taken back are not turned again here. One letter is not kept:
    /// the same key is a word in one phrase and a label in the next, and a
    /// remembered "b" would stay Latin in "b vyt yflj".
    private func remember(undone words: String) {
        for token in words.split(separator: " ")
        where token.unicodeScalars.filter(\.properties.isAlphabetic).count > 1
            || token.unicodeScalars.count > 1 {
            undone.insert(token.lowercased())
        }
    }

    /// The first step of an undo: the words that only came along are back as
    /// typed, the last word stays replaced and typing goes on in its layout.
    public func didUndoDragged(_ words: String) {
        remember(undone: words)
        lastWord = nil
        current.removeAll()
        run.removeAll()
    }

    /// The person asked for the other layout by hand: the word being typed,
    /// or the last finished one (then with the space after it), in the other
    /// layout. The switcher follows to that layout and does not argue.
    public func flipLast() -> LayoutReplacement? {
        defer { run.removeAll(); streak = 0; confirmed = 0; home = nil; grace = 0 }
        if !current.isEmpty {
            let shown = layouts[active].render(current)
            let other = layouts[1 - active].render(current)
            guard shown != other else { return nil }
            undone.insert(other.lowercased())
            active = 1 - active
            return LayoutReplacement(deleteCount: shown.unicodeScalars.count, insert: other, layout: active, original: shown)
        }
        guard let word = lastWord else { return nil }
        lastWord = nil
        let shown = layouts[word.layout].render(word.presses)
        let other = layouts[1 - word.layout].render(word.presses)
        guard shown != other else { return nil }
        undone.insert(shown.lowercased())
        active = 1 - word.layout
        return LayoutReplacement(deleteCount: shown.unicodeScalars.count + 1, insert: other + " ", layout: active,
                                 original: shown + " ")
    }

    /// Backspace: inside the word being typed it removes the last key, so a
    /// corrected typo still gets its decision; past the word start the text
    /// behind the cursor is no longer what the core remembers.
    public func backspace() {
        lastWord = nil
        if current.isEmpty {
            run.removeAll()
        } else {
            current.removeLast()
        }
    }

    /// The person is typing somewhere else now: a word they took back is
    /// judged again there, so a second undo of it can be noticed.
    public func forgetUndone() {
        undone.removeAll()
    }

    /// The cursor moved, focus changed or text was deleted: start from scratch.
    public func reset() {
        lastWord = nil
        current.removeAll()
        run.removeAll()
        streak = 0
        confirmed = 0
        home = nil
        label = 0
    }

    /// Call for every key press before its character reaches the field.
    public func feed(_ press: LayoutKeyPress) -> LayoutReplacement? {
        guard isSeparator(press) else {
            current.append(press)
            return nil
        }
        return endWord()
    }

    /// A word ends where the active layout prints a space. Shift+Space in the
    /// Persian layouts prints a zero-width non-joiner inside a word instead.
    public func isSeparator(_ press: LayoutKeyPress) -> Bool {
        press.key == LayoutKeyPress.spaceKey && layouts[active].render([press]) == " "
    }

    /// End of input (Return, a pause): decide about the word being typed.
    public func flush() -> LayoutReplacement? {
        let result = endWord()
        run.removeAll()
        return result
    }

    private func endWord() -> LayoutReplacement? {
        confirming = false
        let stage = label
        label = 0
        // One Latin letter typed in the Latin layout, nothing else in the token.
        let latinLetter = current.count == 1 && models[active].script == .latin
            && layouts[active].render(current).unicodeScalars.allSatisfy(LayoutScript.latin.isLetter)
        let replacement = stage == 2 ? secondLabel() ?? decide() : decide()
        if replacement == nil, latinLetter {
            label = 1
        } else if stage == 1, let replacement, !replacement.staysInLayout, !replacement.original.contains(" "),
                  models[replacement.layout].script != .latin {
            label = 2
        }
        lastWord = replacement == nil && !current.isEmpty ? (current, active) : nil
        if replacement == nil, !current.isEmpty || run.isEmpty {
            // The word stays as typed in the active layout.
            streak += 1
            if confirming { confirmed += 1 }
            if streak > config.homeWindow { home = nil }
        }
        current.removeAll()
        return replacement
    }

    /// The letter after "a или": the same key as a Latin letter, with the
    /// layout left where it is, because the sentence goes on in it.
    private func secondLabel() -> LayoutReplacement? {
        guard current.count == 1, models[active].script != .latin, models[1 - active].script == .latin else { return nil }
        let shown = layouts[active].render(current)
        let other = layouts[1 - active].render(current)
        guard shown.unicodeScalars.allSatisfy(models[active].script.isLetter),
              !other.isEmpty, other.unicodeScalars.allSatisfy(LayoutScript.latin.isLetter),
              !exceptions.contains(shown.lowercased()) else { return nil }
        trace?("w1:REPLACED label")
        run.removeAll()
        return LayoutReplacement(deleteCount: shown.unicodeScalars.count, insert: other, layout: active, original: shown,
                                 staysInLayout: true)
    }

    private func decide() -> LayoutReplacement? {
        guard !current.isEmpty else {
            run.removeAll()  // two separators in a row: the run is over
            return nil
        }
        // The first word after a manual switch is the person's choice of
        // layout: it is replaced only on the strongest evidence, a known word
        // of the other language where this one reads as nothing. It still
        // counts towards a run, so a second wrong word takes it along.
        let chosen = grace > 0
        if chosen { grace -= 1 }
        let presses = current
        let shown = layouts[active].render(presses)
        let typed = shown.lowercased()
        // A word on a list is the same word with a comma or a bracket around it.
        let bareTyped = typed.trimmingCharacters(in: .punctuationCharacters)
        let excepted = exceptions.contains(typed) || exceptions.contains(bareTyped)
        if excepted || undone.contains(typed) || undone.contains(bareTyped) {
            trace?("w\(presses.count):" + (excepted ? "exception" : "takenBack"))
            run.removeAll()
            return nil
        }
        let other = layouts[1 - active].render(presses)
        if forced.contains(typed), shown != other {
            trace?("w\(presses.count):REPLACED always")
            run.removeAll()
            home = streak >= 2 ? active : nil
            streak = 0
            confirmed = 0
            active = 1 - active
            return LayoutReplacement(deleteCount: shown.unicodeScalars.count, insert: other, layout: active, original: shown)
        }
        // Kazakh letters sit on the digit row: "8i3y" is "үшін", so a
        // token counts as a number only if both layouts print a digit.
        let numeric = Self.hasDigit(shown) && Self.hasDigit(other)
        if shown == other || numeric {
            // Digits and symbols say nothing about the language. They wait in
            // the run: if the words next to them are converted, their
            // punctuation is converted with them ("1& Ghbdtn" -> "1. Привет").
            trace?("w\(presses.count):neutral")
            run.append(Token(presses: presses, shown: shown, other: other, advantage: 0, neutral: true, solid: false))
            if run.count > config.maxRun { run.removeFirst(run.count - config.maxRun) }
            return nil
        }
        let here = Self.reading(of: shown, model: models[active], counterpart: other, counterpartScript: models[1 - active].script)
        let there = Self.reading(of: other, model: models[1 - active], counterpart: shown, counterpartScript: models[active].script)
        guard let there, !Self.looksTechnical(shown, numeric: numeric),
              there.known || there.spelling >= config.minSpelling else {
            confirming = here?.known == true
            trace?("w\(presses.count):otherUnreadable")
            run.removeAll()
            return nil
        }
        // One letter glued to a punctuation key ("[p") is no word on screen,
        // however frequent the letter is by itself, when the same keys are all
        // letters in the other layout.
        // Only for keys that next to never touch a word in ordinary writing:
        // a quote, an apostrophe, a comma or a colon beside one letter is
        // plain English ("a, 'i, :l).
        let screenScript = models[active].script
        let onlyRareMarks = shown.unicodeScalars.contains(where: screenScript.isLetter)
            && shown.unicodeScalars.contains { !screenScript.isLetter($0) }
            && shown.unicodeScalars.allSatisfy { screenScript.isLetter($0) || Self.rareMarks.contains($0) }
            && other.unicodeScalars.allSatisfy(models[1 - active].script.isLetter)
        // Never once a word typed here has confirmed the layout on screen: in
        // English prose and code "throw e;" and "float f;" end a statement.
        let unconfirmed = confirmed == 0 || chosen
        let glued = here?.letters == 1 && onlyRareMarks && unconfirmed
        let raw = there.score - (glued ? Self.noReading : (here?.score ?? Self.noReading))
        confirming = here?.known == true && raw < 0
        // Nothing typed here yet says the active layout is the intended one.
        // Only for a bare word: with a hyphen or punctuation in it ("Ш-ш-ш",
        // "D-A-N-B-Y.") a short token is too easy to read both ways.
        // A bracket or semicolon on screen that is a letter of the other
        // layout is still a bare word there: "[p" and ";t" are the keys of two
        // everyday Russian words.
        let plain = (shown.unicodeScalars.allSatisfy(screenScript.isLetter) || onlyRareMarks)
            && other.unicodeScalars.allSatisfy(models[1 - active].script.isLetter)
        let open = confirmed == 0 && plain && !config.kept.contains(typed)
        var advantage = raw
        if here == nil || there.letters < 2 { advantage = min(advantage, config.weakTokenCap) }
        let returning = home == 1 - active
        if returning { advantage += config.homeBonus }
        // Roman numerals typed in the native layout: "ШШ" -> "II", "ЧМШШ" -> "XVII".
        // Two capitals like these are next to never a native word.
        let solid = here.map { $0.known && $0.score >= config.solidFloor } ?? false
        let roman = models[1 - active].script == .latin && !solid && Self.isRomanNumeral(other)
        guard roman || advantage >= config.joinThreshold else {
            trace?("w\(presses.count):stays adv\(Int((advantage * 10).rounded()))" + (returning ? " home" : ""))
            run.removeAll()
            return nil
        }
        run.append(Token(presses: presses, shown: shown, other: other, advantage: advantage, neutral: false, solid: solid))
        if run.count > config.maxRun { run.removeFirst(run.count - config.maxRun) }

        // "No word on screen, a known word in the other layout" is strong enough
        // to act on short words and on abbreviations (ГКД -> URL).
        let certain = there.known && here?.known != true
        // Unknown capitals are almost always Latin (BKM, a ticker): never
        // turn them into the native script, only the other way round.
        let toLatin = models[1 - active].script == .latin && raw >= config.acronymThreshold
        let solo = there.letters >= config.minSoloLetters && (!there.acronym || (certain && toLatin))
        // A short word acts alone only when the other reading is a known word
        // and far more frequent than what is on screen ("еру" vs "the").
        // Punctuation alone on screen ("[", ".") is never a mistyped word.
        let single = there.letters < 2
        let bar: Float = single ? config.singleThreshold
            : open ? config.openThreshold : (solid ? config.solidThreshold : config.shortThreshold)
        // A favoured word counts right after a layout change too: macOS
        // switching the layout with the app is when a lone "ок" is typed.
        let favoured = unconfirmed && plain && !config.kept.contains(typed) && config.favoured.contains(typed)
        let shortSolo = here != nil && there.known && (!there.acronym || toLatin) && (raw >= bar || favoured) && !single
        let words = run.filter { !$0.neutral }
        let sum = words.reduce(0) { $0 + $1.advantage }
        // Established words on screen are not outvoted as a group either:
        // "ща шт" stays, though "of in" is far more frequent.
        let established = words.filter(\.solid).count
        // One letter is never turned alone ("f" is not "а" by itself), only
        // next to another word that leans the same way ("f b" -> "а и").
        // The neighbour is another key ("b b" is two labels as likely as two
        // words), and nothing typed so far confirms the layout on screen.
        let paired = single && plain && open && there.known && raw >= config.singleThreshold
            && words.contains { $0.presses != presses }
        // Right after the layout changed (by hand, or macOS switching it with
        // the app) the word is the person's own unless nothing reads on screen
        // and the other layout has a known word. Three letters are enough for
        // that: the keys of the Russian "мне" are no English word at all.
        let certainShort = certain && !there.acronym && there.letters >= config.minChosenLetters
        let alone = chosen
            ? (certain && (solo || certainShort) && advantage >= config.wordThreshold)
                || (shortSolo && (glued || favoured))
            : roman || (solo && advantage >= config.wordThreshold)
            || shortSolo
            || (returning && there.known && !there.acronym && here != nil && raw >= config.homeThreshold)
        let decided = alone || (!chosen && paired) || (!chosen && words.count >= 2 && sum >= config.runThreshold && (open || established < words.count))
        guard decided else {
            trace?("w\(presses.count):waits adv\(Int((advantage * 10).rounded())) sum\(Int((sum * 10).rounded())) run\(words.count)"
                + (chosen ? " chosen" : "") + (certain ? " certain" : "") + (solid ? " solid" : "") + (open ? " open" : "") + (returning ? " home" : ""))
            return nil
        }
        trace?("w\(presses.count):REPLACED run\(words.count)" + (chosen ? " chosen" : ""))

        let target = models[1 - active].script
        var converted = run.map { token in
            (shown: token.shown, text: token.neutral
                ? Self.convertedSymbols(token.shown, to: token.other)
                : Self.converted(token.shown, to: token.other, script: target, model: models[1 - active]))
        }
        while let first = converted.first, first.shown == first.text { converted.removeFirst() }
        run.removeAll()
        // Two Latin layouts can print the same text: nothing to replace.
        guard !converted.isEmpty else { return nil }
        home = streak >= 2 ? active : nil
        streak = 0
        confirmed = 0
        active = 1 - active
        // Every token but the last is followed by the space that ended it.
        // One Backspace removes one code point, not one visible character:
        // a letter with a combining mark is several presses and several Backspaces.
        let deleteCount = converted.reduce(0) { $0 + $1.shown.unicodeScalars.count } + converted.count - 1
        let anchored = alone && converted.count >= 2
        return LayoutReplacement(
            deleteCount: deleteCount,
            insert: converted.map(\.text).joined(separator: " "),
            layout: active,
            original: converted.map(\.shown).joined(separator: " "),
            anchorOriginal: anchored ? converted.last?.shown : nil,
            anchorInsert: anchored ? converted.last?.text : nil)
    }

    // MARK: Reading a token as a word of one language

    struct Reading {
        let score: Float
        let letters: Int
        let acronym: Bool
        /// Every part is a word of the model's list.
        let known: Bool
        /// Spelling score per letter of the least plausible unknown part.
        let spelling: Float
    }

    /// Score used when a rendering has no letters of its language at all.
    /// Keys that print a letter in many layouts and, as punctuation, next to
    /// never sit against a word.
    static let rareMarks: Set<Unicode.Scalar> = ["[", "]", ";", "`"]
    static let noReading: Float = -14
    static let junkPenalty: Float = -3
    static let edgePenalty: Float = -2

    /// Reads `text` as a word: punctuation around it is ignored, anything that
    /// is not a letter inside it counts against it. Nil when it has no letters.
    ///
    /// `counterpart` is the same keys in the other layout. A character outside
    /// the word that is a letter there ("[" where the other layout has "х")
    /// also counts against this reading: real punctuation rarely sits on a
    /// letter key of the other language.
    static func reading(of text: String, model: LayoutLanguageModel, counterpart: String, counterpartScript: LayoutScript) -> Reading? {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: model.script.isLetter),
              let last = scalars.lastIndex(where: model.script.isLetter) else { return nil }
        var parts: [String] = []
        var word = String.UnicodeScalarView()
        var junk = 0
        var letters = 0
        for index in first...last {
            let scalar = scalars[index]
            if model.script.isLetter(scalar) {
                word.append(scalar)
                letters += 1
            } else if scalar == "'" && model.script == .latin {
                word.append(scalar)
            } else if scalar == "-" {
                if !word.isEmpty { parts.append(String(word)) }
                word.removeAll()
            } else {
                junk += 1
            }
        }
        if !word.isEmpty { parts.append(String(word)) }
        let core = String(String.UnicodeScalarView(scalars[first...last]))
        let cased = core.unicodeScalars.contains { $0.properties.isLowercase || $0.properties.isUppercase }
        let acronym = cased && letters <= 5 && core == core.uppercased() && core != core.lowercased()
        var score = Float(junk) * junkPenalty
        let mirror = Array(counterpart.unicodeScalars)
        if mirror.count == scalars.count {
            for index in scalars.indices where index < first || index > last {
                if counterpartScript.isLetter(mirror[index]) { score += edgePenalty }
            }
        }
        var known = true
        var spelling: Float = 0
        for part in parts {
            let word = part.lowercased()
            score += model.score(word: word)
            if !model.knows(word) {
                known = false
                spelling = min(spelling, model.spelling(word) / Float(word.unicodeScalars.count + 1))
            }
        }
        return Reading(score: score, letters: letters, acronym: acronym, known: known, spelling: spelling)
    }

    static let edgePunctuation = Set(".,!?:;\"'()-…«»".unicodeScalars)

    /// The text a token becomes: the other layout's reading, except that a
    /// character around the word keeps what was on screen when the other
    /// layout would put an unlikely symbol there. Someone who typed
    /// «"Сукуьщтн"» meant the quotes they saw, not "@Ceremony@".
    ///
    /// A comma or a full stop typed after the word stays what it was unless
    /// the word needs the letter: in "dcnhtxfv," the comma key is "б" in
    /// Russian, and the person meant "встречам," not "встречамб". A token that
    /// is punctuation only ("," before a word) is never turned into a letter.
    static func converted(_ shown: String, to other: String, script: LayoutScript,
                          model: LayoutLanguageModel? = nil) -> String {
        let from = Array(shown.unicodeScalars)
        var result = Array(other.unicodeScalars)
        if from.allSatisfy(edgePunctuation.contains) { return shown }
        if let model, from.count == result.count, result.count >= 2, let typed = from.last, typed == "," || typed == ".",
           result.allSatisfy(script.isLetter) {
            let full = other.lowercased()
            let stripped = String(full.dropLast())
            // Next to no Russian word the list does not know ends in "б", so a
            // comma stays unless the word with the letter is the known one.
            let keeps = typed == ","
                ? !model.knows(full) || (model.knows(stripped) && model.score(word: stripped) > model.score(word: full))
                : model.knows(stripped) && !model.knows(full)
            if keeps {
                result[result.count - 1] = typed
                return String(String.UnicodeScalarView(result))
            }
        }
        guard from.count == result.count,
              let first = result.firstIndex(where: script.isLetter),
              let last = result.lastIndex(where: script.isLetter) else { return other }
        for index in result.indices where index < first || index > last {
            if !edgePunctuation.contains(result[index]) && edgePunctuation.contains(from[index]) {
                result[index] = from[index]
            }
        }
        return String(String.UnicodeScalarView(result))
    }

    /// A token of digits and symbols next to converted words: only a symbol
    /// that becomes ordinary punctuation changes ("1&" -> "1."); digits,
    /// prices and anything that would turn into a letter stay ("$47,000").
    static func convertedSymbols(_ shown: String, to other: String) -> String {
        var result = Array(shown.unicodeScalars)
        let there = Array(other.unicodeScalars)
        guard result.count == there.count else { return shown }
        for index in result.indices
        where !edgePunctuation.contains(result[index]) && edgePunctuation.contains(there[index])
            && !result[index].properties.isAlphabetic && !(48...57).contains(result[index].value) {
            result[index] = there[index]
        }
        return String(String.UnicodeScalarView(result))
    }

    /// Two or more capital Roman digits, punctuation around them allowed.
    static func isRomanNumeral(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { LayoutScript.latin.isLetter($0) }
        guard letters.count >= 2, letters.count <= 6 else { return false }
        return letters.allSatisfy { "IVXLC".unicodeScalars.contains($0) }
    }

    /// Numbers, prices and times ("4.", "$47,000") stay as typed.
    static func hasDigit(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 48 && $0.value <= 57 }
    }

    /// Addresses and identifiers are never rewritten.
    static func looksTechnical(_ shown: String, numeric: Bool) -> Bool {
        if shown.contains("://") || shown.hasPrefix("www.") || shown.hasPrefix("http") { return true }
        var digits = false, latin = false
        for scalar in shown.unicodeScalars where scalar.isASCII {
            if scalar.value >= 48 && scalar.value <= 57 { digits = true }
            if LayoutScript.latin.isLetter(scalar) { latin = true }
        }
        return digits && latin && numeric
    }
}
