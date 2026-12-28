import AppKit
import WhytapCaseKit

/// People say "Codex" or «Кодекс» while the file is called ChatGPT.app. An
/// exact file name still wins. Without one, compare every name the app itself
/// declares. Only a single match opens, and nothing is guessed from a part.
// WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
enum LiveMacApps {
    /// Too common to say which app is meant when found in a bundle ID.
    private static let common: Set<String> = [
        "app", "application", "beta", "browser", "calendar", "chat", "client", "desktop", "docs", "editor", "electron",
        "files", "helper", "launcher", "mac", "macos", "mail", "main", "music", "next", "notes", "osx", "photos",
        "player", "release", "sheets", "slides", "terminal", "video", "web", "xos"
    ]

    /// Close spellings of one spoken name share a key: Кодекс, Codex.
    static func key(_ name: String) -> String {
        var text = name.lowercased()
        if text.hasSuffix(".app") { text.removeLast(4) }
        text = text.applyingTransform(StringTransform("Russian-Latin/BGN"), reverse: false) ?? text
        text = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: nil)
        text = String(text.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        for (spelling, sound) in [("x", "ks"), ("ck", "k"), ("ph", "f"), ("oo", "u"), ("q", "k"), ("w", "v"), ("iya", "ia")] {
            text = text.replacingOccurrences(of: spelling, with: sound)
        }
        text = text.replacingOccurrences(of: "c(?!h)", with: "k", options: .regularExpression)
        return text.replacingOccurrences(of: #"(.)\1+"#, with: "$1", options: .regularExpression)
    }

    /// Bundles with exactly this declared name, else with this product ID.
    static func find(_ spoken: String, roots: [URL], running: [URL]) async -> [URL] {
        let wanted = key(spoken)
        guard wanted.count > 2 else { return [] }
        let installed = roots.flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        var seen = Set<String>(), named = [URL](), identified = [URL]()
        for source in installed + running {
            let url = source.standardizedFileURL
            // A helper inside another app is not the app the user means.
            guard url.isFileURL, url.pathExtension.lowercased() == "app",
                  !url.deletingLastPathComponent().path.lowercased().contains(".app/"),
                  seen.insert(url.path.lowercased()).inserted, let bundle = Bundle(url: url) else { continue }
            let file = url.deletingPathExtension().lastPathComponent
            var names = [file, FileManager.default.displayName(atPath: url.path)]
            names += file.split(separator: ".").prefix(1).map(String.init)
            names += ["CFBundleDisplayName", "CFBundleName"].compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
            if names.contains(where: { key($0) == wanted }) { named.append(url) }
            else if let id = bundle.bundleIdentifier?.split(separator: ".").last.map(String.init),
                    !common.contains(id.lowercased()), key(id) == wanted { identified.append(url) }
        }
        return named.isEmpty ? identified : named
    }

    /// Apps with a window or a Dock icon, for a request whose name matched
    /// nothing. Names only: no windows, titles or contents.
    @MainActor static func open() -> [AgentMacAccess.App] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(AgentMacAccess.App.init)
    }
}

extension AgentMacAccess {
    /// The name that opens this app again: its file name.
    func openAppNames(front: App?) -> AppControlValue {
        let shown = apps().filter { $0.pid != getpid() && !Self.sensitive($0.bundle) }
        let ordered = shown.filter { $0 == front } + shown.filter { $0 != front }
        return .array(ordered.prefix(40).map(\.reference))
    }
}

extension AgentMacAccess.App {
    /// Local metadata from another bundle. Keep it short and on one line.
    var reference: AppControlValue {
        func clean(_ text: String) -> String {
            String(text.components(separatedBy: .controlCharacters).joined(separator: " ").prefix(80))
        }
        return .object(["name": .string(clean(name)), "id": .string(clean(bundle))])
    }
}
