import Foundation

/// Only a label crosses the wire on scheduled runs. The caller cannot supply a
/// command, a different project, a new working directory or a wider key set.
public enum CaseJobAction: Codable, Equatable, Sendable {
    case allow(CaseJobSpec)
    case list
    case revoke(label: String)
    case run(label: String)
}

public struct CaseJobSpec: Codable, Equatable, Sendable {
    public static let maxScriptBytes = 65_536
    public static let maxKeys = 32
    public let label: String
    public let project: String
    public let keys: [String]
    public let script: String

    public init(label: String, project: String, keys: [String], script: String) {
        self.label = label
        self.project = project
        self.keys = keys
        self.script = script
    }

    public var isValid: Bool {
        Self.validLabel(label) && CaseProjectInfo.mcpName(project) == project
            && Self.readable(project) && (1...Self.maxKeys).contains(keys.count)
            && Set(keys).count == keys.count && keys.allSatisfy(Self.validKey)
            && script.first == "/" && script.utf8.count < 1024 && Self.readable(script)
            && !script.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    public static func validLabel(_ label: String) -> Bool {
        (1...128).contains(label.utf8.count) && label.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || $0 == 45 || $0 == 95 || $0 == 46
        } && !label.hasPrefix("-") && !label.hasPrefix(".")
    }

    // Shell/loader controls are not credentials. The child starts with a
    // fixed search path and the account home, never the launching environment.
    private static let reservedKeys: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "PWD", "OLDPWD", "TMPDIR", "TMP", "TEMP",
        "IFS", "CDPATH", "ENV", "FPATH", "GLOBIGNORE", "SHELLOPTS", "BASHOPTS", "POSIXLY_CORRECT",
        // /bin/sh owns these variables or interprets them as shell settings.
        // Silently replacing a credential with a PID, counter or option is unsafe.
        "BASH", "BASHPID", "PPID", "UID", "EUID", "GROUPS", "DIRSTACK", "FUNCNAME", "PIPESTATUS",
        "HOSTNAME", "HOSTTYPE", "MACHTYPE", "OSTYPE", "TERM", "LINENO", "RANDOM", "SRANDOM",
        "SECONDS", "EPOCHSECONDS", "EPOCHREALTIME", "SHLVL", "OPTARG", "OPTERR", "OPTIND", "REPLY",
        "PS0", "PS1", "PS2", "PS3", "PS4", "PROMPT_COMMAND", "HISTFILE", "HISTCONTROL",
        "HISTIGNORE", "HISTSIZE", "HISTFILESIZE", "TIMEFORMAT", "TMOUT",
        "LANG", "LANGUAGE", "ZDOTDIR", "PERL5OPT", "PERL5LIB", "RUBYOPT", "RUBYLIB",
        "NODE_OPTIONS", "NODE_PATH", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "OS_ACTIVITY_MODE"
    ]

    public static func validKey(_ key: String) -> Bool {
        guard (1...64).contains(key.utf8.count),
              key.range(of: CaseKeyDraft.namePattern, options: .regularExpression) != nil,
              key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 })
        else { return false }
        return !reservedKeys.contains(key) && !["BASH_", "DYLD_", "LD_", "LC_", "PYTHON", "XPC_", "MALLOC_"]
            .contains(where: key.hasPrefix)
    }

    public static func validScript(_ data: Data) -> Bool {
        guard data.count <= maxScriptBytes, data.starts(with: "#!/bin/sh\n".utf8),
              let text = String(data: data, encoding: .utf8) else { return false }
        return readable(text, multiline: true)
    }

    // A review must not hide a second line or reverse the apparent command.
    private static func readable(_ text: String, multiline: Bool = false) -> Bool {
        text.unicodeScalars.allSatisfy {
            if multiline && ($0 == "\n" || $0 == "\t") { return true }
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
    }
}
