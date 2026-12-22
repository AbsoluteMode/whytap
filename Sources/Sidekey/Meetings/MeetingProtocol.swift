import CryptoKit
import Foundation

/// A task's identity is local to its meeting. Inserting or reordering other
/// bullets must not detach a card from the To-do it created.
struct MeetingTask: Identifiable, Equatable, Sendable {
    let id: String
    let task: String
    let assignee: String?
    let deadline: String?
    let comment: String?

    var metadata: String {
        [assignee, deadline].compactMap { $0 }.joined(separator: " · ")
    }

    /// Keep the exact key already stored by MeetingTaskTodo, without retaining
    /// the old task text after a correction.
    static func originalID(text: String, occurrence: Int) -> String {
        let key = "task-\(occurrence)-\(text)".precomposedStringWithCanonicalMapping
        return Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }
}

/// A decision or "other" item: free text + optional model comment. Shared shape
/// for the `accepted_decisions` and `another_question` sections.
struct MeetingProtocolItem: Identifiable, Equatable {
    let id: String
    let text: String
    let comment: String?
}

/// Structured meeting protocol parsed from the canonical note markdown the
/// summary LLM emits (see `MeetingProtocolParser`). Mirrors the schema:
/// `meeting_name`, `meeting_description`, `tasks`, `accepted_decisions`,
/// `another_question`.
struct MeetingProtocol: Equatable {
    let name: String
    let description: String
    let tasks: [MeetingTask]
    let decisions: [MeetingProtocolItem]
    let other: [MeetingProtocolItem]
    /// The H2 labels as the model emitted them, in order (tasks, decisions,
    /// other). Localized by the summary LLM per meeting language; the view shows
    /// them verbatim with an English fallback.
    let sectionHeaders: [String]

    /// A handwritten paragraph inside a section or a fourth section cannot be
    /// rebuilt from the three typed lists. Keep the original text for export.
    var hasAdditionalContent = false

    func header(at index: Int, fallback: String) -> String {
        guard sectionHeaders.indices.contains(index) else { return fallback }
        let h = sectionHeaders[index].trimmingCharacters(in: .whitespaces)
        return h.isEmpty ? fallback : h
    }
}

/// Parses the canonical protocol markdown into a `MeetingProtocol`.
///
/// Canonical format (LLM-generated; also human-editable). The leading HTML
/// comment marker reliably distinguishes a structured protocol from a legacy /
/// freely-edited note — without it, `parse` returns nil and the caller falls
/// back to the generic markdown renderer.
///
/// ```
/// <!-- protocol:v1 -->
/// # Meeting name
///
/// Short description of what the meeting was about.
///
/// ## Tasks
/// - Ship the onboarding PR — Maxim — Fri Jun 13
///   - needs design review first
/// - Draft the pricing doc — Anna
///
/// ## Decisions
/// - Go with Paddle for billing
///   - revisit fees in Q4
///
/// ## Other
/// - Open question: do we need SOC2 this year?
/// ```
///
/// Sections are keyed by **order** (1st H2 = tasks, 2nd = decisions, 3rd =
/// other) so localized headers (Задачи / Решения / Прочее) parse identically;
/// the summary prompt always emits the three sections in this order. Task fields are
/// split on " — " (task — assignee — deadline; trailing fields optional).
/// Indented sub-bullets attach as the preceding item's comment.
enum MeetingProtocolParser {

    static let marker = "<!-- protocol:v1 -->"
    static let fieldDelimiter = " — "

    private struct Bullet {
        var text: String
        let line: Int
        var comment: String?
        var commentLine: Int?
        var savedID: String?
    }

