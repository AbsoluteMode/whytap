import Foundation

/// A prediction has no access to the editor. The layout research tool can
/// continue to compile the decision core on its own, without any model files.
protocol WritingPredictor: AnyObject {
    func setActive(_ active: Bool, punctuation: Bool)
    var ready: Bool { get }
    func isCommand(_ prefix: String) -> Bool
    func predict(_ request: WritingRequest) -> WritingPrediction
}

struct WritingRequest {
    let words: [String]
    let spelling: Bool
    let revisit: Bool
    let commas: Bool
    var lead: SentenceLead = .start
    var context: [String] = []
}

struct WritingPrediction {
    var words: [String]?
    var required = Set<Int>()
    var vetoed = Set<Int>()
    var scores: [Float] = []
    var clauseGaps = Set<Int>()
}

/// The opening of a clause can outlive the last four words used by the short rules.
enum SentenceLead {
    case start, dependent, other

    static func classify(_ word: String) -> Self {
        switch word.lowercased() {
        case "if", "when", "although", "unless", "while", "before", "after", "whenever", "until", "once",
             "because", "since", "though", "если", "когда", "пока", "хотя", "поскольку", "чтобы":
            return .dependent
        default: return .other
        }
    }

    mutating func retire(_ word: String) {
        guard let end = word.last else { return }
        if ".!?…".contains(end) {
            self = .start
        } else if ",;:".contains(end) {
            self = .other
        } else if self == .start {
            self = .classify(word)
        }
    }
}

/// Three words for the standard predictor, eight older words for comma scoring.
/// Keep the actual characters, including any edits the host accepted. Never
/// reconstruct earlier text from the spelling rules' grammatical context.
// WHY: docs/decisions/2026-12-29-local-type-helper.md
struct WritingWindow {
    private var words: [String] = []
    private var context: [String] = []
    private var review = CommaReview()
    private var lead = SentenceLead.start
    private var revisit = false
    private(set) var command = false

    mutating func observeCommand(_ token: String, predictor: WritingPredictor) {
        guard !command, words.count == 1, let first = words.first,
            first.first?.isASCII == true, token.utf8.count <= 48
        else { return }
        if predictor.isCommand(first + " " + token) {
            command = true
            words.removeAll()
            context.removeAll()
            review = CommaReview()
            revisit = false
        }
    }

    mutating func changeLayout(betweenWords: Bool) {
        // A Latin product name can still provide the left side of «Mac, а ты».
        // A manual choice of keyboard is never a reason to respell that name.
        if !betweenWords {
            words.removeAll()
            context.removeAll()
            review = CommaReview()
            lead = .start
        }
        revisit = false
    }

