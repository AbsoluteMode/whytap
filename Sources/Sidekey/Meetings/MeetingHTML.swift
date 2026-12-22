import Foundation

/// The preview and the saved file use the same self-contained document.
/// All note content goes into text nodes. Neither links nor images can
/// trigger a request or navigate the preview away from the meeting.
enum MeetingHTML {
    static func render(_ source: MeetingExportSource) -> String {
        let title: String
        let body: String
        switch source {
        case .structured(let note):
            title = note.name
            body = protocolBody(note)
        case .freeform(let markdown):
            (title, body) = freeform(markdown)
        }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="format-detection" content="telephone=no">
        <title>\(escape(title.isEmpty ? "Meeting notes" : title))</title>
        <style>
        \(style)
        </style>
        </head>
        <body><main>
        <article dir="auto">
        \(body)
        </article>
        </main></body>
        </html>
        """
    }

    private static func protocolBody(_ note: MeetingProtocol) -> String {
        var blocks = [String]()
        if !note.name.isEmpty { blocks.append("<h1>\(escape(note.name))</h1>") }
        if !note.description.isEmpty { blocks.append("<p>\(escape(note.description))</p>") }

        func comment(_ text: String?) -> String {
            text.map { "<p class=\"comment\">\(escape($0))</p>" } ?? ""
        }
        func section(_ title: String, _ items: [MeetingProtocolItem]) {
            guard !items.isEmpty else { return }
            let rows = items.map { "<li>\(escape($0.text))\(comment($0.comment))</li>" }
            blocks.append("<h2>\(escape(title))</h2><ul role=\"list\">\(rows.joined(separator: "\n"))</ul>")
        }
        section(note.header(at: 1, fallback: "Decisions"), note.decisions)
        if !note.tasks.isEmpty {
            let title = note.header(at: 0, fallback: "Tasks")
            let rows = note.tasks.map { task in
                let details = task.metadata
                let metadata = details.isEmpty ? "" : "<p class=\"owner\">\(escape(details))</p>"
                return "<li><strong>\(escape(task.task))</strong>\(comment(task.comment))\(metadata)</li>"
            }
            blocks.append("<h2>\(escape(title))</h2><ol role=\"list\">\(rows.joined(separator: "\n"))</ol>")
        }
        section(note.header(at: 2, fallback: "Other"), note.other)
        return blocks.joined(separator: "\n")
    }

    private static func freeform(_ markdown: String) -> (String, String) {
        var title = ""
        var blocks = [String]()
        for line in markdown.split(whereSeparator: \.isNewline) {
            // Foundation can consume raw HTML and image references. Keep
            // those lines visible as text, including the image destination.
            if line.contains("![") || line.contains("<") && line.contains(">") {
                blocks.append("<p>\(escape(String(line)))</p>")
                continue
            }
            for block in MeetingNoteMarkdownParser.parse(String(line)) {
                switch block {
                case let .heading(level, text):
                    if title.isEmpty { title = String(text.characters) }
                    blocks.append("<h\(level)>\(inline(text))</h\(level)>")
                case let .paragraph(text):
                    blocks.append("<p>\(inline(text))</p>")
                case let .bullet(text):
                    blocks.append("<p class=\"item\">• \(inline(text))</p>")
                case let .numbered(index, text):
                    blocks.append("<p class=\"item\">\(index). \(inline(text))</p>")
                case let .checkbox(checked, text):
                    blocks.append("<p class=\"item\">\(checked ? "☑" : "☐") \(inline(text))</p>")
                case .divider:
                    blocks.append("<hr>")
                }
            }
        }
        return (title, blocks.joined(separator: "\n"))
    }

    private static func inline(_ text: AttributedString) -> String {
        var result = ""
        var link: URL?
        var label = ""
        func finishLink() {
            if let link, link.absoluteString != label { result += " (\(escape(link.absoluteString)))" }
        }
        for run in text.runs {
            if run.link != link {
                finishLink()
                link = run.link
                label = ""
            }
            let part = String(text[run.range].characters)
            if link != nil { label += part }
            var value = escape(part)
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) { value = "<code>\(value)</code>" }
            if intent.contains(.stronglyEmphasized) { value = "<strong>\(value)</strong>" }
            if intent.contains(.emphasized) { value = "<em>\(value)</em>" }
            if intent.contains(.strikethrough) { value = "<s>\(value)</s>" }
            result += value
        }
        finishLink()
        return result
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static let style = """
    :root { --ink: #1c1c1e; --muted: #5c5c64; --rule: #d6d6dd; --paper: #fff; }
    @media screen and (prefers-color-scheme: dark) {
      :root { color-scheme: dark; --ink: #f2f2f7; --muted: #b5b5bd; --rule: #454549; --paper: #1c1c1e; }
    }
    body { font: 1rem/1.5 system-ui, sans-serif; color: var(--ink); background: var(--paper); margin: 0; }
    main { max-width: 40rem; margin: auto; padding: clamp(1.5rem, 7vw, 4.5rem) clamp(1.125rem, 6vw, 3rem); overflow-wrap: anywhere; }
    h1, h2, h3, ul, ol, p { margin: 0; padding: 0; }
    h1 { font: 600 clamp(1.75rem, 5vw, 2.25rem)/1.13 ui-serif, "New York", Georgia, serif; letter-spacing: -.025em; text-wrap: balance; }
    h2 { display: flex; align-items: center; gap: .75rem; margin: 1.75rem 0 .625rem; font-size: .75rem;
         color: var(--muted); font-weight: 600; letter-spacing: .095em; text-transform: uppercase; }
    h2::after { content: ""; flex: 1; border-top: 1px solid var(--rule); }
    h3 { font-size: 1rem; margin: 1.25rem 0 .5rem; }
    h1, h2, h3 { break-after: avoid; }
    h1 + p, p + p { margin-top: .75rem; }
    .owner, .comment { color: var(--muted); font-size: .875rem; }
    .owner, .comment { margin-top: .25rem; }
    .owner { font-weight: 500; }
    li { list-style: none; position: relative; margin-inline-start: 2rem; break-inside: avoid; }
    li::before { position: absolute; inset-inline-start: -2rem; color: var(--muted); }
    ul li::before { content: "—"; }
    ul li + li, .item + .item { margin-top: .5rem; }
    ol li::before { content: counter(list-item, decimal-leading-zero); font: .8125rem/1.5rem ui-monospace, monospace; }
    ol li + li { margin-top: .75rem; border-top: 1px solid var(--rule); padding-top: .75rem; }
    strong { font-weight: 600; }
    hr { margin: 1.5rem 0; border: 0; border-top: 1px solid var(--rule); }
    @media print { main { padding: 0; } body { font-size: 11pt; } }
    """
}
