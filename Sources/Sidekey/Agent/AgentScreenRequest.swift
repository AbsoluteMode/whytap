import Foundation

/// Match only a direct request in the user's own words. Never run this on a
/// prompt assembled from selected text, a saved shortcut or a model response.
enum AgentScreenRequest {
    static func question(_ input: String, acceptMode: Bool) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        if words.first?.lowercased() == "/screen" {
            return words.count == 2 ? String(words[1]) : "Describe my screen."
        }
        // Outside Accept mode the interactive harness can already request
        // a frame through the separate screen tool.
        guard acceptMode, text.utf8.count <= 600,
              text.localizedCaseInsensitiveContains("экран") || text.localizedCaseInsensitiveContains("screen") else { return nil }
        let query = text.lowercased().replacingOccurrences(of: #"[\s,]+"#, with: " ", options: .regularExpression)
        let patterns = [
            #"^(?:а )?(?:ты )?(?:можешь (?:увидеть|видеть)|видишь)(?: ли)?(?: ты)?(?: сейчас)? (?:мой )?экран"#,
            #"^(?:скажи |прочитай |посмотри )?что (?:у меня )?(?:сейчас )?(?:ты видишь |видно |написано |открыто |отображается |показано |происходит )?(?:сейчас )?(?:у меня )?на (?:мо[её]м )?экране"#,
            #"^(?:пожалуйста )?(?:посмотри на |опиши |прочитай )(?:мой )?экран"#,
            #"^(?:can you see|describe|look at|read) my screen"#,
            #"^what (?:do you see|can you see|is|is written|is visible) on (?:my|the) screen"#,
            #"^what['’]s on (?:my|the) screen"#
        ]
        // Dictated questions can end with a request to discard prior context.
        let reset = #"(?:[?!.]+ (?:забудь (?:про )?(?:прошлую задачу|предыдущий вопрос|контекст)|forget (?:the )?previous (?:task|question)))?"#
        let end = #"(?: пожалуйста| right now| please)?"# + reset + #"[?!.]*$"#
        return patterns.contains { query.range(of: $0 + end, options: .regularExpression) != nil } ? text : nil
    }
}
