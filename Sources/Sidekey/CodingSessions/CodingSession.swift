import Foundation

// WHY: .project-docs/decisions/2026-12-11-coding-sessions-in-todo.md
/// The coding tools whose own session records Whytap can read.
enum CodingSessionTool: String, Sendable, CaseIterable {
    case claudeCode, codex

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Bundled brand glyph (Resources/UsefulLinkIcons).
    var logo: String {
        switch self {
        case .claudeCode: "claude-code"
        case .codex: "codex"
        }
    }

    /// The desktop app that owns the session window.
    var bundleID: String {
        switch self {
        case .claudeCode: "com.anthropic.claudefordesktop"
        case .codex: "com.openai.codex"
        }
    }
}

enum CodingSessionState: String, Sendable {
    /// A turn is running.
    case working
    /// The turn ended with a question or a blocker for the user.
    case needsYou
    /// The turn ended with a result to look at.
    case review
    /// The turn ended and nothing is asked.
    case done

    var label: String {
        switch self {
        case .working: "Working"
        case .needsYou: "Needs you"
        case .review: "Ready for review"
        case .done: "Finished"
        }
    }

    /// Order in the list: what waits for the user first, running work last.
    var rank: Int {
        switch self {
        case .needsYou: 0
        case .review: 1
        case .done: 2
        case .working: 3
        }
    }
}

/// One top-level session the user started in a coding tool. Built from the
/// tool's own local records on every pass; Whytap keeps no copy on disk.
struct CodingSession: Identifiable, Equatable, Sendable {
    let tool: CodingSessionTool
    /// The tool's own session ID (`local_…` for Claude Desktop, the thread ID for Codex).
    let nativeID: String
    let title: String
    /// Last component of the working folder, for telling sessions apart.
    let folder: String?
    let state: CodingSessionState
    /// What the session asks or reports, in the tool's own words.
    let detail: String?
    /// Opens exactly this session in its app.
    let link: URL?
    /// Identifies the turn the state belongs to: one notification and one
    /// dismissal per turn.
    let turnMark: String
    let updatedAt: Date
    /// The user already looked at the finished turn in the tool itself.
    let seen: Bool
    /// When the user last had this session in front in its app, if the tool records it.
    var focusedAt: Date? = nil

    var id: String { tool.rawValue + ":" + nativeID }

    static func trimmed(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return clean.count <= limit ? clean : String(clean.prefix(limit - 1)) + "…"
    }

    static func folderName(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }
}
