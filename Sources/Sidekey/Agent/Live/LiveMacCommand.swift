import Foundation

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// Short calls for Computer Use. Reuse the normal validation, answer and
/// receipt paths and leave the provider's original call IDs untouched.
enum LiveMacCommand: String, CaseIterable {
    case leftClick = "left_click"
    case rightClick = "right_click"
    case scroll
    case fillField = "fill_field"
    case textPC = "text_pc"
    case textUser = "text_user"

    private var description: String {
        switch self {
        case .leftClick:
            return "Left click a visible target once. No prior inspect needed. If already listed with press, use whytap_mac_action with its id instead. Set intent to send for a message, reply, share or form submission, publish for a post, pay for a final payment or order, delete for deletion, irreversible for any other final commitment that cannot be undone, otherwise navigate. Aim at its center. x,y are thousandths from top left (0...999) of the latest full display."
        case .rightClick:
            return "Right click once to open the requested target's context menu. x,y are thousandths from top left (0...999). Look at the new view before choosing an item."
        case .scroll:
            return "Scroll vertically inside the requested pane at x,y (0...999 from top left of the latest full display). dy is a nonzero distance in points, +down or -up, up to \(LiveMacPointer.maxScroll). Use one step and inspect the new view."
        case .fillField:
            return "Fill a visible empty field in one step. Use its center x,y (0...999 from top left of the latest full display) and literal text. Whytap locates the editor, focuses it and verifies the text. No prior click or inspection. Never replaces a draft or submits."
        case .textPC:
            return "Use once to send or publish in a verified conversation where Return submits. Point x,y at the empty message editor (0...999 from top left). No prior click, focus, inspection or typing. Whytap focuses it, shows your question and types and presses Return only on approval. Use -1,-1 for the current caret. For typing only use submit none and -1,-1. Never click Send afterwards."
        case .textUser:
            return "End this turn with a brief answer or ask for missing information in Whytap. Never ask for permission here. Put a send or publish question on the actual action. Does not type into any app. Use alone, after checking the result."
        }
    }

    var definition: [String: Any] {
        let properties: [String: Any]
        let question = ["type": "string", "description": "For send or publish ask one short natural question in the user's language about this exact action. Name the destination if known. Leave empty otherwise."]
        switch self {
        case .leftClick, .rightClick, .scroll, .fillField:
            // Anthropic answers 400 to numeric limits in a strict schema. The
            // descriptions state them and LiveMacPointer checks them.
            // WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
            let axis = ["type": "integer"]
            var params: [String: Any] = ["x": axis, "y": axis]
            if self == .scroll { params["dy"] = axis }
            if self == .fillField {
                params["text"] = ["type": "string"]
                params["finish_when_verified"] = ["type": "boolean", "description":
                    "True only if this draft-only edit completes the entire request and needs no reply. False for a send, more actions, a question or any uncertainty."]
            }
            if self == .leftClick {
                params["intent"] = ["type": "string", "enum": ([LiveMacIntent.navigate] + LiveMacIntent.reviewed).map(\.rawValue)]
                params["question"] = question
            }
            properties = params
        case .textPC:
            properties = ["text": ["type": "string"], "question": question,
                          "x": ["type": "integer"], "y": ["type": "integer"],
                          "submit": ["type": "string", "enum": ["none", "send", "publish"]]]
        case .textUser:
            properties = ["text": ["type": "string"]]
        }
        return ["name": rawValue, "description": description, "strict": true,
                "parameters": ["type": "object", "additionalProperties": false,
                               "properties": properties, "required": properties.keys.sorted()]]
    }

    static func normalize(_ call: NativeAgentToolCall) -> NativeAgentToolCall {
        guard let command = Self(rawValue: call.name) else { return namedQuestion(call) }
        var input = call.arguments
        var intent: LiveMacIntent?
        var field: (x: Int, y: Int)?
        var question: String?
        var finishAfterFill = false
        if command == .leftClick || command == .textPC, let value = input.removeValue(forKey: "question") {
            guard let line = value as? String else { return call }
            question = line
        }
        switch command {
        case .leftClick, .rightClick:
            if command == .leftClick, let value = input.removeValue(forKey: "intent") {
                guard let word = value as? String, let kind = LiveMacIntent(rawValue: word) else { return call }
                intent = kind
            }
            guard Set(input.keys) == ["x", "y"] else { return call }
            input["action"] = command == .leftClick ? LiveMacPointer.Kind.click.rawValue : LiveMacPointer.Kind.rightClick.rawValue
        case .scroll:
            guard Set(input.keys) == ["x", "y", "dy"] else { return call }
            input["action"] = command.rawValue
        case .fillField:
            if let raw = input.removeValue(forKey: "finish_when_verified") {
                guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return call }
                finishAfterFill = flag.boolValue
            }
            guard Set(input.keys) == ["x", "y", "text"], input["text"] is String else { return call }
            input["action"] = command.rawValue
        case .textPC:
            // One reviewed action, so a message needs one step and one card.
            // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
            guard input["enter"] == nil else { return call }
            if let value = input.removeValue(forKey: "submit") {
                guard let word = value as? String, ["none", "send", "publish"].contains(word) else { return call }
                intent = LiveMacIntent(rawValue: word)
                if intent != nil { input["enter"] = true }
            }
            // Never turn broken coordinates into a write to the current field.
            // Older callers that omit both coordinates still mean the caret.
            if input["x"] != nil || input["y"] != nil {
                guard let x = axis(input.removeValue(forKey: "x")),
                      let y = axis(input.removeValue(forKey: "y")) else { return call }
                if x != -1 || y != -1 {
                    guard x >= 0, y >= 0, intent != nil else { return call }
                    field = (x, y)
                }
            }
            guard input["text"] is String, input.count == (intent == nil ? 1 : 2) else { return call }
            input["action"] = command.rawValue
        case .textUser:
            guard input.count == 1, let text = input["text"] as? String else { return call }
            return .init(id: call.id, name: NativeAgentFinalAnswer.toolName,
                         arguments: ["status": "answered", "answer": text, "sources": [], "actions": []])
        }
        return .init(id: call.id, name: NativeAgentAppControl.toolName,
                     macQuestion: question, macField: field, macIntent: intent, finishAfterFill: finishAfterFill,
                     arguments: ["operation": AgentWorkCommand.macAction.name, "arguments": input])
    }

    private static func axis(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let coordinate = value as? Int, (-1...999).contains(coordinate) else { return nil }
        return coordinate
    }

    /// A named control can submit the same draft. Keep its question outside
    /// the executable arguments, just like the two visual shortcuts.
    private static func namedQuestion(_ call: NativeAgentToolCall) -> NativeAgentToolCall {
        guard call.name == NativeAgentAppControl.toolName,
              call.arguments["operation"] as? String == AgentWorkCommand.macAction.name else { return call }
        var input = call.arguments
        let raw = input["arguments"]
        var fields = raw as? [String: Any]
        if let json = raw as? String, json.utf8.count <= 256 * 1024, json.contains("question") {
            fields = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        }
        guard var fields, let action = fields["action"] as? String, ["press", "enter", "click"].contains(action),
              let question = fields.removeValue(forKey: "question") as? String else { return call }
        input["arguments"] = fields
        return .init(id: call.id, name: call.name, macQuestion: question, arguments: input)
    }
}