    static func parse(_ markdown: String) -> MeetingProtocol? {
        parseLines(markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline))?.note
    }

    private static func parseLines(_ rawLines: [Substring]) -> (note: MeetingProtocol, bullets: [Bullet])? {
        guard rawLines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == marker }) else {
            return nil
        }

        var hasAdditionalContent = false
        var name = ""
        var descriptionLines: [String] = []
        // Section buckets in canonical order: 0 tasks, 1 decisions, 2 other.
        var sections: [[Bullet]] = []
        var headers: [String] = []
        var currentSection = -1  // -1 = before first H2 (description region)

        for (index, raw) in rawLines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == marker || trimmed.isEmpty { continue }

            if trimmed.hasPrefix("# ") {
                if !name.isEmpty || currentSection >= 0 { hasAdditionalContent = true }
                name = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if trimmed.hasPrefix("## ") {
                headers.append(String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces))
                sections.append([])
                currentSection = sections.count - 1
                continue
            }

            // Indented sub-bullet -> comment on the preceding item.
            let isIndented = raw.first == " " || raw.first == "\t"
            if isIndented, let bulletText = bulletBody(trimmed),
               currentSection >= 0, !sections[currentSection].isEmpty {
                let last = sections[currentSection].count - 1
                if sections[currentSection][last].comment != nil { hasAdditionalContent = true }
                sections[currentSection][last].comment = bulletText
                sections[currentSection][last].commentLine = index
                continue
            }

            if let bulletText = bulletBody(trimmed) {
                if currentSection >= 0 {
                    sections[currentSection].append(Bullet(text: bulletText, line: index))
                } else {
                    hasAdditionalContent = true
                }
                continue
            }

            // Plain prose before the first section = description.
            if currentSection == -1 {
                descriptionLines.append(trimmed)
            } else {
                hasAdditionalContent = true
            }
        }

        // Older prompts required this exact sentinel. Never discard an
        // edited task, a comment, or a word in a longer list.
        for index in sections.indices where sections[index].count == 1 {
            let item = sections[index][0]
            if item.text == "None", item.comment == nil { sections[index] = [] }
        }

        // Reserve edited IDs first. If one of two identical lines is renamed,
        // its sibling must keep its own occurrence, even after reordering.
        var bullets = sections.first ?? []
        var reserved = Set<String>()
        for index in bullets.indices {
            let text = bullets[index].text
            guard text.hasSuffix(" -->"), let start = text.range(of: idPrefix, options: .backwards) else { continue }
            let token = String(text[start.upperBound...].dropLast(4))
            guard let digest = Data(base64Encoded: token), digest.count == 32,
                  digest.base64EncodedString() == token else { continue }
            bullets[index].text = String(text[..<start.lowerBound])
            if reserved.insert(token).inserted { bullets[index].savedID = token }
        }
        var occurrences: [String: Int] = [:]
        let tasks = bullets.map { entry -> MeetingTask in
            if let id = entry.savedID { return makeTask(id: id, entry: entry) }
            while true {
                let occurrence = occurrences[entry.text, default: 0]
                occurrences[entry.text] = occurrence + 1
                let candidate = MeetingTask.originalID(text: entry.text, occurrence: occurrence)
                if reserved.insert(candidate).inserted { return makeTask(id: candidate, entry: entry) }
            }
        }
        let decisions = (sections.indices.contains(1) ? sections[1] : []).enumerated().map { idx, entry in
            MeetingProtocolItem(id: "decision-\(idx)-\(entry.text)", text: entry.text, comment: entry.comment)
        }
        let other = (sections.indices.contains(2) ? sections[2] : []).enumerated().map { idx, entry in
            MeetingProtocolItem(id: "other-\(idx)-\(entry.text)", text: entry.text, comment: entry.comment)
        }

        let note = MeetingProtocol(
            name: name,
            description: descriptionLines.joined(separator: " "),
            tasks: tasks,
            decisions: decisions,
            other: other,
            sectionHeaders: headers,
            hasAdditionalContent: hasAdditionalContent || headers.count > 3
        )
        return (note, bullets)
    }

    // MARK: - Helpers

    /// Strip a leading bullet marker (`- `, `* `, `+ `); nil if not a bullet.
    private static func bulletBody(_ line: String) -> String? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static let idPrefix = " <!-- task:"

    static func editableMarkdown(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: #"(?m) <!-- task:[a-zA-Z0-9+/]{43}= -->(?=[ \t]*$)"#,
                                      with: "", options: .regularExpression)
    }

    /// Full-note edits see plain Markdown. Reattach hidden IDs by bullet text
    /// and occurrence, so adding a paragraph or reordering tasks is safe.
    static func preservingTaskIDs(in draft: String, from stored: String) -> String {
        let lines = draft.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard stored.contains(idPrefix),
              let old = parseLines(stored.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)),
              let new = parseLines(lines) else { return draft }
        var matches = Dictionary(grouping: old.bullets.indices.reversed(), by: { old.bullets[$0].text })
        let sources = new.bullets.map { matches[$0.text]?.popLast() }
        let reused = Set(sources.compactMap { $0 })
        var result = draft
        for index in new.bullets.indices.reversed() {
            let bullet = new.bullets[index]
            // A direct rename at the same position in the full editor.
            let rename = old.bullets.count == new.bullets.count && !reused.contains(index)
            guard let source = sources[index] ?? (rename ? index : nil),
                  let id = old.bullets[source].savedID, bullet.savedID == nil else { continue }
            result.insert(contentsOf: "\(idPrefix)\(id) -->", at: lines[bullet.line].endIndex)
        }
        return result
    }

    private static func makeTask(id: String, entry: Bullet) -> MeetingTask {
        let parts = entry.text.components(separatedBy: fieldDelimiter).map { part in
            entry.savedID == nil ? part : part.replacingOccurrences(of: "\\—", with: "—")
        }
        let task = parts[0].trimmingCharacters(in: .whitespaces)
        let assignee = parts.count > 1 ? nonEmpty(parts[1]) : nil
        let deadline = parts.count > 2 ? nonEmpty(parts.dropFirst(2).joined(separator: fieldDelimiter)) : nil
        return MeetingTask(
            id: id,
            task: task,
            assignee: assignee,
            deadline: deadline,
            comment: entry.comment
        )
    }

    /// Patch only this bullet and its comment. A regenerated protocol would
    /// lose hand-written paragraphs, original headings and indentation.
    static func replacing(_ original: MeetingTask, with updated: MeetingTask, in markdown: String) -> String? {
        let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard updated.id == original.id, !updated.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let parsed = parseLines(lines), let index = parsed.note.tasks.firstIndex(of: original) else { return nil }
        let entry = parsed.bullets[index]
        let line = lines[entry.line]
        let newline = line.endIndex == markdown.endIndex ? "\n" : String(markdown[line.endIndex])
        var fields = [updated.task]
        if updated.assignee != nil || updated.deadline != nil { fields.append(updated.assignee ?? "") }
        if let deadline = updated.deadline { fields.append(deadline) }
        guard (fields + [updated.comment ?? ""]).allSatisfy({ !$0.contains(where: \.isNewline) }) else { return nil }
        var body = fields.map { $0.replacingOccurrences(of: "—", with: "\\—") }.joined(separator: fieldDelimiter)
        body += "\(idPrefix)\(updated.id) -->"
        var result = markdown
        if original.comment != updated.comment {
            if let number = entry.commentLine {
                let comment = lines[number]
                if let value = updated.comment {
                    result.replaceSubrange(bodyRange(of: comment), with: value)
                } else {
                    result.removeSubrange(lines[number - 1].endIndex..<comment.endIndex)
                }
            } else if let value = updated.comment {
                body += "\(newline)  - \(value)"
            }
        }
        result.replaceSubrange(bodyRange(of: line), with: body)
        return result
    }

    private static func bodyRange(of line: Substring) -> Range<String.Index> {
        let marker = line.drop(while: \.isWhitespace).dropFirst(2)
        return marker.drop(while: \.isWhitespace).startIndex..<line.endIndex
    }

    private static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
}
