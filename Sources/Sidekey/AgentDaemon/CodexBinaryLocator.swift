import Foundation

/// Locates the user's `codex` CLI (OpenAI Codex). Mirrors ClaudeBinaryLocator:
/// known install locations first, then a login-shell `command -v codex` so we
/// pick up nvm/asdf/npm-global PATHs that a GUI app does not inherit.
struct CodexBinaryLocator {
    /// Desktop ships its own CLI, even without the optional shell command.
    // WHY: docs/decisions/2026-12-22-case-desktop-setup.md
    static let knownPaths: [String] = ["/Applications", "\(NSHomeDirectory())/Applications"].flatMap { folder in
        ["ChatGPT.app", "Codex.app"].flatMap { app in
            let resources = "\(folder)/\(app)/Contents/Resources"
            return [
                "\(resources)/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                "\(resources)/codex-cli/bin/codex",
                "\(resources)/codex",
            ]
        }
    } + [
        "\(NSHomeDirectory())/.npm-global/bin/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
        "\(NSHomeDirectory())/.local/bin/codex",
        "\(NSHomeDirectory())/.codex/bin/codex",
    ]

    var fileExists: (String) -> Bool = ClaudeBinaryLocator.isExecutableFile
    /// Resolve via a login shell so we pick up nvm/asdf/npm-global PATH. Returns nil on failure.
    var loginShellWhich: () -> String? = CodexBinaryLocator.defaultLoginShellWhich

    func locate() -> URL? {
        for path in Self.knownPaths where fileExists(path) {
            return URL(fileURLWithPath: path)
        }
        if let resolved = loginShellWhich(), resolved.hasPrefix("/"), fileExists(resolved) {
            return URL(fileURLWithPath: resolved)
        }
        return nil
    }

    /// An npm launcher uses `/usr/bin/env node`. Give only that launcher
    /// access to Node's directory, without importing the login shell's environment.
    static func npmNodeDirectory(for binary: URL, searchPath: String, loginShellNode: () -> String?) -> String? {
        guard ClaudeBinaryLocator.isExecutableFile(binary.path),
              let file = try? FileHandle(forReadingFrom: binary) else { return nil }
        defer { try? file.close() }
        guard let prefix = try? file.read(upToCount: 128) else { return nil }
        let shebang = String(decoding: prefix, as: UTF8.self).prefix { !$0.isNewline }
        guard shebang.split(whereSeparator: \.isWhitespace) == ["#!/usr/bin/env", "node"] else { return nil }

        let alreadyHasNode = searchPath.split(separator: ":").contains { directory in
            directory.hasPrefix("/") && ClaudeBinaryLocator.isExecutableFile("\(directory)/node")
        }
        guard !alreadyHasNode else { return nil }

        let sibling = binary.deletingLastPathComponent().appendingPathComponent("node").path
        let paths = [sibling] + DevToolDetector.nodePaths
        guard let node = paths.first(where: ClaudeBinaryLocator.isExecutableFile) ?? loginShellNode(),
              node.hasPrefix("/"), !node.contains(":"),
              ClaudeBinaryLocator.isExecutableFile(node) else { return nil }
        return URL(fileURLWithPath: node).deletingLastPathComponent().path
    }

    static func defaultLoginShellWhich() -> String? {
        LoginShellWhich.resolve("codex")
    }
}
