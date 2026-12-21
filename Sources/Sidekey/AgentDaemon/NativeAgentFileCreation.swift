import Darwin
import Foundation

/// Evidence for the native shell only, after authorization. Never evaluate shell
/// text or run the action again. A successful test/guard can skip the write.
struct NativeAgentFileCreation {
    private let path: String
    private let wasMissing: Bool

    init?(command: String, directory: URL, home: String?) {
        var script = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = directory.path

        // Resolve only a literal operand in the same working directory as /bin/sh.
        func resolve(_ operand: Substring) -> String? {
            var word = String(operand)
            if let quoted = word.wholeMatch(of: #/'([^']+)'/#) {
                word = String(quoted.1)
            } else {
                let quoted = word.wholeMatch(of: #/"([^"]+)"/#)
                if let quoted { word = String(quoted.1) }
                else if word.contains(where: { $0.isWhitespace || "'\"*?[];&|<>()#".contains($0) }) { return nil }
                let prefixes = quoted == nil ? ["~/", "$HOME/", "${HOME}/"] : ["$HOME/", "${HOME}/"]
                if let prefix = prefixes.first(where: { word.hasPrefix($0) }), let home {
                    word = home + "/" + word.dropFirst(prefix.count)
                }
                guard !word.contains(where: { "$`\\".contains($0) }) else { return nil }
            }
            guard !word.isEmpty, !word.hasPrefix("-"), !word.utf8.contains(0) else { return nil }
            return word.hasPrefix("/") ? word : base + "/" + word
        }

        if let cd = script.wholeMatch(of: #/cd\s+(.+?)\s*&&\s*(.+)/#) {
            guard let folder = resolve(cd.1) else { return nil }
            base = folder
            script = String(cd.2)
        }
        if let guarded = script.wholeMatch(of: #/(?:test\s+-[ef]\s+.+?|\[\s+-[ef]\s+.+?\s+\])\s*\|\|\s*(.+)/#) {
            script = String(guarded.1)
        }
        guard let write = script.wholeMatch(of: #/(?:(?:/usr/bin/)?touch\s+(?:-c\s+)?(?:--\s+)?|(?::|printf\s+(?:''|""))?\s*>\s*)(.+)/#),
              let target = resolve(write.1) else { return nil }
        path = target
        var info = stat()
        wasMissing = lstat(path, &info) == -1 && errno == ENOENT
    }

    var confirmed: Bool {
        var info = stat()
        return wasMissing && lstat(path, &info) == 0
            && (info.st_mode & S_IFMT) == S_IFREG && info.st_size == 0
    }
}
