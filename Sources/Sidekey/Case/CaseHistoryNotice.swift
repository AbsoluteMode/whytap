import AppKit

enum CaseHistorySource: String, CaseIterable, Sendable {
    case codex, claude, cursor, antigravity, opencode, gemini, copilot, vscode, cline, roo, pi

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .gemini: "Gemini CLI"
        case .copilot: "GitHub Copilot CLI"
        case .vscode: "VS Code"
        case .cline: "Cline"
        case .roo: "Roo Code"
        case .pi: "Pi"
        }
    }

    var logo: String {
        switch self {
        case .claude: "claude-code"
        case .gemini: "model-google"
        case .copilot: "github"
        default: rawValue
        }
    }

    @MainActor var icon: NSImage? {
        let symbol: String
        switch self {
        case .vscode: symbol = "chevron.left.forwardslash.chevron.right"
        case .cline: symbol = "c.square"
        case .roo: symbol = "r.square"
        case .pi: symbol = "terminal"
        default: return ProviderBrandIconAsset.image(named: logo)
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    }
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
