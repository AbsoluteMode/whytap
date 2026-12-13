import AppKit

struct PermissionPrompt: Equatable, Identifiable {
    let id: String          // == control_request request_id
    let toolName: String
    let summary: String
    let inputJSON: String    // echoed on allow

    private var payload: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8))) as? [String: Any]
    }
    var action: String { payload?["name"] as? String ?? toolName }
    static func telegramServer(_ name: String) -> Bool {
        name.split(separator: ":").last?.lowercased() == "telegram"
    }
    static let chatActions: Set<String> = ["send_message", "send_file", "read_messages"]
    var isTelegramChat: Bool { Self.telegramServer(toolName) && Self.chatActions.contains(action) && !summary.isEmpty }
    var isChatRead: Bool { isTelegramChat && action == "read_messages" }
    var attachmentPath: String? {
        guard isTelegramChat, action == "send_file" else { return nil }
        return (payload?["arguments"] as? [String: Any])?["path"] as? String
    }
    var heading: String {
        guard isTelegramChat else { return toolName }
        if isChatRead { return "Telegram · Read chat" }
        return attachmentPath == nil ? "Telegram · Send message" : "Telegram · Send file"
    }
    var detail: String {
        guard let args = payload?["arguments"] as? [String: Any] else { return inputJSON }
        if isTelegramChat {
            if isChatRead, let count = args["limit"] as? Int {
                return count == 1 ? "Read the latest message" : "Read the last \(count) messages"
            }
            if action == "send_file" { return args["caption"] as? String ?? "" }
            if let text = args["text"] as? String { return text }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        else { return inputJSON }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Arm on presentation. Pressing or releasing Option is part of the chord
/// and must not restart the delay or cancel a valid decision.
@MainActor
final class AgentApprovalKeys {
    private var presented = ContinuousClock.now

    func reset() { presented = .now }

    func handle(keyCode: UInt32, flags: NSEvent.ModifierFlags, repeating: Bool,
                decide: (Bool) -> Void) -> Bool {
        guard let allow = HotkeyConfiguration.agentDecision(keyCode: keyCode, flags: flags) else { return false }
        guard !repeating, !allow || presented.duration(to: .now) >= .milliseconds(500) else { return true }
        decide(allow)
        return true
    }
}
