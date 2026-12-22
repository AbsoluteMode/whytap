import Foundation

// Only standard transcript folders. Each wildcard matches one non-hidden
// directory. Fixed components are opened directly with O_NOFOLLOW_ANY.
extension CaseHistorySource {
    static let openCodeStore = ".local/share/opencode/opencode.db"

    var directories: [String] {
        let code = "Library/Application Support/Code/User"
        switch self {
        case .codex: return [".codex/sessions/YYYY/MM/DD"]
        case .claude: return [".claude/projects/*"]
        case .cursor: return [".cursor/projects/*/agent-transcripts"]
        case .antigravity:
            return ["antigravity-cli", "antigravity-ide", "antigravity"].map {
                ".gemini/\($0)/brain/*/.system_generated/logs"
            }
        case .opencode: return []
        case .gemini: return [".gemini/tmp/*/chats"]
        case .copilot: return [".copilot/session-state/*"]
        case .vscode: return ["\(code)/workspaceStorage/*/chatSessions", "\(code)/globalStorage/emptyWindowChatSessions"]
        case .cline: return [".cline/data/tasks/*", "\(code)/globalStorage/saoudrizwan.claude-dev/tasks/*"]
        case .roo: return ["\(code)/globalStorage/rooveterinaryinc.roo-cline/tasks/*"]
        case .pi: return [".pi/agent/sessions/*"]
        }
    }

    // Avoid enumerating artifacts and unrelated log files in each task.
    var fixedNames: [String]? {
        switch self {
        case .antigravity: ["transcript_full.jsonl", "transcript.jsonl"]
        case .copilot: ["events.jsonl"]
        case .cline, .roo: ["api_conversation_history.json"]
        default: nil
        }
    }

    func accepts(_ name: String) -> Bool {
        switch self {
        case .codex: name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")
        case .claude, .cursor, .pi: name.hasSuffix(".jsonl")
        case .gemini: name.hasPrefix("session-") && (name.hasSuffix(".jsonl") || name.hasSuffix(".json"))
        case .vscode: name.hasSuffix(".json") || name.hasSuffix(".jsonl")
        case .antigravity, .copilot, .cline, .roo, .opencode: false
        }
    }
}
