import Foundation

/// The only successful completion of a native Agent turn. Presentation is
/// validated locally even when an endpoint ignores strict tool schemas.
/// WHY: .project-docs/decisions/2026-10-22-native-agent.md (Structured completion)
struct NativeAgentFinalAnswer {
    static let toolName = "finish_answer"
    /// Text the user asked to use: shown first as an Insert card that pastes
    /// into the field they came from. Required in the strict schema so the
    /// model decides every turn; a missing value (endpoints that ignore strict
    /// schemas) means none. WHY: .project-docs/decisions/2026-11-22-agent-insert-card.md
    static let insertField = "insert_text"
    static let actionWarning = " Earlier file edits, commands or Whytap changes may have completed; check before retrying."
    enum Status: String, CaseIterable { case answered, unverified, needs_clarification, done }
    let status: Status
    let answer: String
    /// The explicit insert_text card, also first in `actions`; nil when none.
    let insert: ActionItem?
    let actions: UsefulActionsBlock

    var visibleText: String {
        switch status {
        case .answered, .done: return answer
        case .unverified: return "Couldn’t verify\n\n" + answer
        case .needs_clarification: return "Clarification needed\n\n" + answer
        }
    }

    static var definition: [String: Any] {
        let string: [String: Any] = ["type": "string"]
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
        }
        let source = object(["title": string, "url": string])
        let path = object(["type": ["type": "string", "enum": ["path"]], "path": string, "description": string])
        let copy = object(["type": ["type": "string", "enum": ["copy"]], "text": string, "description": string])
        return ["name": toolName, "strict": true,
                "description": "Finish the turn with the requested answer and at most 20 cards across sources and actions. Call alone, after all evidence and actions have completed. Does not open or execute cards.",
                "parameters": object([
                    "status": ["type": "string", "enum": Status.allCases.map(\.rawValue),
                               "description": "Use unverified when evidence cannot confirm the requested fact; needs_clarification when essential user information is missing. Use done only after verified action-only success with empty answer, insert_text, sources and actions."],
                    "answer": ["type": "string", "description": "Empty for done only. Otherwise a direct, nonempty answer rendered as Markdown in a ~320pt panel. Lead with a plain conclusion. A simple factual question gets 1-3 sentences only. Otherwise use compact tables, numbered steps, fenced code and at most one NOTE or WARNING callout where useful. Explain uncertainty when applicable. Put links in sources."],
                    "sources": ["type": "array", "items": source, "description": "Supporting public HTTP(S) links with short titles; empty when no sources are needed."],
                    insertField: ["type": "string", "description": "Ready-to-paste plain text shown first as the Insert card, which pastes into the field the user came from and replaces their selection there. The complete result when the user gave text (selected or in the request) and asked to rewrite, shorten, translate, fix or reformat it, or asked for a message or reply to send; the one exact shell command when they asked how to install, update, run or configure something. No Markdown fence, quotes or commentary. Empty string when nothing is meant to be pasted."],
                    "actions": ["type": "array", "items": ["anyOf": [path, copy]],
                                "description": "Verified absolute paths, or further commands and snippets beyond insert_text, with short descriptions; empty when none are needed."]
                ])]
    }

    /// Custom servers get the same closed object plus the cross-field rule.
    /// Keep the shared strict schema portable and still validate locally if
    /// the server ignores conditional keywords.
    static func enforcingDoneForServer(_ tool: [String: Any]) -> [String: Any] {
        guard tool["name"] as? String == toolName, var parameters = tool["parameters"] as? [String: Any] else {
            return tool
        }
        let emptyText = ["const": ""]
        let emptyCards = ["maxItems": 0]
        parameters["if"] = ["properties": ["status": ["const": Status.done.rawValue]]]
        parameters["then"] = ["properties": [
            "answer": emptyText, insertField: emptyText, "sources": emptyCards, "actions": emptyCards
        ] as [String: Any]]
        var result = tool
        result["parameters"] = parameters
        return result
    }

    /// `openAICitations`: the turn ran on OpenAI (directly or an `openai/`
    /// model on OpenRouter), whose built-in search can leave its citation
    /// markup in the text. `anthropicCitations`: the turn ran on a Claude
    /// model, which after its web search can copy its citation tags
    /// (`<cite index="1-9">`) into finish_answer. Other output is never touched.
    init(arguments: [String: Any], openAICitations: Bool = true, anthropicCitations: Bool = false) throws {
        let clean: (String) -> String = { openAICitations ? Self.withoutProviderCitationMarks($0) : $0 }
        let root = Self.toolName
        let rawStatus = try Self.string("status", in: arguments, at: root)
        guard let status = Status(rawValue: rawStatus) else {
            throw Self.invalid("\(root).status must be answered, unverified, needs_clarification or done.")
        }
        let answer = try Self.string("answer", in: arguments, at: root)
        let sources = try Self.cards(arguments["sources"], at: "\(root).sources")
        let actions = try Self.cards(arguments["actions"], at: "\(root).actions")
        guard arguments.keys.allSatisfy(["status", "answer", "sources", "actions", Self.insertField].contains) else {
            throw Self.invalid("\(root) has an unexpected field. Only status, answer, sources, actions and insert_text are allowed.")
        }
        guard sources.count + actions.count <= 20 else {
            throw Self.invalid("\(root).sources and actions contain more than 20 cards in total.")
        }
        // Claude's citation tags are cleaned from the prose only: Insert and
        // Copy payloads are literal (they may be HTML with a <cite> of its own).
        let prose = anthropicCitations ? Self.withoutCitationTags(answer) : answer
        let text = clean(prose).trimmingCharacters(in: .whitespacesAndNewlines)
        let insertField = (arguments[Self.insertField] as? String).map(clean) ?? arguments[Self.insertField]
        if status == .done {
            if !answer.isEmpty { throw Self.invalid("\(root).answer must be empty for status done.") }
            if !sources.isEmpty { throw Self.invalid("\(root).sources must be empty for status done.") }
            if !actions.isEmpty { throw Self.invalid("\(root).actions must be empty for status done.") }
            if let raw = arguments[Self.insertField], raw as? String != "" {
                throw Self.invalid("\(root).insert_text must be an empty string for status done.")
            }
        } else {
            guard !text.isEmpty else { throw Self.invalid("\(root).answer is empty.") }
            guard text.count <= 32_000 else { throw Self.invalid("\(root).answer exceeds 32,000 characters.") }
            guard Self.hasAnswerContent(text, hasSources: !sources.isEmpty) else {
                throw Self.invalid("\(root).answer has no answer text beyond links, headings or punctuation.")
            }
        }
        let insert: String
        switch insertField {
        case nil, is NSNull: insert = ""
        case let value as String: insert = Self.pasteText(value)
        default: throw Self.expected("a string", at: "\(root).insert_text", received: insertField)
        }
        guard insert.count <= 32_000 else { throw Self.invalid("\(root).insert_text exceeds 32,000 characters.") }
        var links: [ActionItem] = []
        var items: [ActionItem] = insert.isEmpty ? [] : [.copy(text: insert, description: nil)]
        for (index, source) in sources.enumerated() {
            let field = "\(root).sources[\(index)]"
            let title = try Self.string("title", in: source, at: field)
            let raw = try Self.string("url", in: source, at: field)
            guard source.count == 2 else { throw Self.invalid("\(field) accepts only title and url.") }
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Self.invalid("\(field).title is empty.")
            }
            guard raw.count <= 4096 else { throw Self.invalid("\(field).url exceeds 4,096 characters.") }
            guard !raw.contains(where: { $0.isWhitespace }) else { throw Self.invalid("\(field).url contains whitespace.") }
            guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false else { throw Self.invalid("\(field).url must be an HTTP or HTTPS URL with a host.") }
            guard url.user == nil, url.password == nil else { throw Self.invalid("\(field).url contains credentials.") }
            links.append(.link(url: url, description: String(title.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(UsefulLink.maxDescriptionLength)), provider: nil))
        }
        for (index, action) in actions.enumerated() {
            let field = "\(root).actions[\(index)]"
            let type = try Self.string("type", in: action, at: field)
            guard type == "path" || type == "copy" else { throw Self.invalid("\(field).type must be path or copy.") }
            let description = try Self.string("description", in: action, at: field)
            let label = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(UsefulLink.maxDescriptionLength))
            if type == "path" {
                let path = try Self.string("path", in: action, at: field)
                guard action.count == 3 else { throw Self.invalid("\(field) accepts only type, path and description.") }
                guard path.hasPrefix("/"), !path.hasPrefix("//") else { throw Self.invalid("\(field).path must be an absolute local path.") }
                guard path.count <= 4096 else { throw Self.invalid("\(field).path exceeds 4,096 characters.") }
                guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw Self.invalid("\(field).path contains a control character.")
                }
                items.append(.path(path: path, description: label.isEmpty ? nil : label))
            } else {
                let raw = try Self.string("text", in: action, at: field)
                guard action.count == 3 else { throw Self.invalid("\(field) accepts only type, text and description.") }
                guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Self.invalid("\(field).text is empty.") }
                guard raw.count <= 32_000 else { throw Self.invalid("\(field).text exceeds 32,000 characters.") }
                let text = clean(raw)
                // A copy card that was only a citation mark is dropped; the answer stays.
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                items.append(.copy(text: text, description: label.isEmpty ? nil : label))
            }
        }
        self.status = status
        self.answer = text
        self.insert = insert.isEmpty ? nil : .copy(text: insert, description: nil)
        // The requested result and actions come before supporting links.
        self.actions = NativeAgentAnswerArtifacts.merging(nil, UsefulActionsBlock(items: items + links))
    }

    /// Plain paste text: surrounding whitespace removed and one enclosing
    /// Markdown fence unwrapped, so a fenced command does not paste backticks.
    /// OpenAI's built-in search can leave its citation markup in model text:
    /// "\u{E200}cite\u{E202}turn0search0\u{E201}" (private-use characters
    /// that render as "citeturn0search0"), one or more `turn<n><kind><n>`
    /// references. It is removed, with the spaces before it, only where it
    /// annotates prose: after whitespace or at a line start, before the line
    /// end, whitespace or punctuation, and outside every literal span (fenced
    /// code with backticks or tildes, also in a blockquote or list, and
    /// indented code, as `MarkdownCodeLines` finds them; inline code between equal backtick runs in one paragraph; single
    /// (also multiline), double (with escapes), curly and guillemet quotes). The same bytes inside a word, path, URL or literal stay, as does
    /// any other private-use glyph or sequence.
    /// WHY: .project-docs/decisions/2026-11-22-openai-agent-probe-responses.md
    static func withoutProviderCitationMarks(_ text: String) -> String {
        guard text.unicodeScalars.contains("\u{E200}"), let regex = citationMarkup else { return text }
        let string = text as NSString
        let literal = literalRanges(in: text)
        var result = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: string.length)).reversed() {
            let mark = match.range(at: 1)
            guard !literal.contains(where: { NSIntersectionRange($0, mark).length > 0 }) else { continue }
            result = result.replacingCharacters(in: match.range, with: "") as NSString
        }
        return result as String
    }

    /// Claude's web search citation tags copied into an answer: an opening
    /// tag with Anthropic's result index (`<cite index="1-9">`, `"1-2,4-5"`)
    /// and, only when such a tag was found, `</cite>`. A plain HTML `<cite>`
    /// stays.
    /// `<cite index="1-9">` and `</cite>` are removed and the cited words
    /// kept, outside literal spans (code, quotes) as for OpenAI's marks.
    /// WHY: .project-docs/decisions/2026-11-26-agent-fast-search-answers.md
    static func withoutCitationTags(_ text: String) -> String {
        guard text.lowercased().contains("cite"), let regex = citationTag else { return text }
        let string = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: string.length))
        guard matches.contains(where: { $0.range(at: 1).location != NSNotFound }) else { return text }
        // The tag's own quotes are not literal text: spans are found with
        // each tag replaced by letters (spaces could make indented code).
        let masked = NSMutableString(string: text)
        for match in matches { masked.replaceCharacters(in: match.range, with: String(repeating: "x", count: match.range.length)) }
        let literal = literalRanges(in: masked as String)
        // Tags pair in order. An escaped tag (`\\<cite ...>`) is literal text:
        // a real `</cite>` never closes it, an escaped `</cite>` closes it
        // first. A `</cite>` is removed only when it closes an indexed
        // provider tag; a plain HTML `<cite>` keeps its own.
        enum Opener { case indexed, plain, escaped }
        var open: [Opener] = [], removed: [NSRange] = []
        func escaped(_ range: NSRange) -> Bool {
            var count = 0, index = range.location - 1
            while index >= 0, string.character(at: index) == 0x5C { count += 1; index -= 1 }
            return count % 2 == 1
        }
        for match in matches where !literal.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            let opening = match.range(at: 1).location != NSNotFound || match.range(at: 2).location != NSNotFound
            if escaped(match.range) {
                if opening { open.append(.escaped) }
                else if open.last == .escaped { open.removeLast() }
                // A closing tag after an indexed tag comes from the provider:
                // a backslash before it is the end of the cited text.
                else if open.last == .indexed { open.removeLast(); removed.append(match.range) }
                continue
            }
            if match.range(at: 1).location != NSNotFound { open.append(.indexed); removed.append(match.range) }
            else if opening { open.append(.plain) }
            else {
                while open.last == .escaped { open.removeLast() }
                if open.popLast() == .indexed { removed.append(match.range) }
            }
        }
        var result = text as NSString
        for range in removed.sorted(by: { $0.location > $1.location }) {
            result = result.replacingCharacters(in: range, with: "") as NSString
        }
        return result as String
    }

    /// Group 1: an indexed tag; group 2: any other opening `<cite>`; else `</cite>`.
    private static let citationTag = try? NSRegularExpression(
        pattern: #"(<cite\s+index="[0-9]+-[0-9]+(?:\s*,\s*[0-9]+-[0-9]+)*"\s*>)|(<cite(?:\s[^<>]*)?>)|</cite>"#,
        options: [.caseInsensitive])

    private static let citationMarkup = try? NSRegularExpression(
        pattern: "(?:^|[ \\t]+)(\u{E200}cite(?:\u{E202}turn[0-9]+[a-z]+[0-9]+)+\u{E201})(?=$|[\\s.,;:!?)\\]])",
        options: [.anchorsMatchLines])

    /// Literal spans of Markdown and shell text, in UTF-16 ranges.
    static func literalRanges(in text: String) -> [NSRange] {
        let string = text as NSString
        // Fenced and indented code lines and leaf block starts, after
        // Markdown's container rules.
        let structure = MarkdownCodeLines.structure(of: string)
        let blocks = structure.code

        // Delimiters are searched with the code lines blanked out, so one
        // inside a block never pairs with one outside it.
        let masked = NSMutableString(string: text)
        for block in blocks {
            masked.replaceCharacters(in: block, with: String(repeating: " ", count: block.length))
        }
        let search = masked as NSString
        var ranges = blocks
        // Inline code pairs only within one leaf block (paragraph, list item
        // or quote paragraph).
        let starts = structure.blockStarts + [string.length]
        for (start, end) in zip(starts, starts.dropFirst()) where end > start {
            ranges += inlineCode(in: search, range: NSRange(location: start, length: end - start))
        }
        // Quoted text in Markdown or a shell command may span lines whatever
        // they start with, but never a blank line (LF, CRLF or CR).
        let lineBreak = "(?:\\r\\n?|\\n)"
        let patterns = [
            // Shell-style single quotes; an apostrophe inside a word stays inside.
            "(?<![\\p{L}\\p{N}])'(?:[^'\\r\\n]|\(lineBreak)(?![ \\t]*\(lineBreak))|(?<=[\\p{L}\\p{N}])'(?=[\\p{L}\\p{N}]))*'(?![\\p{L}\\p{N}])",
            // Double quotes with backslash escapes.
            "(?<![\\p{L}\\p{N}])\"(?:[^\"\\\\\\r\\n]|\\\\.|\(lineBreak)(?![ \\t]*\(lineBreak)))*\"(?![\\p{L}\\p{N}])",
            "“[^”\\r\\n]*”", "‘(?:[^’\\r\\n]|(?<=[\\p{L}\\p{N}])’(?=[\\p{L}\\p{N}]))*’", "«[^»\\r\\n]*»",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            ranges += regex.matches(in: search as String, range: NSRange(location: 0, length: string.length)).map(\.range)
        }
        return ranges
    }

    /// Code spans: a backtick run up to the next run of the same length. A
    /// backslash outside a span escapes the next character, so after an odd
    /// number of backslashes a backtick opens nothing.
    private static func inlineCode(in string: NSString, range: NSRange) -> [NSRange] {
        let backtick: unichar = 0x60, backslash: unichar = 0x5C
        let end = NSMaxRange(range)
        func runEnd(_ index: Int) -> Int {
            var cursor = index
            while cursor < end, string.character(at: cursor) == backtick { cursor += 1 }
            return cursor
        }
        var spans: [NSRange] = []
        var index = range.location
        while index < end {
            let current = string.character(at: index)
            if current == backslash { index += 2; continue }
            guard current == backtick else { index += 1; continue }
            let openEnd = runEnd(index), length = openEnd - index
            var cursor = openEnd, close: Int?
            while cursor < end {
                guard string.character(at: cursor) == backtick else { cursor += 1; continue }
                let closeEnd = runEnd(cursor)
                if closeEnd - cursor == length { close = closeEnd; break }
                cursor = closeEnd
            }
            if let close {
                spans.append(NSRange(location: index, length: close - index))
                index = close
            } else {
                index = openEnd
            }
        }
        return spans
    }

    static func pasteText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = text.components(separatedBy: "\n")
        guard lines.count >= 3, let first = lines.first, first.hasPrefix("```"), !first.dropFirst(3).contains("`"),
              lines.last?.trimmingCharacters(in: .whitespaces) == "```" else { return text }
        lines.removeFirst(); lines.removeLast()
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Paths use schema keys and array indices only. Unknown keys and values
    // can contain private text, so never interpolate them or a decoder error.
    private static func string(_ key: String, in fields: [String: Any], at path: String) throws -> String {
        guard let value = fields[key] as? String else {
            throw expected("a string", at: "\(path).\(key)", received: fields[key])
        }
        return value
    }

    private static func cards(_ value: Any?, at path: String) throws -> [[String: Any]] {
        guard let array = value as? [Any] else { throw expected("an array", at: path, received: value) }
        return try array.enumerated().map { index, item in
            guard let card = item as? [String: Any] else {
                throw expected("an object", at: "\(path)[\(index)]", received: item)
            }
            return card
        }
    }

    static func expected(_ type: String, at path: String, received value: Any?) -> NativeAgentError {
        let kind: String
        switch value {
        case nil: return invalid("\(path) is missing. Expected \(type).")
        case is NSNull: kind = "null"
        case is String: kind = "a string"
        case is [Any]: kind = "an array"
        case is [String: Any]: kind = "an object"
        case let number as NSNumber: kind = CFGetTypeID(number) == CFBooleanGetTypeID() ? "a boolean" : "a number"
        default: kind = "an unsupported value"
        }
        return invalid("\(path) expected \(type), received \(kind).")
    }

    static func invalid(_ reason: String) -> NativeAgentError {
        .message("Invalid structured answer. " + reason)
    }

    /// A conservative format check, not a semantic verifier. Rejects URL lists
    /// and common source-only headings; factual correctness still needs evidence.
    private static func hasAnswerContent(_ text: String, hasSources: Bool) -> Bool {
        var remainder = text.replacingOccurrences(of: #"\[[^\]\n]*\]\(https?://[^\s]+\)"#, with: "", options: [.regularExpression, .caseInsensitive])
        remainder = remainder.replacingOccurrences(of: #"https?://[^\s<>]+"#, with: "", options: [.regularExpression, .caseInsensitive])
        let hasLinks = hasSources || remainder != text
        let headings: Set<String> = ["", "source", "sources", "links", "linksforverification", "seelinks", "seelinksbelow", "seesources",
                                     "источник", "источники", "ссылки", "ссылкидляпроверки", "смотриссылки", "смссылки"]
        return remainder.components(separatedBy: .newlines).contains { line in
            let content = line.replacingOccurrences(of: #"^\s*(?:[-*#>]+\s*|\d+[.)]\s+)"#, with: "", options: .regularExpression)
            let words = content.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            if words.isEmpty {
                return !content.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.controlCharacters)).isEmpty
            }
            // Without links, a word such as "Sources" can itself be a valid
            // requested translation. Do not turn a format check into a grader.
            return !hasLinks || !headings.contains(String(String.UnicodeScalarView(words)))
        }
    }
}
