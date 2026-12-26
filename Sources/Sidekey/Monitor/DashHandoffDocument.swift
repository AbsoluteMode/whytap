import Foundation
import WhytapCaseKit

/// The task summary is plain text. A custom Dash has its own document and
/// cannot change the reading order or styling of the handoff.
enum DashHandoffDocument {
    static func render(title: String, handoff: TodoHandoff) -> String {
        let russian = ([title, handoff.result] + handoff.check + handoff.skip).contains { text in
            text.unicodeScalars.contains { (0x0400...0x04ff).contains($0.value) }
        }

        func section(_ heading: String, items: [String], ordered: Bool) -> String {
            let rows = items.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { "<li><span dir=\"auto\">\(escape($0))</span></li>" }
            guard !rows.isEmpty else { return "" }
            let tag = ordered ? "ol" : "ul"
            return """
            <section class="\(ordered ? "check" : "skip")">
            <h2>\(heading)</h2>
            <\(tag) role="list">\(rows.joined(separator: "\n"))</\(tag)>
            </section>
            """
        }

        return """
        <!doctype html>
        <html lang="\(russian ? "ru" : "en")">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>\(style)</style>
        </head>
        <body><main>
        <header>
        <div class="label">
        <svg aria-hidden="true" width="24" height="16" viewBox="0 0 24 16" fill="none"
             stroke="currentColor" stroke-width="2" stroke-linecap="round">
          <path d="M1 8h3l2-5 4 10 4-11 4 10 2-4h3"/>
        </svg>
        \(russian ? "Результат" : "Result")
        </div>
        <h1 dir="auto">\(escape(title))</h1>
        <p dir="auto">\(escape(handoff.result))</p>
        </header>
        \(section(russian ? "Что проверить" : "What to check", items: handoff.check, ordered: true))
        \(section(russian ? "Можно пропустить" : "You can skip", items: handoff.skip, ordered: false))
        </main></body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;", options: .literal)
            .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
            .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
    }

    private static let style = """
    :root {
      color-scheme: light dark;
      --paper: #fcfcfd; --ink: #1b1b22; --body: #33343e;
      --muted: #61616c; --rule: #dfdfe5; --accent: #5645c2;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --paper: #1c1c1e; --ink: #fbfbff; --body: #e6e6eb;
        --muted: #b7b7c1; --rule: #3d3d43; --accent: #bcb2ff;
      }
    }
    body {
      margin: 0; color: var(--body); background: var(--paper);
      font: 15px/1.45 -apple-system, system-ui, sans-serif;
      -webkit-user-select: text; user-select: text;
    }
    main {
      --space: clamp(16px, 3.7vw, 28px);
      padding: var(--space) clamp(12px, 4.5vw, 40px);
      margin: auto; max-width: 860px; overflow-wrap: anywhere;
    }
    h1, h2, p, ol, ul { margin: 0; padding: 0 }
    h1, p, li span { white-space: pre-wrap }
    .label {
      display: flex; align-items: center; gap: 8px; color: var(--accent);
      font-size: 11px; font-weight: 650; letter-spacing: .105em; text-transform: uppercase;
    }
    h1 {
      margin: 12px 0 9px; color: var(--ink); letter-spacing: -.028em;
      font: 600 clamp(21px, 4.8vw, 34px)/1.13 ui-serif, "New York", Georgia, serif;
      text-wrap: balance;
    }
    p { font-size: clamp(15px, 2.7vw, 17px); max-width: 75ch }
    p, li span { text-wrap: pretty }
    section { border-top: 1px solid var(--rule); padding-top: calc(.75 * var(--space)); margin-top: var(--space) }
    h2 { font-size: 15px; font-weight: 620; letter-spacing: -.012em; margin-bottom: 11px }
    .check h2 { color: var(--ink) }
    .skip { color: var(--muted) }
    ol { counter-reset: step }
    ol li { counter-increment: step }
    li { display: grid; grid-template-columns: max-content minmax(0, 1fr); column-gap: 11px; list-style: none }
    li + li { margin-top: 9px }
    ol li::before {
      content: counter(step, decimal-leading-zero);
      color: var(--accent); font: 550 12px/1.8125 ui-monospace, monospace;
    }
    ul li::before { content: "—" }
    @media (min-width: 660px) {
      main { display: grid; grid-template-columns: 1.35fr 1fr; column-gap: 5% }
      header, section:only-of-type { grid-column: 1 / -1 }
      section { min-width: 0 }
    }
    @media (max-width: 220px) {
      p, li span { -webkit-hyphens: auto; hyphens: auto }
      li { display: block }
      li::before { margin-right: 6px }
    }
    @media (max-width: 359px) {
      body, p, h2 { font-size: 14px }
      li { column-gap: 8px }
      ol li::before { font-size: 11px }
    }
    """
}
