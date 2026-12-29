import Foundation
import WhytapCaseKit

// WHY: .project-docs/decisions/2026-12-27-live-mac-review.md
/// The model sees icons and the app can read native labels. Either can
/// require review. A model's "navigate" must never override a Send button.
enum LiveMacIntent: String, Sendable {
    case navigate, send, publish, pay, delete, irreversible

    /// Intents that need the user's decision on the final control.
    static let reviewed: [Self] = [.send, .publish, .pay, .delete, .irreversible]
    /// The first word of the card.
    var title: String {
        self == .irreversible ? "Irreversible action" : rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    static func label(_ raw: String) -> Self? {
        let label = AgentLiveSession.normalized(raw)
        let words = label.split(separator: " ")
        switch words.first {
        case "отправить", "отослать", "отправка", "поделиться", "send", "submit", "share",
             "sendmessage", "sendbutton", "sendmessagebutton", "submitbutton", "отправь": return .send
        case "опубликовать", "публикация", "разместить", "publish", "post", "publishbutton",
             "publishpost", "postbutton", "postmessage": return .publish
        // Only words that name the final step. The model classifies the rest.
        // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
        case "оплатить", "заплатить", "pay", "purchase", "paynow", "paybutton", "buynow", "buybutton",
             "placeorder", "purchasebutton": return .pay
        case "удалить", "стереть", "delete", "erase", "deletebutton", "deleteaccount": return .delete
        case "destroy", "purge", "уничтожить": return .irreversible
        default:
            if ["permanently delete", "delete permanently", "empty trash", "empty bin", "очистить корзину",
                "удалить навсегда", "удалить безвозвратно"].contains(label) { return .delete }
            if ["factory reset", "reset to factory settings", "сбросить до заводских настроек",
                "revoke access", "отозвать доступ", "merge pull request", "confirm merge",
                "grant access", "предоставить доступ", "accept terms", "принять условия"].contains(label) {
                return .irreversible
            }
            return ["buy", "buy now", "купить", "купить сейчас", "place order", "place your order", "оформить заказ",
                    "confirm payment", "confirm purchase", "confirm order", "подтвердить оплату", "подтвердить покупку",
                    "подтвердить заказ"].contains(label) ? .pay : nil
        }
    }

    static func decision(action: String, intent: Self?, target: Target?) -> Self? {
        // Return after typing is always a submission of that text.
        if action == LiveMacCommand.textPC.rawValue { return intent == .publish ? .publish : .send }
        guard ["click", "press", "enter"].contains(action) else { return nil }
        if let local = target?.submission { return local }
        if let intent, intent != .navigate { return intent }
        if action == "enter" && target?.role != "AXSearchField" { return .send }
        return nil
    }

    struct Target: Sendable, Equatable {
        let role: String
        let label: String
        var identifier = ""
        var draft: String?
        var submission: LiveMacIntent? {
            guard !["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { return nil }
            if let action = LiveMacIntent.label(label) ?? LiveMacIntent.label(identifier) {
                // A chat called "Pay rent" or a "Delete account" tab only opens.
                return navigates && (action == .pay || action == .delete || action == .irreversible) ? nil : action
            }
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
              let action = args["action"]?.string else { return false }
        let types = action == LiveMacCommand.textPC.rawValue && args["enter"]?.bool == true
        guard types || ["click", "press", "enter"].contains(action) else { return false }
        let bound: AgentMacAccess.Window?
        var target: LiveMacIntent.Target?
        let id = args["id"]?.string
        // The executor awaits the same binding. Let its normal tool-error
        // path report unavailable windows instead of failing the whole turn.
        if id == nil, action == "click" || types { bound = try? await pointerBinding?.value }
        else { bound = window }
        if types, bound == nil {
            macClickFailure = AgentMacAccess.changed
            return false
        }
        if let bound, bound.app == app {
            if types {
                guard let caret = bound.view?.caret else {
                    // Nothing to approve yet. The executor returns the fields.
                    macClickFailure = AgentWorkError.issue("no_focus", "Focus the requested editable field first. No text was entered.")
                    return false
                }
                target = caret
            } else if action == "click", let view = bound.view, id == nil || id == view.id, let inspect = view.target {
                do {
                    let point = try LiveMacPointer(kind: .click, args: args, bounds: view.bounds)
                    if let refusal = obstacle?.refusal(point, in: app, bounds: view.bounds) { throw refusal }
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
        let intent = call.macIntent ?? args["intent"]?.string.flatMap(LiveMacIntent.init(rawValue:))
        guard let decision = LiveMacIntent.decision(action: action, intent: intent, target: target) else {
            // Explicit navigation may proceed while the user is describing
            // the next step. An unclassified click still waits for a pause.
            macNavigation = target?.navigates == true || call.macIntent == .navigate
            return false
        }
        if pendingEffect == app {
            macClickFailure = .issue("unconfirmed", "Check the previous reviewed action with whytap_mac_inspect before continuing. No new action was issued. Do not resubmit.")
            return false
        }
        var details: [String: String] = ["Confirmation": decision.title]
        if let bound, bound.app == app, !bound.title.isEmpty { details["Window"] = bound.title }
        if let target, !target.label.isEmpty { details["Control"] = target.label }
        if let draft = target?.draft, !LiveMacTyping.plain(draft).isEmpty { details[types ? "Already in the field" : "Draft"] = draft }
        macReview = details
        return true
    }
}

enum LiveReviewVoice {
    /// No ordinary "yes", questions, quotation marks or embedded decisions.
    static func choice(_ phrase: String, intent: LiveMacIntent? = nil) -> Bool? {
        let text = phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.hasSuffix("?") else { return nil }
        let command = text.last == "." || text.last == "!" ? String(text.dropLast()) : text
        switch command {
        case "подтверждаю", "allow", "confirm", "i confirm": return true
        case "отмена", "отмени", "не отправляй", "не публикуй", "не удаляй", "не оплачивай",
             "нет", "deny", "cancel", "no", "don't send": return false
        case "отправляй", "да, отправляй", "да отправляй", "send it": return intent == .send ? true : nil
        case "публикуй", "опубликуй", "publish it": return intent == .publish ? true : nil
        case "удаляй", "delete it": return intent == .delete ? true : nil
        case "оплачивай", "pay now": return intent == .pay ? true : nil
        default: return nil
        }
    }
}
