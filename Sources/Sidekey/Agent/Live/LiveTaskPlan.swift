import Foundation

/// One line of the short plan the island shows while a longer request runs.
struct AgentTaskStep: Equatable, Sendable {
    enum State: String, CaseIterable, Sendable { case pending, active, done, failed }
    let title: String
    var state: State
    /// A local window check has served its purpose after the next verified action.
    var isLaunchReceipt = false
}

/// The Agent's own plan for a spoken or typed Live request with several
/// actions. It is presentation only: it never approves, orders or proves an
/// action, and it travels with the next tool call instead of a separate
/// request to the model.
// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
struct LiveTaskPlan {
    static let name = "task_steps"
    static let finished = "finished_steps"
    static let sizes = 1...6

    private(set) var steps: [AgentTaskStep] = []
    /// The final call's list; nil until it comes (or when it left it out).
    private var completed: [Int]?

    static var definition: [String: Any] {
        ["name": name, "strict": true,
         "description": "Show the user a useful checklist of actions and update it. Always send it in the same response as the next tool call.",
         "parameters": ["type": "object", "additionalProperties": false, "required": ["steps"],
                        "properties": ["steps": [
                            "type": "array", "description": "The whole plan in order, 1 to 6 steps.",
                            "items": ["type": "object", "additionalProperties": false, "required": ["title", "state"],
                                      "properties": ["title": ["type": "string", "description": "2 to 6 words in the user's language."],
                                                     "state": ["type": "string", "enum": AgentTaskStep.State.allCases.map(\.rawValue)]]]]]]]
    }

    static let instructions = """

    Use task_steps only when seeing the actions helps the user follow the task. Show a short
    checklist alongside the first action. Update it alongside a later action when a step changes:
    one step is active, done only after its tool result confirms it, failed when it did not work.
    task_steps may accompany any other call, including use_computer and finish_answer. Do not use it
    for a question or to ask permission. For a single action show one step only when useful.
    Name outcomes in the user's language. Omit clicks, coordinates, reads and internal tool names.
    Rewrite it when the request changes. On your terminal call set finished_steps to the numbers (from 1) of the steps you
    completed and verified, or [] without a plan.
    """

    private static func terminal(_ name: String) -> Bool {
        name == NativeAgentFinalAnswer.toolName || name == LiveMacCommand.textUser.rawValue
    }

    static func configure(_ tools: inout [[String: Any]]) {
        for i in tools.indices {
            guard let name = tools[i]["name"] as? String, terminal(name),
                  var schema = tools[i]["parameters"] as? [String: Any],
                  var properties = schema["properties"] as? [String: Any],
                  var required = schema["required"] as? [String] else { continue }
            properties[finished] = ["type": "array", "items": ["type": "integer"],
                                    "description": "Numbers of the verified task_steps, from 1. [] without a plan."]
            required.append(finished)
            schema["properties"] = properties
            schema["required"] = required
            tools[i]["parameters"] = schema
        }
        tools.insert(definition, at: max(0, tools.count - 1))
    }

    /// Takes the plan out of a response before the rules about single calls,
    /// receipts and limits look at it. Every taken call still needs its
    /// result in the next request.
    mutating func take(from calls: inout [NativeAgentToolCall]) -> [(NativeAgentToolCall, NativeAgentToolResult)] {
        var answers: [(NativeAgentToolCall, NativeAgentToolResult)] = []
        // A response that stays silent has nothing to plan.
        let silent = calls.contains { $0.name == LiveSilence.name }
        for call in calls where call.name == Self.name {
            if !silent, let next = Self.read(call.arguments) {
                steps = next
                answers.append((call, .init(text: "Shown.")))
            } else {
                answers.append((call, .init(text: "Not shown. Send 1 to 6 steps with short titles.")))
            }
        }
        calls.removeAll { $0.name == Self.name }
        for i in calls.indices where Self.terminal(calls[i].name) {
            var arguments = calls[i].arguments
            guard let raw = arguments.removeValue(forKey: Self.finished) else { continue }
            calls[i] = .init(id: calls[i].id, name: calls[i].name, arguments: arguments)
            completed = (raw as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }
        }
        return answers
    }

    /// The plan beside the reply. Nothing is running any more, and a step the
    /// Agent did not name stays unfinished rather than looking done.
    mutating func finish(verified: Bool) {
        for i in steps.indices {
            if completed?.contains(i + 1) == true || (completed == nil && verified && steps[i].state == .active) {
                steps[i].state = .done
            } else if steps[i].state == .active {
                steps[i].state = .pending
            }
        }
    }

    private static func read(_ arguments: [String: Any]) -> [AgentTaskStep]? {
        guard let rows = arguments["steps"] as? [[String: Any]], sizes.contains(rows.count) else { return nil }
        var working = false
        var result: [AgentTaskStep] = []
        for row in rows {
            guard let raw = row["title"] as? String,
                  var state = (row["state"] as? String).flatMap(AgentTaskStep.State.init(rawValue:)) else { return nil }
            let title = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !title.isEmpty else { return nil }
            if state == .active {
                if working { state = .pending }
                working = true
            }
            result.append(.init(title: String(title.prefix(80)), state: state))
        }
        return result
    }
}
