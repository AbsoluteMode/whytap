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

    /// Apps can reuse the same AX node and Send button when switching
    /// chats. Also bind the editor name and identifier while they exist.
    struct Editor: Sendable, Equatable {
        let role: String
        let label: String
        let identifier: String
        var placeholder = false

        func matchesAfterTyping(_ current: Self) -> Bool {
            guard role == current.role, identifier == current.identifier else { return false }
            // Some apps remove their placeholder as soon as the user
            // types. A different label or a lost title still invalidates it.
            return label == current.label || (placeholder && current.label.isEmpty && !identifier.isEmpty)
        }
    }

    struct Target: Sendable, Equatable {
        let role: String
        let label: String
        var identifier = ""
        var draft: String?
        var editor: Editor?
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
    // WHY: .project-docs/decisions/2026-12-29-live-conversational-review.md
    /// Focus is reversible. Bind the actual empty editor now, so a single
    /// provider decision can propose a message without an inspect/focus loop.
    /// No text or Return goes to the app until the same binding is approved.
    private func messageField(_ field: (x: Int, y: Int), in window: AgentMacAccess.Window,
                              live: AgentLiveTurn) async throws -> LiveMacIntent.Target {
        let app = window.app
        guard offersMacCommands, let mac = store.ports.mac, let view = window.view,
              let focus = view.focusField, view.insert != nil, let computer = live.computer,
              let shown = computer.shown, !AgentMacAccess.runsCommands(app.bundle) else {
            throw AgentMacAccess.missedTarget
        }
        func check() async throws {
            try await live.beforeEffect(waitForSpeech: false)
            try validate()
            guard live.computer === computer, computer.shown?.time == shown.time,
                  macSubject == app, app == mac.front(), mac.available(),
                  view.bounds == mac.displayBounds(computer.display),
                  window.created.duration(to: .now) < .seconds(90) else { throw AgentMacAccess.changed }
        }
        try await check()
        let point = try LiveMacPointer(kind: .click, args: ["x": .int(field.x), "y": .int(field.y)], bounds: view.bounds)
        guard point.matches(shown: shown, latest: try live.latestFrame(), bounds: view.bounds) else {
            throw AgentMacAccess.changed
        }
        let target = try await focus(point)
        try await check()
        return target
    }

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
        var pointer: LiveMacPointer?
        let id = args["id"]?.string
        // The executor awaits the same binding. Let its normal tool-error
        // path report unavailable windows instead of failing the whole turn.
        if id == nil, action == "click" || types { bound = try? await pointerBinding?.value }
        else { bound = window }
        if types {
            do {
                guard let bound, bound.app == app else { throw AgentMacAccess.changed }
                try args.check(["action", "text", "enter"])
                _ = try args.string("text", max: 8192)
                if pendingEffect == app { throw Self.needsObservation }
                if let field = call.macField {
                    target = try await messageField(field, in: bound, live: live)
                } else {
                    target = bound.view?.caret
                }
                guard let target, target.role != "AXSearchField" else {
                    throw AgentWorkError.issue("no_focus", "Point text_pc at the empty message editor or focus the intended field. Nothing typed.")
                }
            } catch let issue as AgentWorkError {
                macClickFailure = issue
                return false
            }
        } else if let bound, bound.app == app {
            if action == "click", let view = bound.view, id == nil || id == view.id {
                do {
                    let point = try LiveMacPointer(kind: .click, args: args, bounds: view.bounds)
                    if let refusal = obstacle?.refusal(point, in: app, bounds: view.bounds) { throw refusal }
                    pointer = point
                    target = try await view.target?(point)
                } catch let issue as AgentWorkError {
                    // Preserve the normal one-time control lookup after a
                    // miss. A failed inspection can never issue a click.
                    macClickFailure = issue
                    return false
                }
            } else if let element = bound.controls.first(where: { $0.id == id }),
                      let operation = AgentMacAccess.Operation(rawValue: action), element.actions.contains(operation) {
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
            macClickFailure = Self.needsObservation
            return false
        }
        guard let bound, bound.app == app, bound.created.duration(to: .now) < .seconds(90),
              !live.hasAddition, let mac = store.ports.mac, mac.available(),
              pointer != nil || types || target != nil else {
            macClickFailure = AgentMacAccess.changed
            return false
        }
        // Accessibility can still find a button at the old coordinates
        // after the page changes. Ask only for a current hit.
        // AgentMacAccess repeats this check after the user answers.
        if let pointer {
            guard let view = bound.view, let computer = live.computer, let shown = computer.shown,
                  view.bounds == mac.displayBounds(computer.display),
                  pointer.matches(shown: shown, latest: try live.latestFrame(), bounds: view.bounds) else {
                macClickFailure = AgentMacAccess.changed
                return false
            }
        }
        if decision == .send || decision == .publish {
            let proposal = LiveMacSubmission(app: app, window: bound.title, editor: target?.editor,
                                             draft: types ? args["text"]?.string : target?.draft)
            if reviewedSubmissions.contains(where: { $0.repeats(proposal) }) {
                macClickFailure = .issue("already_reviewed", "Already reviewed. No further input was issued. Do not resubmit. Finish using the result of the first action.")
                return false
            }
            reviewedSubmissions.append(proposal)
        }
        var details: [String: String] = ["Confirmation": decision.title]
        if !live.typed, intent == decision || intent == nil, decision == .send || decision == .publish,
           let question = LiveReviewVoice.question(call.macQuestion) {
            details["Question"] = question
        }
        if !bound.title.isEmpty { details["Window"] = bound.title }
        // Some chats only expose the recipient on the active composer.
        // A generic window title and a button called "Send" don't name it.
        if !types, decision == .send || decision == .publish,
           bound.title.isEmpty || bound.title == app.name,
           let editor = target?.editor, !editor.label.isEmpty, !editor.placeholder {
            details["Editor"] = editor.label
        }
        if let target, !target.label.isEmpty { details["Control"] = target.label }
        if let draft = target?.draft, !LiveMacTyping.plain(draft).isEmpty { details[types ? "Already in the field" : "Draft"] = draft }
        macReview = details
        return true
    }

    private static let needsObservation = AgentWorkError.issue("unconfirmed", "Check the previous reviewed action with whytap_mac_inspect before continuing. No new action was issued. Do not resubmit.")
}

