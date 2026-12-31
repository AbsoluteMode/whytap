enum AgentAnswerMarkdownPrompt {
    // WHY: .project-docs/decisions/2026-11-21-structured-agent-answers.md
    // WHY: docs/decisions/2026-12-31-agent-answer-value.md
    static let guidance = """
    Lead with the answer in plain words. Give a single fact on its own.
    Keep requested details, failures and material uncertainty.
    Skip unasked-for background, tangents and recaps.
    """
}
