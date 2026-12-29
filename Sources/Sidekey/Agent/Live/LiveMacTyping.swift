import Foundation

/// Chromium (browsers and Electron) can acknowledge an Accessibility write to
/// a rich editor without changing it. Type there as the keyboard would and
/// read the field back, instead of trusting the acknowledgement.
// WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
enum LiveMacTyping {
    /// How long the field may take to publish the typed text, in milliseconds.
    static let checks = [0, 16, 32, 65, 120, 200, 300]
    private static let gap = 5

    static let notSent = AgentWorkError.issue("not_sent", "The text is in the field, but Return was not pressed and nothing was sent. Do not type it again. Check the field and ask or continue from there.")

    /// Editors keep an invisible mark or a last line break in an empty field.
    /// Only those may differ. A missing or changed character never passes.
    static func plain(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{00a0}", with: " ")
        text.unicodeScalars.removeAll { ["\u{200b}", "\u{2060}", "\u{feff}"].contains($0) }
        while text.last?.isNewline == true { text.removeLast() }
        return text
    }

    /// - Parameters:
    ///   - ready: the original field still has the focus in the front window.
    ///   - read: the current value of that field.
    ///   - post: false guarantees that nothing was sent.
    static func enter(_ text: String, into value: String, selection: NSRange?,
                      isolation: isolated (any Actor)? = #isolation,
                      ready: () -> Bool, read: () -> String?, post: (String) -> Bool,
                      pause: (Int) async throws -> Void) async throws {
        let empty = plain(value).isEmpty
        let base = empty ? "" : value, range = empty ? nil : selection
        // An empty editor can report its hint as the value. Typing at the
        // start then leaves only the typed text.
        let hint = !empty && selection == NSRange(location: 0, length: 0)
        func shows(_ typed: String) throws -> Bool {
            guard let now = read().map(plain) else { return false }
            return try now == plain(AgentMacWindow.inserting(typed, into: base, selection: range)) || (hint && now == plain(typed))
        }
        func confirm(_ typed: String) async throws {
            for delay in checks {
                if delay > 0 { try await pause(delay) }
                guard ready() else { throw AgentMacAccess.unknown }
                if try shows(typed) { return }
            }
            throw AgentMacAccess.unknown
        }
        // Reject a stale selection and an impossible text before any key.
        _ = try AgentMacWindow.inserting(text, into: base, selection: range)
        guard let chunks = DropUnicodeInput.chunks(text) else {
            throw AgentWorkError.issue("unsupported_text", "This text cannot be typed here. No text was entered.")
        }
        var sent = ""
        for chunk in chunks {
            if !sent.isEmpty { try await pause(gap) }
            guard ready() else { throw sent.isEmpty ? AgentMacAccess.changed : AgentMacAccess.unknown }
            guard post(chunk) else {
                throw sent.isEmpty ? AgentWorkError.issue("post_access", "Check Whytap’s Accessibility permission and the target field.")
                    : AgentMacAccess.unknown
            }
            let first = sent.isEmpty
            sent += chunk
            // Learn from a few characters whether the field takes keys.
            if first, chunks.count > 1 { try await confirm(sent) }
        }
        try await confirm(text)
    }
}