enum LiveReviewVoice {
    /// Display only. A bad or missing question never changes the action or
    /// prevents a local question about the same intent.
    static func question(_ value: String?) -> String? {
        guard let line = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              (2...120).contains(line.count), line.utf8.count <= 480,
              line.last == "?" || line.last == "？" || line.last == "؟",
              line.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return line
    }

    // WHY: .project-docs/decisions/2026-12-29-live-conversational-review.md
    /// Punctuation between an acknowledgement and an explicit decision is
    /// supplied by speech recognition. Never search inside a longer utterance.
    static func choice(_ phrase: String, intent: LiveMacIntent? = nil) -> Bool? {
        var text = phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.last == "." || text.last == "!" { text.removeLast() }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if LiveDirection.isRefusal(words), !words.contains(where: { "?!«»\"“”".contains($0) }) { return false }
        let prefixes = ["да", "давай", "конечно", "yes"]
        var command = words
        if let space = words.firstIndex(of: " ") {
            var first = words[..<space]
            if let end = first.last, ",.!".contains(end) { first = first.dropLast() }
            if prefixes.contains(String(first)) { command = String(words[words.index(after: space)...]) }
        }
        switch command {
        case "подтверждаю", "я подтверждаю", "allow", "confirm", "i confirm": return true
        case "не публикуй", "не удаляй", "не оплачивай", "deny", "нет, не отправляй", "нет, отмена",
             "no, cancel", "no, don't send it": return false
        case "отправляй", "отправь", "отправляй сообщение", "можешь отправлять", "давай отправляй",
             "send it", "go ahead and send it": return intent == .send ? true : nil
        case "публикуй", "опубликуй", "можешь публиковать", "publish it": return intent == .publish ? true : nil
        case "удаляй", "delete it": return intent == .delete ? true : nil
        case "оплачивай", "pay now": return intent == .pay ? true : nil
        default: return nil
        }
    }
}
