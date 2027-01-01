import Foundation

/// A prediction has no access to the editor. The layout research tool can
/// continue to compile the decision core on its own, without any model files.
protocol WritingPredictor: AnyObject {
    func setActive(_ active: Bool)
    var ready: Bool { get }
    func isCommand(_ prefix: String) -> Bool
    func predict(_ words: [String], spelling: Bool, revisit: Bool, commas: Bool) -> [String]?
}

/// At most three completed words from this uninterrupted stretch of typing.
/// Keep the actual characters, including any edits the host accepted. Never
/// reconstruct earlier text from the spelling rules' grammatical context.
// WHY: docs/decisions/2026-12-29-local-type-helper.md
struct WritingWindow {
    private var words: [String] = []
    private var revisit = false
    private(set) var command = false

    mutating func observeCommand(_ token: String, predictor: WritingPredictor) {
        guard !command, words.count == 1, let first = words.first,
            first.first?.isASCII == true, token.utf8.count <= 48
        else { return }
        if predictor.isCommand(first + " " + token) {
            command = true
            words.removeAll()
            revisit = false
        }
    }

    mutating func changeLayout(betweenWords: Bool) {
        // A Latin product name can still provide the left side of «Mac, а ты».
        // A manual choice of keyboard is never a reason to respell that name.
        if !betweenWords { words.removeAll() }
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

    mutating func complete(
        _ typed: String, layout: Int, originalEdit: LayoutReplacement?, writing: LayoutWriting,
        predictor: WritingPredictor, submitting: Bool, language: LayoutLanguageModel,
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
            words = terms.allSatisfy { Self.eligible($0) && !excluded($0) } ? terms : []
            revisit = false
            return nil
        }
        let current = originalEdit?.insert ?? typed
        guard Self.eligible(current), !excluded(typed), !excluded(current) else {
            self = WritingWindow()
            return nil
        }
        if words.contains(where: excluded) { self = WritingWindow() }
        let input = words + [current]
        // An undo protects the whole span, including from later suggestions
        // that would change just one word inside it.
        if input.indices.contains(where: { protected(input.suffix(from: $0).joined(separator: " ")) }) {
            self = WritingWindow()
            return nil
        }
        let spelling = writing.typos && !submitting && originalEdit == nil
        let commas = writing.punctuation && !words.isEmpty
        let canRevisit = spelling && revisit
        var accepted = input
        defer {
            words = accepted.flatMap { $0.split(separator: " ") }.suffix(3).map(String.init)
            revisit = spelling && accepted.last == current
        }
        guard spelling || commas, !submitting || originalEdit == nil,
            let proposed = predictor.predict(input, spelling: spelling, revisit: canRevisit, commas: commas),
            proposed.count == input.count, let first = input.indices.first(where: { proposed[$0] != input[$0] })
        else { return nil }
        let last = input.count - 1
        var changes = originalEdit?.corrections ?? []
        for i in first...last where proposed[i] != input[i] {
            var value = proposed[i]
            if i < last, !input[i].hasSuffix(","), value.hasSuffix(",") {
                guard commas, i >= last - 2 else { return nil }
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
        let original = (words.dropFirst(first) + [typed]).joined(separator: " ")
        let insert = proposed.dropFirst(first).joined(separator: " ")
        guard !changes.isEmpty, original != insert, !protected(original), original.utf16.count <= 64 else { return nil }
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