    private static func eligible(_ word: String) -> Bool {
        guard !word.isEmpty, word.utf8.count <= 48 else { return false }
        if word.first?.isNumber == true {
            return word.drop(while: { $0.isNumber }).allSatisfy { "%₽$€".contains($0) }
        }
        if word.count > 2 && word.first == "`" && word.last == "`" { return true }
        guard word.first?.isLetter == true else { return false }
        let stem = word.prefix { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" }
        return word.dropFirst(stem.count).allSatisfy(LayoutWriting.marks.contains)
    }

    /// Keep an exact, read-only left neighbour for a Russian conjunction. A title,
    /// parenthetical or score ends the preceding prediction window. It must
    /// never make a URL, function call or line of dialogue eligible for editing.
    static func closedFragment(_ word: String) -> Bool {
        guard word.utf8.count <= 48, let end = word.last else { return false }
        if end.isNumber {
            let score = word.split(separator: ":", omittingEmptySubsequences: false)
            return score.count == 2 && score.allSatisfy { side in
                (1...3).contains(side.count) && side.utf8.allSatisfy { (48...57).contains($0) }
            }
        }
        let open: Character
        switch end {
        case "\"": open = "\""
        case "»": open = "«"
        case "”": open = "“"
        case "“": open = "„"
        case ")": open = "("
        case "]": open = "["
        default: return false
        }
        var body = word.dropLast()
        if body.first == open { body = body.dropFirst() }
        return body.first?.isLetter == true && body.last?.isLetter == true
            && body.allSatisfy { $0.isLetter || $0 == "-" }
    }

    /// Delay only an exact comma-only proposal whose left neighbour we
    /// actually observed. User commas and combined spelling edits stay intact.
    func shouldWait(_ edit: LayoutReplacement, for token: String) -> Bool {
        guard let previous = words.last, edit.corrections == .punctuation, edit.staysInLayout,
              CommaReview.canWait(token), edit.original == previous + " " + token
        else { return false }
        return edit.insert == previous + ", " + token
    }

    mutating func complete(
        _ typed: String, layout: Int, originalEdit: LayoutReplacement?, writing: LayoutWriting,
        predictor: WritingPredictor, submitting: Bool, language: LayoutLanguageModel, deferredRule: Bool,
        protected: (String) -> Bool
    ) -> LayoutReplacement? {
        func excluded(_ word: String) -> Bool {
            protected(word) || word.split(whereSeparator: { !$0.isLetter }).contains { protected(String($0)) }
        }
        guard !command else { return nil }
        if let edit = originalEdit,
            edit.corrections.contains(.layout) || edit.original != typed || edit.insert.contains(" ")
        {
            // An existing multi-word decision owns the entire edit and undo.
            let terms = edit.insert.split(separator: " ").suffix(3).map(String.init)
            lead = .other
            context.removeAll()
            review = CommaReview()
            words = terms.allSatisfy { Self.eligible($0) && !excluded($0) } ? terms : []
            revisit = false
            return nil
        }
        let current = originalEdit?.insert ?? typed
        guard Self.eligible(current), !excluded(typed), !excluded(current) else {
            let old = self
            self = WritingWindow()
            if writing.punctuation, originalEdit == nil, Self.closedFragment(current), !excluded(current) {
                context = Array((old.context + old.words).suffix(8))
                words = [current]
                lead = .other
            }
            return nil
        }
        if words.count == 1, !Self.eligible(words[0]) {
            switch current.lowercased() {
            case "а", "но": context.removeAll()
            case "и", "или": break
            default: self = WritingWindow()
            }
        }
        if words.contains(where: excluded) || context.contains(where: excluded) { self = WritingWindow() }
        let short = words + [current]
        let input = context + short
        // An undo protects the whole span, including from later suggestions
        // that would change just one word inside it.
        if input.indices.suffix(CommaReview.linkReach + 1).contains(where: { protected(input.suffix(from: $0).joined(separator: " ")) }) {
            self = WritingWindow()
            return nil
        }
        let spelling = writing.typos && !submitting && originalEdit == nil
        let commas = writing.punctuation && !words.isEmpty
        let canRevisit = spelling && revisit
        var accepted = input
        defer {
            let updated = accepted.flatMap { $0.split(separator: " ") }.map(String.init)
            for retired in updated.dropFirst(context.count).dropLast(3) { lead.retire(retired) }
            context = writing.punctuation ? Array(updated.dropLast(3).suffix(8)) : []
            words = Array(updated.suffix(3))
            if updated.count != input.count { review = CommaReview() }
            revisit = spelling && accepted.last == current
        }
        guard spelling || commas, !submitting || originalEdit == nil else { return nil }
        let check = commas && !submitting
        let prediction = predictor.predict(WritingRequest(
            words: short, spelling: spelling, revisit: canRevisit, commas: commas, lead: lead,
            context: check ? input : []))
        var proposed = context + (prediction.words ?? short)
        guard proposed.count == input.count else { review = CommaReview(); return nil }
        if check {
            review.reconsider(input, prediction: prediction, deferredRule: deferredRule, proposed: &proposed)
        }
        guard let first = input.indices.first(where: { proposed[$0] != input[$0] }) else { return nil }
        let last = input.count - 1
        var changes = originalEdit?.corrections ?? []
        for i in first...last where proposed[i] != input[i] {
            var value = proposed[i]
            if i < last, !input[i].hasSuffix(","), value.hasSuffix(",") {
                let age = last - i
                guard commas, age <= (check ? CommaReview.linkReach : 2),
                      input[i].last.map(LayoutWriting.marks.contains) == false else { return nil }
                if age > CommaReview.modelReach || Self.closedFragment(input[i]) {
                    let next = input[i + 1].lowercased()
                    let conjunction = ["а", "но"].contains(next) && age <= 2
                    let clause = ["и", "или"].contains(next) && prediction.clauseGaps.contains(age)
                    guard conjunction || clause else { return nil }
                }
                changes.insert(.punctuation)
                value.removeLast()
            }
            if value != input[i] {
                guard spelling, i == last || (i == last - 1 && canRevisit),
                    Self.isSpellingChange(from: input[i], to: value), !excluded(value),
                    !language.protectsInput(input[i].lowercased()), !LayoutSpelling.isCommonSlip(input[i])
                else { return nil }
                changes.insert(.typos)
            }
        }
        // Return can send immediately. The only new submission case is a
        // comma before an explicit conjunction with a completed right word.
        if submitting {
            guard first == last - 2, changes == .punctuation,
                ["а", "но"].contains(input[last - 1].lowercased()),
                proposed[last - 1] == input[last - 1]
            else { return nil }
        }
        let original = (input.dropLast().dropFirst(first) + [typed]).joined(separator: " ")
        let insert = proposed.dropFirst(first).joined(separator: " ")
        guard !changes.isEmpty, original != insert, !protected(original), original.utf16.count <= 64,
              insert.utf16.count <= 64 else { return nil }
        accepted = proposed
        return LayoutReplacement(
            deleteCount: original.unicodeScalars.count, insert: insert, layout: layout,
            original: original, staysInLayout: true, corrections: changes)
    }

    /// The model can split one word or add an apostrophe. It cannot replace
    /// a URL, change alphabets, change a number, or touch a typed mark.
    private static func isSpellingChange(from original: String, to suggested: String) -> Bool {
        let stem = original.prefix { $0.isLetter || $0 == "'" }
        let marks = original.dropFirst(stem.count)
        guard (2...23).contains(stem.count), marks.allSatisfy(LayoutWriting.marks.contains), suggested.hasSuffix(marks),
            suggested.utf8.count <= 64
        else { return false }
        let body = suggested.dropLast(marks.count)
        if stem.first?.isUppercase == true && (body.contains(" ") || body.first?.isUppercase != true) { return false }
        // A split or an apostrophe may add a separator. All other changes
        // must stay within the spelling ranker's two-edit candidate set.
        let source = stem.lowercased().filter { $0 != "'" }
        let target = body.lowercased().filter { $0 != "'" && $0 != " " && $0 != "-" }
        guard !target.isEmpty, abs(source.count - target.count) <= 2,
            target.difference(from: source).count <= 4
        else { return false }
        let parts = body.split(separator: " ", omittingEmptySubsequences: false)
        let script: LayoutScript = stem.first?.isASCII == true ? .latin : .native
        return (1...2).contains(parts.count)
            && parts.allSatisfy { part in
                !part.isEmpty && part.first?.isLetter == true
                    && part.unicodeScalars.allSatisfy {
                        script.isLetter($0) || (script == .latin && $0 == "'") || $0 == "-"
                    }
            }
    }
}
