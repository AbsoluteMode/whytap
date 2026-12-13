import Foundation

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

/// A physical Y can be the first letter of a word in another layout. Require
/// quiet on both sides of the keystroke. A second press cancels the first.
@MainActor
final class AgentApprovalKeys {
    private var lastInput = ContinuousClock.now
    private var confirmation: Task<Void, Never>?

    func reset() {
        confirmation?.cancel()
        confirmation = nil
        lastInput = .now
    }

    func handle(_ key: CaseApprovalKey?, modified: Bool, repeating: Bool,
                decide: @escaping (Bool) -> Void) -> Bool {
        let ready = lastInput.duration(to: .now) >= .milliseconds(500)
        reset()
        guard !modified, key == .yes || key == .no || key == .escape else { return false }
        guard !repeating else { return true }
        if key != .yes { decide(false) }
        else if ready {
            confirmation = Task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                decide(true)
            }
        }
        return true
    }
}
