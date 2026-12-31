enum AgentAnswerMarkdownPrompt {
    // WHY: .project-docs/decisions/2026-11-21-structured-agent-answers.md
    // WHY: docs/decisions/2026-12-31-agent-answer-value.md
    static let guidance = """
    Lead with the answer. Keep requested details, failures and material uncertainty.
    Drop extras unless they change what the user understands, decides or does.
    """
}
