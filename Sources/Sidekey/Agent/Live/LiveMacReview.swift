import Foundation
import WhytapCaseKit

// WHY: .project-docs/decisions/2026-12-27-live-mac-review.md
/// The model sees icons and the app can read native labels. Either can
/// require review. A model's "navigate" must never override a Send button.
enum LiveMacIntent: String, Sendable {
    case navigate, send, publish

    static func label(_ raw: String) -> Self? {
        let label = AgentLiveSession.normalized(raw)
        let words = label.split(separator: " ")
        switch words.first {
        case "отправить", "отослать", "отправка", "поделиться", "send", "submit", "share",
             "sendmessage", "sendbutton", "sendmessagebutton", "submitbutton", "отправь": return .send
        case "опубликовать", "публикация", "разместить", "publish", "post", "publishbutton",
             "publishpost", "postbutton", "postmessage": return .publish
        default: return nil
        }
    }

    static func decision(action: String, intent: Self?, target: Target?) -> Self? {
        guard ["click", "press", "enter"].contains(action) else { return nil }
        if let local = target?.submission { return local }
        if let intent, intent != .navigate { return intent }
        if action == "enter" { return .send }
        return nil
    }

    struct Target: Sendable, Equatable {
        let role: String
        let label: String
        var identifier = ""
        var draft: String?
        var submission: LiveMacIntent? {
            guard !["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { return nil }
            if let action = LiveMacIntent.label(label) ?? LiveMacIntent.label(identifier) { return action }
            // App namespaces commonly precede an action ID, e.g.
            // "chat.sendMessageButton". Never scan arbitrary message text.
            for part in identifier.split(whereSeparator: { !$0.isLetter }) {
                if let action = LiveMacIntent.label(String(part)) { return action }
            }
            return nil
        }
        var navigates: Bool {
            ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXRow", "AXLink",
             "AXTabButton", "AXRadioButton", "AXScrollBar", "AXList"].contains(role)
        }
    }
}

extension AgentWorkTurn {
    /// Capture the concrete view before asking. A later click must satisfy
    /// the original checks again, including the same AX element and label.
    func prepareMacReview(_ call: NativeAgentToolCall) async throws -> Bool {
        macReview = nil
        macNavigation = false
        macClickFailure = nil
        guard let app = pendingMac, let live = liveTurn, live.usingMac, app == macSubject else { return false }
        let input = call.arguments["arguments"]
        let data: Data
        if let raw = input as? String { data = Data(raw.utf8) }
        else if let dict = input as? [String: Any] { data = try JSONSerialization.data(withJSONObject: dict) }
        else { return false }
        guard let args = try? JSONDecoder().decode(AgentFields.self, from: data),
              let action = args["action"]?.string, ["click", "press", "enter"].contains(action) else { return false }
        let bound: AgentMacAccess.Window?
        var target: LiveMacIntent.Target?
        let id = args["id"]?.string
        // The executor awaits the same binding. Let its normal tool-error
        // path report unavailable windows instead of failing the whole turn.
        if id == nil, action == "click" { bound = try? await pointerBinding?.value }
        else { bound = window }
        if let bound, bound.app == app {
            if action == "click", let view = bound.view, id == nil || id == view.id, let inspect = view.target {
                do {
                    let point = try LiveMacPointer(kind: .click, args: args, bounds: view.bounds)
                    target = try await inspect(point)
                } catch let issue as AgentWorkError {
                    // Preserve the normal one-time control lookup after a
                    // miss. A failed inspection can never issue a click.
                    macClickFailure = issue
                    return false
                }
            } else if let element = bound.controls.first(where: { $0.id == id }) {
                target = element.reviewTarget ?? .init(role: element.role, label: element.label,
                                                        draft: action == "enter" ? element.text : nil)
            }
        }
        try validate()
        guard app == store.ports.mac?.front(), live.computer?.closed == false else {
            macClickFailure = AgentMacAccess.changed
            return false
        }
        guard let decision = LiveMacIntent.decision(action: action, intent: call.macIntent, target: target) else {
            // Explicit navigation may proceed while the user is describing
            // the next step. An unclassified click still waits for a pause.
            macNavigation = target?.navigates == true || call.macIntent == .navigate
            return false
        }
        var details: [String: String] = ["Confirmation": decision == .publish ? "Publish" : "Send"]
        if let bound, bound.app == app, !bound.title.isEmpty { details["Window"] = bound.title }
        if let target, !target.label.isEmpty { details["Control"] = target.label }
        if let draft = target?.draft, !draft.isEmpty { details["Draft"] = draft }
        macReview = details
        return true
    }
}

enum LiveReviewVoice {
    /// No ordinary "yes", questions, quotation marks or embedded decisions.
    static func choice(_ phrase: String) -> Bool? {
        let text = phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.hasSuffix("?") else { return nil }
        let command = text.last == "." || text.last == "!" ? String(text.dropLast()) : text
        switch command {
        case "подтверждаю", "allow", "confirm", "i confirm": return true
        case "отмена", "отмени", "не отправляй", "нет", "deny", "cancel", "no", "don't send": return false
        default: return nil
        }
    }
}
