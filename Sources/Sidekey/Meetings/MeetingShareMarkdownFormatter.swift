import Foundation

/// Keep typed fields until formatting. If a protocol has handwritten passages
/// that the three lists cannot represent, preserve the complete visible text.
enum MeetingExportSource {
    case structured(MeetingProtocol)
    case freeform(String)

    init(_ markdown: String) {
        let source = NoteMarkdownStripper.stripTranscript(markdown).trimmingCharacters(in: .whitespacesAndNewlines)
        if let note = MeetingProtocolParser.parse(source), !note.hasAdditionalContent {
            self = .structured(note)
            return
        }
        let visible = MeetingProtocolParser.editableMarkdown(source)
        let plain = visible == source ? visible : visible.replacingOccurrences(of: "\\—", with: "—")
        self = .freeform(plain.replacingOccurrences(of: MeetingProtocolParser.marker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

enum MeetingShareMarkdownFormatter {
    enum Layout { case share, download }

    static func format(noteMarkdown: String) -> String {
        // Share follows the reader's three lists. Only Download previews
        // handwritten paragraphs and extra sections before exporting them.
        let source = NoteMarkdownStripper.stripTranscript(noteMarkdown)
        if let note = MeetingProtocolParser.parse(source) {
            return format(note, layout: .share)
        }
        // A misplaced marker inside the transcript must not turn a structured
        // note into a raw Markdown share.
        if source != noteMarkdown, MeetingProtocolParser.parse(noteMarkdown) != nil { return "" }
        return format(MeetingExportSource(source), layout: .share)
    }

    static func format(_ source: MeetingExportSource, layout: Layout) -> String {
        switch source {
        case .structured(let note): return format(note, layout: layout)
        case .freeform(let text): return text
        }
    }

    private static func format(_ note: MeetingProtocol, layout: Layout) -> String {
        var blocks: [String] = []

        let name = note.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            blocks.append("# \(name)")
        }

        let description = note.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty {
            blocks.append(description)
        }

        // Share keeps its established checklist. The downloadable copy uses
        // the reader's order and the meeting's own language throughout.
        let decisions = section(title: note.header(at: 1, fallback: "Decisions"), items: note.decisions)
        if layout == .download, !note.decisions.isEmpty { blocks.append(decisions) }

        if !note.tasks.isEmpty {
            var lines = ["## \(note.header(at: 0, fallback: "Tasks"))"]
            for task in note.tasks {
                lines.append("- [ ] \(task.task)")
                switch layout {
                case .share:
                    appendMetadata("Assignee", task.assignee, to: &lines)
                    appendMetadata("Deadline", task.deadline, to: &lines)
                    appendMetadata("Notes", task.comment, to: &lines)
                case .download:
                    appendMetadata(nil, task.comment, to: &lines)
                    appendMetadata(nil, task.metadata, to: &lines)
                }
            }
            blocks.append(lines.joined(separator: "\n"))
        }

        if layout == .share, !note.decisions.isEmpty { blocks.append(decisions) }

        if !note.other.isEmpty {
            blocks.append(section(
                title: note.header(at: 2, fallback: "Other"),
                items: note.other
            ))
        }

        return blocks.joined(separator: "\n\n")
    }

    private static func section(title: String, items: [MeetingProtocolItem]) -> String {
        var lines = ["## \(title)"]
        for item in items {
            lines.append("- \(item.text)")
            appendMetadata(nil, item.comment, to: &lines)
        }
        return lines.joined(separator: "\n")
    }

    private static func appendMetadata(_ label: String?, _ value: String?, to lines: inout [String]) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return
        }
        if let label {
            lines.append("  - \(label): \(value)")
        } else {
            lines.append("  - \(value)")
        }
    }
}
