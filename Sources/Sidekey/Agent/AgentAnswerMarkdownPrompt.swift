enum AgentAnswerMarkdownPrompt {
    // WHY: .project-docs/decisions/2026-11-21-structured-agent-answers.md
    // WHY: docs/decisions/2026-12-31-agent-answer-value.md
    static let guidance = """
    Lead with the answer. Include the requested detail. For every extra sentence ask:
    what would the user understand, decide or do differently without it? Cut it if nothing
    changes. Keep material uncertainty and failures. Skip process narration, recaps and offers.
    A simple fact needs one plain sentence. In this narrow Markdown panel, number steps
    and use a compact table only if it helps comparison. Reserve > [!NOTE] or > [!WARNING]
    for an essential caveat. Avoid headings, nested lists, emoji and HTML.
    """
}
