import Foundation

/// The app supplies a short window of completed words. The physical keyboard
/// scorer has already decided the layout and applied its deterministic rules.
/// Instances are serially owned by the caller, never shared across sessions.
package final class LiveWritingModel {
    private let db: Lexicon
    private let net: WordNetwork

    package init(directory: URL) throws {
        let folder = ModelFolder(folder: directory)
        db = try Lexicon(folder)
        net = try WordNetwork(folder)
        // Warm up Accelerate and the regular expressions away from the keyboard.
        _ = predict(["я", "хочу", "но", "немогу"], spelling: true, revisit: false, commas: true)
    }

    /// Once a definite command prefix is seen, further arguments on this line
    /// stay literal even when the short context window moves past the prefix.
    package static func isCommand(_ prefix: String) -> Bool {
        Pattern.command.has(prefix) || Pattern.syntax.has(prefix) || Pattern.source.has(prefix)
    }

    /// Entries stay aligned with the input even when one word is split in two.
    /// The host decides which suffix may be edited and checks it against the field.
    package func predict(_ words: [String], spelling: Bool, revisit: Bool, commas: Bool) -> [String]? {
        guard (1...4).contains(words.count), spelling || commas,
            words.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 48 && !$0.contains(where: \.isWhitespace) })
        else { return nil }
        defer {
            db.clearInput()
            net.tokenizer.clearInput()
        }
        var result = words
        let last = words.count - 1
        if spelling {
            let prefix = words.dropLast().suffix(2).joined(separator: " ")
            let lead = prefix.isEmpty ? "" : prefix + " "
            let block = TextBlock(lead + words[last])
            let fixed = Speller(db: db, net: net, protected: [], live: true).correct(block, modes: .typos)
            let typed = words[last]
            let shortRussian = lead.isEmpty && typed.count <= 5 && script(typed) == .ru
            let abbreviation = typed.count <= 2 && script(typed) == .en
            if fixed != block.value, fixed.hasPrefix(lead), !shortRussian, !abbreviation {
                result[last] = String(fixed.dropFirst(lead.count))
            } else if revisit, last > 0, let prior = revisedPrevious(words) {
                result[last - 1] = prior
            }
        }
        if commas, last > 0 {
            let gaps = commaLocations(TextBlock(result.joined(separator: " ")), net: net)
            Self.insertCommas(in: &result, at: gaps)
        }
        return result == words ? nil : result
    }

    /// Under load the cheap conjunction decision can still run independently.
    /// It never uses a model cache or touches a spelling candidate.
    package static func conjunctionsOnly(_ words: [String]) -> [String]? {
        guard (2...4).contains(words.count), words.allSatisfy({ $0.utf8.count <= 48 }),
            words.suffix(2).contains(where: { ["а", "но"].contains($0.lowercased()) })
        else { return nil }
        let block = TextBlock(words.joined(separator: " "))
        var edits: [Change] = []
        Conjunctions.apply(to: block, protected: [], edits: &edits)
        var result = words
        insertCommas(in: &result, at: Set(edits.map { $0.range.location }))
        return result == words ? nil : result
    }

    private static func insertCommas(in result: inout [String], at gaps: Set<Int>) {
        var edge = -1
        for i in result.indices.dropLast() {
            edge += result[i].utf16.count + 1
            if i >= result.count - 3, gaps.contains(edge), result[i].last != "," {
                result[i].append(",")
            }
        }
    }

    /// Only revisit an unresolved neighbour once, with its first right context.
    /// Reject a prediction that also rewrites any other word.
    private func revisedPrevious(_ words: [String]) -> String? {
        let token = words[words.count - 2]
        let next = words[words.count - 1]
        let left = words.dropLast(2)
        guard (2...23).contains(token.count), let language = script(token), !token.upperCaseOnly else { return nil }
        let w = token.lowercased()
        if language == .en && w.count <= 2 && next.count <= 2 { return nil }
        let opener = w == "im" && left.isEmpty
        if !opener && db.stable(w, []) { return nil }
        if (db.safe(w) || db.knownForm(w)) && (language == .ru || w.count >= 5) { return nil }
        let shortRU =
            language == .ru && w.count == 3 && !left.isEmpty && db.info(w).freq == 0 && !db.russianShort.contains(w)
            && token.lowerCaseOnly && script(next) == .ru && left.last.map { script($0) == .ru } == true
        if language == .ru && !shortRU && (db.info(w).ranked || w.count < 4) { return nil }
        let prefix = left.isEmpty ? "" : left.joined(separator: " ") + " "
        let suffix = " " + next
        let block = TextBlock(prefix + token + suffix)
        let text = Speller(db: db, net: net, protected: [], live: false).correct(block, modes: .typos)
        guard text != block.value, text.hasPrefix(prefix), text.hasSuffix(suffix),
            text.count > prefix.count + suffix.count
        else { return nil }
        let candidate = String(text.dropFirst(prefix.count).dropLast(suffix.count))
        if opener && candidate.lowercased() != "i'm" { return nil }
        if shortRU && !(candidate.count == 4 && candidate.hasPrefix(w)) { return nil }
        let parts = candidate.components(separatedBy: " ")
        guard (1...2).contains(parts.count), parts.allSatisfy({ script($0) == language }) else { return nil }
        return candidate
    }
}
