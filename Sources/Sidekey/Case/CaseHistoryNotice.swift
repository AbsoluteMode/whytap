import Foundation

enum CaseHistorySource: String, CaseIterable, Sendable {
    case codex, claude

    var title: String { self == .codex ? "Codex" : "Claude Code" }
    var folder: String { self == .codex ? ".codex/sessions" : ".claude/projects" }
    var logo: String { self == .codex ? "codex" : "claude-code" }
}

/// Names only. Never encode this in the normal notification archive.
struct CaseHistoryNotice: Identifiable, Equatable {
    let id: UUID
    let keyID: UUID
    let source: CaseHistorySource
    let project: String
    let name: String
    let timestamp: Date
    let read: Bool
}
