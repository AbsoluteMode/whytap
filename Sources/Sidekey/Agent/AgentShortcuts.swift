import Foundation

/// Classify the user's input before acquiring a selection or opening a history row.
struct AgentShortcuts {
    enum Route: Equatable {
        case local(String)
        case panel(AgentPanelRequest)
        case harness(String)
    }

    let historyTitle: String
    private(set) var describeAttachmentsOnly = false
    private let immediate: Route?

    /// Only a direct, interactive Whytap Agent request uses this initializer.
    init?(showPanel input: String) {
        guard let request = AgentPanelRequest(input) else { return nil }
        historyTitle = input
        immediate = .panel(request)
    }

    /// Older commands may contain private instructions. Discard the whole
    /// input here so no later path can forward it or use it as a title.
    init(_ input: String, screenTool: String = AgentHarnessFlags.screenTool, hasAttachments: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.hasPrefix("/"), query.range(
            // Punctuation can introduce private arguments. Keep distinct
            // command names and paths such as /skills-library and /skill/file.
            of: #"^/\s*(?:skills?(?![-/][\p{L}\p{N}])|(?:save|forget)(?:\s*[-_]\s*|\s+)skills?)(?![\p{L}\p{M}\p{N}])"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            historyTitle = "Unavailable command"
            immediate = .local("This command is unavailable.")
            return
        }

        // Never let an attachment turn into a calculator, local command,
        // implicit selection or screen request. Retired commands above keep
        // their existing local privacy boundary.
        if hasAttachments {
            describeAttachmentsOnly = query.isEmpty
            historyTitle = query.isEmpty ? "Attachments" : input
            immediate = .harness(query.isEmpty ? "Describe the attached content and summarize its key points." : input)
            return
        }
        historyTitle = input
        if let result = Self.arithmetic(query) {
            immediate = .local(result)
        } else if query.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() == "/screen" {
            let question = query.dropFirst("/screen".count).trimmingCharacters(in: .whitespacesAndNewlines)
            immediate = .harness("Capture my screen once with the \(screenTool) tool, then answer from that image: "
                                 + (question.isEmpty ? "Describe my screen." : question))
        } else {
            immediate = nil
        }
    }

    /// Avoid the synthetic Cmd+C and its settle delay for standalone commands.
    var needsSelection: Bool { immediate == nil }

    func route(selection: String?) -> Route {
        if let immediate { return immediate }
        let command = historyTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard command == "/words" || command == "/chars" else { return .harness(historyTitle) }
        guard let selection, !selection.isEmpty else { return .local("Select some text first.") }
        let count = command == "/chars" ? selection.count : selection.split(whereSeparator: \.isWhitespace).count
        return .local(String(count))
    }

    /// Deliberately narrow grammar. No expression evaluator, shell, dates or units.
    static func arithmetic(_ query: String) -> String? {
        guard query.utf8.count <= 120 else { return nil }
        var text = query.lowercased()
        if text.hasPrefix("/calc ") {
            text = text.dropFirst(6).replacingOccurrences(of: "/", with: " ÷ ")
                .replacingOccurrences(of: "-", with: " минус ")
        }
        let pattern = #"^(?:(?:сколько будет|сколько|what is)\s+)?([0-9]{1,12})\s*(\+|×|\*|÷|умножить на|разделить на|плюс|минус|\s[-/]\s)\s*([0-9]{1,12})[?\.]?$"#
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        func part(_ i: Int) -> String { (text as NSString).substring(with: match.range(at: i)) }
        guard let left = Decimal(string: part(1)), let right = Decimal(string: part(3)) else { return nil }
        let result: Decimal
        switch part(2).trimmingCharacters(in: .whitespaces) {
        case "+", "плюс": result = left + right
        case "-", "минус": result = left - right
        case "×", "*", "умножить на": result = left * right
        default:
            guard right != 0 else { return nil }
            result = left / right
        }
        return NSDecimalNumber(decimal: result).stringValue
    }
}
