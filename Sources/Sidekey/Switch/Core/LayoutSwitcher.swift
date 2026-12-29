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
    /// The edit changes text only and leaves the input source alone.
    public let staysInLayout: Bool
    /// Report only changes that made it into the replacement, including
    /// writing corrections made at the same time as a layout switch.
    public let corrections: TypeHelperOptions
    /// An in-place spelling edit that passed the stricter submission check.
    fileprivate var confirmedByPhrase = false
    /// The layout that was on before this replacement.
    public var previousLayout: Int { staysInLayout ? layout : 1 - layout }

    public init(deleteCount: Int, insert: String, layout: Int, original: String = "",
                anchorOriginal: String? = nil, anchorInsert: String? = nil, staysInLayout: Bool = false,
                corrections: TypeHelperOptions = .layout) {
        self.corrections = corrections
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
        /// A three-letter Russian word right after a change by hand ("'nj"
        /// -> "это") needs this much, and on screen either a letter that
        /// prints as a mark or no established word against an everyday one.
        public var chosenThreshold: Float = 3.5
        public var everydayFloor: Float = -3
        /// Lowercase codes people type inside a Russian line. The general bar
        /// for initialisms is too high for them, so they are named.
        public var codes: Set<String> = [
            "pst", "pdt", "est", "edt", "cst", "cdt", "utc", "cet", "btc", "eth", "usd", "eur",
        ]
        public var codeThreshold: Float = 0.5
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
    private let russianPair: Bool
    public var config: Config
    /// Manual flips stay available when automatic switching is off.
    public var automaticLayout = true {
        didSet { if automaticLayout != oldValue { reset() } }
    }
    /// The standalone layout scorer can run independently of writing help.
    var writingPredictor: WritingPredictor? {
        didSet {
            writingWindow = WritingWindow()
            if writing != nil { writingPredictor?.setActive(true) }
        }
    }
    private var writingWindow = WritingWindow()
    public var writing: LayoutWriting? {
        didSet {
            clearWriting()
            if (oldValue == nil) != (writing == nil) { writingPredictor?.setActive(writing != nil) }
        }
    }

    private func clearWriting() {
        previous = nil
        writingWindow = WritingWindow()
    }
    // The left neighbour of 'previous' is evidence only. It cannot enlarge
    // the span deleted for a spelling edit and follows the same reset rules.
    private var earlier: String?
    private var previous: String? { didSet { joinedMark = false; earlier = nil } }
    private var joinedMark = false
    public private(set) var active: Int
    private var current: [LayoutKeyPress] = []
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

    public init(layouts: [KeyboardLayout], models: [LayoutLanguageModel], active: Int, config: Config = Config(),
                nativeLanguage: String? = nil) {
        precondition(layouts.count == 2 && models.count == 2)
        self.layouts = layouts
        self.models = models
        // The app supplies the input source's language. Exported research
        // tables have language-prefixed names such as ru-PC and ru-Apple.
        russianPair = (nativeLanguage ?? String(layouts[1].name.prefix(2))) == "ru"
        self.active = active
        self.config = config
    }

    /// The person changed the layout by hand: that is their decision, forget
    /// everything that could still be rewritten.
    public func layoutChanged(to layout: Int, keepingWord: Bool = false) {
        previous = nil
        writingWindow.changeLayout(betweenWords: current.isEmpty)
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
        clearWriting()
        if replacement.staysInLayout {
            // Undoing one comma must not exempt both words from Switch.
            if replacement.original.count > 1 { undone.insert(replacement.original.lowercased()) }
        } else {
            remember(undone: replacement.original)
        }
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
        clearWriting()
        remember(undone: words)
        lastWord = nil
        current.removeAll()
        run.removeAll()
    }

    /// The person asked for the other layout by hand: the word being typed,
    /// or the last finished one (then with the space after it), in the other
    /// layout. The switcher follows to that layout and does not argue.
    public func flipLast() -> LayoutReplacement? {
        clearWriting()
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
            clearWriting()
            run.removeAll()
        } else {
            current.removeLast()
            if current.isEmpty && joinedMark { clearWriting() }
        }
    }

    /// The person is typing somewhere else now: a word they took back is
    /// judged again there, so a second undo of it can be noticed.
    public func forgetUndone() {
        undone.removeAll()
    }

    /// The cursor moved, focus changed or text was deleted: start from scratch.
    public func reset() {
        clearWriting()
        lastWord = nil
        current.removeAll()
        run.removeAll()
        streak = 0
        confirmed = 0
        home = nil
        label = 0
    }

    var hasCurrentWord: Bool { !current.isEmpty }

    /// Call for every key press before its character reaches the field.
    public func feed(_ press: LayoutKeyPress) -> LayoutReplacement? {
        guard isSeparator(press) else {
            current.append(press)
            return nil
        }
        return endWord()
    }

    /// Defer marks that can start a face, dotfile or a word typed on
    /// Russian keys. Preserve the original space until we know which.
    // WHY: docs/decisions/2026-12-26-switch-writing.md
    func attachPunctuation(_ press: LayoutKeyPress) -> (word: String, mark: String)? {
        guard writing?.punctuation == true, !writingWindow.command, current.isEmpty, let previous,
              russianPair || models[active].script == .latin else { return nil }
        let mark = layouts[active].render([press])
        guard mark.count == 1, let character = mark.first, LayoutWriting.marks.contains(character),
              !LayoutWriting.deferredMarks.contains(mark) else { return nil }
        current.append(press)
        lastWord = nil
        run.removeAll()
        label = 0
        writingWindow = WritingWindow()
        joinedMark = true
        trace?("w1:REPLACED spacing")
        return (previous, mark)
    }

    /// A word ends where the active layout prints a space. Shift+Space in the
    /// Persian layouts prints a zero-width non-joiner inside a word instead.
    public func isSeparator(_ press: LayoutKeyPress) -> Bool {
        press.key == LayoutKeyPress.spaceKey && layouts[active].render([press]) == " "
    }

    /// End of input for callers that can still inspect and undo a change.
    public func flush() -> LayoutReplacement? {
        let result = endWord()
        clearWriting()
        run.removeAll()
        return result
    }

    /// Return can send a message immediately. Do not take earlier words
    /// along in a layout change. A spelling edit involving an earlier
    /// token needs the stronger phrase check and an exact field match.
    func finishForReturn() -> LayoutReplacement? {
        guard !current.isEmpty, !joinedMark, current.count <= 32 else { return nil }
        let from = active
        let shown = layouts[from].render(current)
        run.removeAll()
        lastWord = nil
        label = 0
        let mark = LayoutWriting.deferredMarks.contains(shown)
        let terminal = shown.last == "?" || shown.last == "!"
        let particle = previous?.lowercased().hasSuffix("что то") == true
        let reading = layouts[1 - from].render(current)
        defer { clearWriting(); run.removeAll() }
        guard let change = endWord(submitting: true) else { return nil }
        if change.staysInLayout && change.confirmedByPhrase { return change }
        if mark, change.corrections == .punctuation, change.original.hasSuffix(" " + shown) { return change }
        if shown.contains(","), change.corrections == .punctuation, change.insert.contains(", ") { return change }
        if particle, change.staysInLayout, change.corrections.contains(.typos),
           change.insert.lowercased().hasSuffix("что-то " + shown.lowercased()) { return change }
        if terminal, change.staysInLayout, change.corrections.contains(.punctuation),
           change.original.hasSuffix(" " + shown), change.insert.contains(", ") { return change }
        if change.original == shown, confidentFinalWord(change, other: reading) { return change }
        active = from
        return nil
    }

    private func confidentFinalWord(_ change: LayoutReplacement, other: String) -> Bool {
        let original = change.original.lowercased()
        if !change.staysInLayout, forced.contains(original) { return true }
        if russianPair, !change.staysInLayout,
           GluedUnits.reading(of: change.original, other: other, toLatin: change.layout == 0)?.evidence == .certain { return true }
        if change.staysInLayout, change.corrections == .typos,
           LayoutSpelling.isCommonSlip(original) || change.insert.lowercased() == original { return true }
        // One glued token, two real words and every letter accounted for.
        // Do not split a speculative English compound on submission.
        if change.corrections.contains(.typos), let forms = models[change.layout].russianForms,
           change.insert.contains(" ") {
            let words = change.insert.lowercased().split(whereSeparator: { !$0.isLetter })
            let reading = change.staysInLayout ? original : other.lowercased()
            guard words.count == 2, words.joined() == reading.trimmingCharacters(in: .punctuationCharacters)
            else { return false }
            return words.allSatisfy { word in
                // The form index begins at four letters.
                if word.count == 3 { return (models[change.layout].words[String(word)] ?? -.infinity) >= -4 }
                return forms.canSuggest(String(word))
            }
        }
        let target = change.insert.prefix(while: \.isLetter).lowercased()
        let typed = original.trimmingCharacters(in: .punctuationCharacters)
        let model = models[change.layout]
        guard change.insert.dropFirst(target.count).allSatisfy(LayoutWriting.marks.contains),
              target.count >= (change.staysInLayout ? 5 : 3),
              !models[change.previousLayout].acceptsSpelling(typed)
        else { return false }
        if (model.words[target] ?? -.infinity) >= -5 {
            return change.corrections.contains(.layout) || change.corrections == .typos
        }
        // A single adjacent final key or initial vowel can be clear even
        // for a less frequent inflection. Both dictionaries must agree.
        if change.staysInLayout, change.corrections == .typos, change.original == original,
           target.count == typed.count, model.russianForms?.canSuggest(target) == true,
           model.modernForms?.canSuggest(target) == true,
           typed.dropFirst() == target.dropFirst() || typed.dropLast() == target.dropLast(),
           ContextualSpelling.correction(typed, model: model) == target { return true }
        return change.staysInLayout && change.corrections == .typos && change.original == original
            && model.russianForms?.confirmsFinalWord(target, for: typed, model: model) == true
    }

    private func endWord(submitting: Bool = false) -> LayoutReplacement? {
        confirming = false
        let stage = label
        label = 0
        // One Latin letter typed in the Latin layout, nothing else in the token.
        let latinLetter = current.count == 1 && models[active].script == .latin
            && layouts[active].render(current).unicodeScalars.allSatisfy(LayoutScript.latin.isLetter)
        if let predictor = writingPredictor, predictor.ready, writing != nil, !current.isEmpty {
            writingWindow.observeCommand(layouts[active].render(current), predictor: predictor)
        }
        let labelChange = automaticLayout && stage == 2 ? secondLabel() : nil
        var replacement = labelChange ?? decide(submitting: submitting)
        if joinedMark {
            // The space before the first key is already gone. Restore it
            // if the key turns out to be a letter in the other layout.
            if let change = replacement, !change.staysInLayout, change.insert.first?.isLetter == true {
                replacement = LayoutReplacement(deleteCount: change.deleteCount, insert: " " + change.insert,
                                                layout: change.layout, original: change.original,
                                                corrections: change.corrections)
            }
            run.removeAll()
        }
        if let predictor = writingPredictor, predictor.ready, let writing,
           !joinedMark, russianPair || models[active].script == .latin {
            // The physical scorer owns layout changes. Only refine a word it
            // has allowed to stay, never a forced flip or a dragged group.
            let shown = layouts[replacement?.previousLayout ?? active].render(current)
            if var edit = writingWindow.complete(shown, layout: active, originalEdit: replacement, writing: writing,
                                                 predictor: predictor, submitting: submitting,
                                                 language: models[active], protected: protected) {
                if replacement == nil {
                    streak += 1
                    confirmed += 1
                    if streak > config.homeWindow { home = nil }
                }
                run.removeAll()
                edit.confirmedByPhrase = submitting
                replacement = edit
                trace?("w\(current.count):REPLACED localWriting")
            }
        } else {
            writingWindow = WritingWindow()
        }
        if replacement == nil, latinLetter {
            label = 1
        } else if stage == 1, let replacement, !replacement.staysInLayout, !replacement.original.contains(" "),
                  models[replacement.layout].script != .latin {
            label = 2
        }
        lastWord = replacement == nil && !current.isEmpty && !joinedMark ? (current, active) : nil
        if let writing {
            let text = replacement?.insert ?? layouts[active].render(current)
            let words = text.split(separator: " ")
            let tail = String(words.last ?? "")
            let maybeE = russianPair && active == 0 && writing.typos && tail == "'"
            let usable = tail.utf8.count <= 48 && (maybeE || tail.contains { $0.isLetter || $0.isNumber }) && !protected(tail)
            let left = words.count > 1 ? String(words[words.count - 2])
                : (replacement?.staysInLayout == false ? nil : previous)
            previous = usable ? writing.context(tail, after: previous, replacement: replacement, model: models[active]) : nil
            if writing.typos, previous == tail, let left, left.allSatisfy(\.isLetter), !protected(left) {
                earlier = left
            }
        }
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

    private func protected(_ word: String) -> Bool {
        guard !exceptions.isEmpty || !undone.isEmpty else { return false }
        let key = word.lowercased()
        return exceptions.contains(key) || undone.contains(key)
    }

    /// Apply the same exceptions before and after a layout correction.
    /// "Never replace" still applies inside a pair joined by a comma.
    private func writingEdit(_ text: String, mirror: String, after previous: String?,
                             model: LayoutLanguageModel, earlier: String? = nil,
                             submitting: Bool = false, rankSpelling: Bool = false) -> LayoutWriting.Edit? {
        guard !writingWindow.command, russianPair || model.script == .latin,
              let edit = writing?.correction(of: text, mirror: mirror, after: previous, model: model,
                                             earlier: earlier, submitting: submitting, rankSpelling: rankSpelling),
              !protected(edit.original) else { return nil }
        if !exceptions.isEmpty || !undone.isEmpty {
            for word in edit.original.split(whereSeparator: { !$0.isLetter }) where protected(String(word)) { return nil }
        }
        return edit
    }

    /// A spelling correction can supply the evidence needed at the first
    /// space after a layout change. Never compete with an actual word.
    // WHY: docs/decisions/2026-12-26-switch-writing.md
    private func spellingEvidence(shown: String, here: Reading?, other: String, rawOther: String,
                                  there: Reading, target: LayoutLanguageModel) -> LayoutWriting.Edit? {
        guard russianPair, let writing, !there.known, !there.acronym,
              other.utf8.count <= 64, there.letters >= config.minSoloLetters
                || (there.letters == 3 && LayoutSpelling.isCommonSlip(other)),
              here?.known != true, here?.acronym != true else { return nil }
        if writing.punctuation, target.script == .native, other.contains(",") || other.contains("б"),
           let phrase = writingEdit(other, mirror: shown, after: nil, model: target),
           phrase.corrections.contains(.punctuation), phrase.insert.contains(", "),
           phrase.insert.split(separator: ",").count == 2 {
            return phrase
        }
        guard writing.typos else { return nil }
        func repair(_ text: String) -> LayoutWriting.Edit? {
            let clear = (here?.spelling ?? Self.noReading) < config.minSpelling || LayoutSpelling.isCommonSlip(text)
            // A marginal Latin reading like "krxit" needs an unseen
            // sequence on both keyboards. A final period can instead
            // complete a Russian inflection, as in "lethm." → «дверью».
            let inflected = there.letters >= 6 && text.hasSuffix("ью") && shown.last == "."
                && shown.dropLast().allSatisfy(\.isLowercase)
            if !clear {
                guard target.russianForms != nil, there.letters >= 5, text.allSatisfy(\.isLetter),
                      inflected || (shown.allSatisfy(\.isLowercase) && models[active].rarestSequenceCount(in: shown) == 0),
                      target.rarestSequenceCount(in: text.lowercased()) == 0 else { return nil }
            }
            guard let edit = writingEdit(text, mirror: shown, after: nil, model: target),
                  edit.rule == .spelling else { return nil }
            if !clear {
                let fixed = edit.insert.lowercased()
                guard !inflected || fixed.hasSuffix("ью"),
                      (target.words[fixed] ?? -.infinity) >= (inflected ? -5 : -4.5),
                      target.russianForms?.canSuggest(fixed) == true,
                      target.spelling(fixed) - target.spelling(text.lowercased()) >= 3 else { return nil }
            }
            return edit
        }
        if let edit = repair(other) { return edit }
        // The ordinary edge rules can miss a period after a misspelling
        // ("ghdtn." -> "прветю") or mistake a final Б for a comma.
        guard target.script == .native else { return nil }
        if other.hasSuffix(","), rawOther.hasSuffix("б") { return repair(rawOther) }
        let periods = shown.reversed().prefix(while: { $0 == "." }).count
        guard (1...3).contains(periods), other.hasSuffix(String(repeating: "ю", count: periods)) else { return nil }
        guard let edit = repair(String(other.dropLast(periods)) + shown.suffix(periods)) else { return nil }
        // A typo or a missing space must not turn the ending of
        // «дверью» or «своей мудростью» into a full stop.
        if periods == 1, let final = edit.insert.split(separator: " ").last,
           target.acceptsSpelling(final.dropLast().lowercased() + "ю") { return nil }
        return edit
    }

    private func decide(submitting: Bool = false) -> LayoutReplacement? {
        guard !current.isEmpty else {
            run.removeAll()  // two separators in a row: the run is over
            return nil
        }
        // The first word after a manual switch is the person's choice of
        // layout: it is replaced only on the strongest evidence, including
        // a clear spelling repair where this layout reads as nothing. It still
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
        let rawOther = layouts[1 - active].render(presses)
        if automaticLayout, forced.contains(typed), shown != rawOther {
            trace?("w\(presses.count):REPLACED always")
            run.removeAll()
            home = streak >= 2 ? active : nil
            streak = 0
            confirmed = 0
            active = 1 - active
            return LayoutReplacement(deleteCount: shown.unicodeScalars.count, insert: rawOther, layout: active, original: shown)
        }
        // A semicolon inside "vj;tn" is a letter in the other layout.
        // Apply an edit in place only once the layout rules let the word stay.
        // A ranked correction can keep the active keyboard. It cannot
        // supply the evidence that would switch to the opposite keyboard.
        lazy var localEdit = self.writingEdit(shown, mirror: rawOther, after: self.previous,
                                              model: self.models[self.active], earlier: self.earlier,
                                              submitting: submitting, rankSpelling: true)
        func keep(_ reason: String) -> LayoutReplacement? {
            guard let edit = localEdit else {
                trace?("w\(presses.count):" + reason)
                return nil
            }
            let original = joinedMark && edit.original != shown ? (previous ?? "") + shown : edit.original
            guard original != edit.insert else { return nil }
            trace?("w\(presses.count):REPLACED \(edit.rule.rawValue)")
            run.removeAll()
            streak += 1
            confirmed += 1
            if streak > config.homeWindow { home = nil }
            var replacement = LayoutReplacement(deleteCount: original.unicodeScalars.count, insert: edit.insert,
                                                layout: active, original: original, staysInLayout: true, corrections: edit.corrections)
            replacement.confirmedByPhrase = submitting && edit.confirmedByPhrase
            return replacement
        }
        guard automaticLayout else { return keep("writingOnly") }
        if russianPair, writing?.typos == true, models[active].keepsLayout(bareTyped) {
            run.removeAll()
            return keep("protectedWord")
        }
        // Kazakh letters sit on the digit row: "8i3y" is "үшін", so a
        // token counts as a number only if both layouts print a digit.
        let numeric = Self.hasDigit(shown) && Self.hasDigit(rawOther)
        // A unit on the number does say it: "4зь" is "4pm" and nothing else.
        // WHY: docs/decisions/2026-12-29-switch-mixed-lines.md
        if russianPair, numeric, shown != rawOther,
           let unit = GluedUnits.reading(of: shown, other: rawOther, toLatin: active == 1),
           unit.evidence == .certain {
            trace?("w\(presses.count):REPLACED unit")
            run.removeAll()
            home = streak >= 2 ? active : nil
            streak = 0
            confirmed = 0
            active = 1 - active
            return LayoutReplacement(deleteCount: shown.unicodeScalars.count, insert: unit.text, layout: active, original: shown)
        }
        if shown == rawOther || numeric {
            // Digits and symbols say nothing about the language. They wait in
            // the run: if the words next to them are converted, their
            // punctuation is converted with them ("1& Ghbdtn" -> "1. Привет").
            run.append(Token(presses: presses, shown: shown, other: rawOther, advantage: 0, neutral: true, solid: false))
            if run.count > config.maxRun { run.removeFirst(run.count - config.maxRun) }
            return keep("neutral")
        }
        // Decide on the spelling we would actually insert. Otherwise the
        // Russian letter on a comma key makes a short word look unknown.
        let target = models[1 - active]
        var other = russianPair
            ? Self.converted(shown, to: rawOther, script: target.script, model: target, russianPair: true)
            : rawOther
        let here = Self.reading(of: shown, model: models[active], counterpart: other, counterpartScript: target.script)
        guard var there = Self.reading(of: other, model: target, counterpart: shown, counterpartScript: models[active].script),
              !Self.looksTechnical(shown, numeric: numeric, russianPair: russianPair) else {
            confirming = here?.known == true
            run.removeAll()
            return keep("otherUnreadable")
        }
        let repair = spellingEvidence(shown: shown, here: here, other: other, rawOther: rawOther,
                                      there: there, target: target)
        // A phrase already in progress ("I really enjyed") beats an
        // out-of-vocabulary guess on the opposite keys («утонув»).
        if russianPair, !there.known || other.first?.isPunctuation == true, !there.acronym, previous != nil,
           localEdit?.confirmedByPhrase == true, localEdit?.original == shown {
            run.removeAll()
            return keep("localPhrase")
        }
        // If both readings need a typo fix, prefer the keyboard already
        // in use. "keeys" is much better explained by a doubled E.
        if repair?.rule == .spelling, localEdit?.rule == .spelling {
            run.removeAll()
            return keep("localSpelling")
        }
        if let repair {
            other = repair.original
            // A curated slip can have a target outside the frequency table.
            let words = repair.insert.lowercased().split(whereSeparator: { !$0.isLetter })
            let score = words.reduce(Float.zero) { $0 + (target.words[String($1)] ?? config.solidFloor) }
            there = Reading(score: score, letters: there.letters, acronym: false, known: true, spelling: 0)
        }
        guard there.known || there.spelling >= config.minSpelling else {
            confirming = here?.known == true
            run.removeAll()
            return keep("otherUnreadable")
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
        let punctuated = russianPair && there.letters >= 2 && there.letters < other.unicodeScalars.count && here?.letters == there.letters
            && other.unicodeScalars.prefix(there.letters).allSatisfy(target.script.isLetter)
            && other.unicodeScalars.dropFirst(there.letters).allSatisfy(Self.sentenceMarks.contains)
            && shown.unicodeScalars.prefix(there.letters).allSatisfy(screenScript.isLetter)
            && shown.unicodeScalars.count == other.unicodeScalars.count
        let open = confirmed == 0 && (plain || punctuated) && !config.kept.contains(bareTyped)
        var advantage = raw
        if here == nil || there.letters < 2 { advantage = min(advantage, config.weakTokenCap) }
        let returning = home == 1 - active
        if returning { advantage += config.homeBonus }
        // Roman numerals typed in the native layout: "ШШ" -> "II", "ЧМШШ" -> "XVII".
        // Two capitals like these are next to never a native word.
        let solid = here.map { $0.known && $0.score >= config.solidFloor } ?? false
        let roman = models[1 - active].script == .latin && !solid && Self.isRomanNumeral(other)
        // A marginal, unknown three-letter Latin guess is poor evidence
        // for taking a short native abbreviation along with the next word.
        let weakLatin = russianPair && target.script == .latin && there.letters == 3 && !there.known && raw < 1.5
        guard roman || (advantage >= config.joinThreshold && !weakLatin) else {
            run.removeAll()
            return keep("stays adv\(Int((advantage * 10).rounded()))" + (returning ? " home" : ""))
        }
        // A spelling repair in this layout outweighs a guess that is
        // not even a word in the other language ("лкчше" vs "krxit").
        if russianPair, target.script == .latin, !there.known, !there.acronym, !roman,
           writing?.typos == true, localEdit?.corrections.contains(.typos) == true
            || models[active].russianForms?.plausibleShortTypo(shown, plain: plain, model: models[active]) == true {
            run.removeAll()
            return keep("localSpelling")
        }
        run.append(Token(presses: presses, shown: shown, other: other, advantage: advantage, neutral: false, solid: solid))
        if run.count > config.maxRun { run.removeFirst(run.count - config.maxRun) }

        // "No word on screen, a known word in the other layout" is strong enough
        // to act on short words and on abbreviations (ГКД -> URL).
        // Ignoring the punctuation keys in "k.,k." and "[kt," leaves
        // dictionary fragments "kk" and "kt". The whole word in Russian
        // is much stronger evidence. Ordinary trailing marks don't count.
        let screenLetters = here?.letters ?? 0
        let fragment = chosen && russianPair && target.script == .native && there.known
            && !there.acronym && there.letters >= config.minSoloLetters && raw >= config.solidThreshold
            && screenLetters * 2 <= there.letters
            && shown.unicodeScalars.prefix(while: screenScript.isLetter).count < screenLetters
            && target.knows(String(other.prefix(there.letters)).lowercased())
        let certain = there.known && (here?.known != true || fragment)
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
        // Initialisms such as VPS can lose to a plausible sequence of
        // Cyrillic syllables despite only the Latin reading being a word.
        let initialism = russianPair && certain && target.script == .latin && there.letters == 3 && (plain || punctuated)
            && (!there.acronym || Self.technicalInitialisms.contains(String(other.prefix(3))))
            && raw >= 2.2 && other.lowercased().allSatisfy { !"aeiouy".contains($0) }
        let code = russianPair && certain && target.script == .latin && (plain || punctuated) && raw >= config.codeThreshold
            && config.codes.contains(other.lowercased().prefix(while: \.isLetter).description)
        let shortSolo = here != nil && there.known && !single
            && (initialism || code || ((!there.acronym || toLatin) && (raw >= bar || favoured)))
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
        // The keys of an everyday word such as «это» can print a known English
        // fragment ("'nj"). Two letters stay the person's own choice.
        let everyday = chosen && russianPair && target.script == .native && there.known && !there.acronym
            && there.letters == 3 && other.unicodeScalars.allSatisfy(target.script.isLetter) && raw >= config.chosenThreshold
            && (!shown.unicodeScalars.allSatisfy(screenScript.isLetter)
                || (!solid && there.score >= config.everydayFloor && !config.kept.contains(bareTyped)))
        let alone = chosen
            ? (certain && (solo || certainShort) && advantage >= config.wordThreshold) || everyday
                || (shortSolo && (glued || favoured))
            : roman || (solo && advantage >= config.wordThreshold)
            || shortSolo
            || (returning && there.known && !there.acronym && here != nil && raw >= config.homeThreshold)
        let decided = alone || (!chosen && paired) || (!chosen && words.count >= 2 && sum >= config.runThreshold && (open || established < words.count))
        guard decided else {
            return keep("waits adv\(Int((advantage * 10).rounded())) sum\(Int((sum * 10).rounded())) run\(words.count)"
                + (chosen ? " chosen" : "") + (certain ? " certain" : "") + (solid ? " solid" : "") + (open ? " open" : "") + (returning ? " home" : ""))
        }
        trace?("w\(presses.count):REPLACED run\(words.count)" + (chosen ? " chosen" : ""))

        let firstWord = run.firstIndex { !$0.neutral } ?? run.count
        var converted = run.enumerated().map { index, token in
            let text: String
            if token.neutral, russianPair,
               let unit = GluedUnits.reading(of: token.shown, other: token.other, toLatin: target.script == .latin),
               unit.evidence != .ambiguous || index > firstWord {
                text = unit.text
            } else if token.neutral {
                text = Self.convertedSymbols(token.shown, to: token.other)
            } else if russianPair {
                text = token.other
            } else {
                text = Self.converted(token.shown, to: token.other, script: target.script, model: target)
            }
            return (shown: token.shown, text: text)
        }
        while let first = converted.first, first.shown == first.text { converted.removeFirst() }
        run.removeAll()
        // Two Latin layouts can print the same text: nothing to replace.
        guard !converted.isEmpty else { return nil }
        // A short abbreviation may have looked equally plausible in
        // English. Only bring it along when a spelling rule needs the
        // exact pair in Russian (e.g. "кк дела"). Respect both word lists.
        if converted.count == 1, writing?.typos == true, russianPair, target.script == .native,
           let previous, let lastWord, lastWord.layout == active, lastWord.presses.count == 2 || previous == "'",
           previous == layouts[active].render(lastWord.presses) {
            let short = layouts[1 - active].render(lastWord.presses)
            if !protected(short),
               let pair = writingEdit(converted[0].text, mirror: shown, after: short, model: target),
               pair.rule == .spelling, pair.original == short + " " + converted[0].text {
                converted.insert((shown: previous, text: short), at: 0)
            }
        }
        // A layout change can be delayed until the next word. Correct the
        // entire run from left to right, retaining the exact original keys.
        var insert = ""
        var corrections: TypeHelperOptions = .layout
        var preceding: String?
        var earlierWord: String?
        var anchor: String?
        for token in converted {
            if !insert.isEmpty { insert += " " }
            insert += token.text
            guard writing != nil else { anchor = token.text; continue }
            // Reuse the preview for a single word. A group may supply
            // additional context, so evaluate that group in order.
            let preview = converted.count == 1 ? repair : nil
            let edit = preview ?? writingEdit(token.text, mirror: token.shown, after: preceding,
                                              model: target, earlier: earlierWord, submitting: submitting,
                                              rankSpelling: true)
            if let edit, insert.hasSuffix(edit.original) {
                corrections.formUnion(edit.corrections)
                insert.removeLast(edit.original.count)
                insert += edit.insert
                anchor = edit.original == token.text ? edit.insert : edit.insert.split(separator: " ").last.map(String.init)
            } else {
                anchor = token.text
            }
            if let anchor, anchor.allSatisfy(\.isLetter), !protected(anchor) {
                earlierWord = edit?.original.contains(" ") == true ? nil : preceding
                preceding = writing?.context(anchor, after: edit == nil ? preceding : nil, replacement: nil, model: target)
            } else {
                earlierWord = nil
                preceding = nil
            }
        }
        home = streak >= 2 ? active : nil
        streak = 0
        confirmed = 0
        active = 1 - active
        // Every token but the last is followed by the space that ended it.
        // One Backspace removes one code point, not one visible character:
        // a letter with a combining mark is several presses and several Backspaces.
        let deleteCount = converted.reduce(0) { $0 + $1.shown.unicodeScalars.count } + converted.count - 1
        let anchored = alone && converted.count >= 2 && anchor.map { insert.hasSuffix(" " + $0) } == true
        return LayoutReplacement(
            deleteCount: deleteCount,
            insert: insert,
            layout: active,
            original: converted.map(\.shown).joined(separator: " "),
            anchorOriginal: anchored ? converted.last?.shown : nil,
            anchorInsert: anchored ? anchor : nil, corrections: corrections)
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
    static let sentenceMarks = Set(".,!?…".unicodeScalars)
    static let technicalInitialisms: Set<String> = [
        "VPS", "RND", "RDP", "VPN", "SSH", "FTP", "TCP", "DNS", "SQL", "CLI", "SDK", "CSS", "MCP", "LLM", "GPT",
    ]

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
                          model: LayoutLanguageModel? = nil, russianPair: Bool = false) -> String {
        let from = Array(shown.unicodeScalars)
        var result = Array(other.unicodeScalars)
        if from.allSatisfy(edgePunctuation.contains) { return shown }
        if russianPair, let model, from.count == result.count, (2...64).contains(result.count) {
            preserveEdges(from, in: &result, model: model)
        } else if let model, from.count == result.count, result.count >= 2, let typed = from.last, typed == "," || typed == ".",
                  result.allSatisfy(script.isLetter) {
            // Other keyboard pairs keep their single-mark rule. On
            // Hebrew keyboards the comma key is a common word ending.
            let full = other.lowercased()
            let stripped = String(full.dropLast())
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

    /// Keep matched quotes and a whole punctuation run, including after
    /// a word whose last letter is itself on a punctuation key. Stop at
    /// the longest known reading so that "хлеб..." and "люблю." work too.
    private static func preserveEdges(_ shown: [Unicode.Scalar], in target: inout [Unicode.Scalar],
                                      model: LayoutLanguageModel) {
        guard let end = shown.last, edgePunctuation.contains(end) else { return }
        var start = 0, limit = shown.count
        if let quote = shown.first, quote == "\"" || quote == "'",
           let closing = shown.lastIndex(of: quote), closing > 1,
           shown[(closing + 1)...].allSatisfy(sentenceMarks.contains) {
            target[0] = quote
            target[closing] = quote
            start = 1
            limit = closing
        }
        while start < limit && !model.script.isLetter(target[start]) { start += 1 }
        while start < limit && !model.script.isLetter(target[limit - 1]) { limit -= 1 }
        guard limit - start >= 2, shown[limit - 1] == "," || shown[limit - 1] == ".",
              target[start..<limit].allSatisfy(model.script.isLetter) else { return }
        var word = String(String.UnicodeScalarView(target[start..<limit])).lowercased()
        // A comma immediately before ! or ? is far more likely the
        // letter б ("Раб!") than a second mark.
        if limit < shown.count, shown[limit - 1] == ",", shown[limit] == "!" || shown[limit] == "?" { return }
        let endOfWord = limit
        var keep = limit
        while limit > start + 1, shown[limit - 1] == "," || shown[limit - 1] == "." {
            let full = word
            word.removeLast()
            if model.knows(full) && (shown[limit - 1] != "," || !model.knows(word)
                                      || model.score(word: full) >= model.score(word: word)) { break }
            limit -= 1
            if model.knows(word) || (shown[limit] == "," && endOfWord == shown.count) { keep = limit }
        }
        for index in keep..<endOfWord { target[index] = shown[index] }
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
    static func looksTechnical(_ shown: String, numeric: Bool, russianPair: Bool) -> Bool {
        if shown.contains("://") || shown.hasPrefix("www.") || shown.hasPrefix("http") { return true }
        if russianPair && shown.utf8.allSatisfy({ $0 < 128 }) {
            if shown.contains("_") && !shown.hasPrefix("_") && !shown.hasSuffix("_") { return true }
            // Shift-2 is also a Russian quote at either edge of a word.
            if let at = shown.firstIndex(of: "@"), let before = shown[..<at].last,
               before.isLetter || before.isNumber, let after = shown[at...].dropFirst().first,
               after.isLetter || after.isNumber { return true }
            if shown.hasPrefix("/") && !shown.hasPrefix("//") && shown.dropFirst().contains("/") { return true }
            if let dot = shown.lastIndex(of: "."), shown[..<dot].count >= 2,
               technicalSuffixes.contains(shown[dot...].dropFirst().lowercased()) { return true }
        }
        var digits = false, latin = false
        for scalar in shown.unicodeScalars where scalar.isASCII {
            if scalar.value >= 48 && scalar.value <= 57 { digits = true }
            if LayoutScript.latin.isLetter(scalar) { latin = true }
        }
        return digits && latin && numeric
    }

    private static let technicalSuffixes: Set<String> = [
        "ru", "com", "org", "net", "io", "dev", "ai", "app", "me", "co", "xyz", "edu", "gov",
        "swift", "js", "ts", "py", "json", "md", "txt", "pdf", "jpg", "png", "html", "zip", "sh",
    ]
}
