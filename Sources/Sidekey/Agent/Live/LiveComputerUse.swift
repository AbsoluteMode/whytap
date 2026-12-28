import Foundation

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// A transition in the existing tool loop. No handoff prompt, new agent,
/// new provider, or second copy of the conversation.
enum LiveComputerUse {
    static let name = "use_computer"
    static var definition: [String: Any] {
        ["name": name, "strict": true,
         "description": "Get the current display to work on a visible Mac task. Call alone if no image is attached. Use only for the user's requested on-screen work. Stays on for follow-ups in the same app.",
         "parameters": ["type":"object", "properties":[String: Any](), "required":[String](), "additionalProperties":false]]
    }

    /// Only short, direct screen commands skip the router model step.
    /// Other phrasings remain the Agent's decision. Never examine a tool
    /// result, selected text, previous message or screen to make this choice.
    static func direct(_ prompt: String) -> Bool {
        let prefix = "User request:\n"
        guard prompt.hasPrefix(prefix) else { return false }
        let user = String(prompt.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard user.rangeOfCharacter(from: .newlines) == nil else { return false }
        let start = #"^(?:(?:please|пожалуйста)[, ]+)?(?:сделай(?:те)? (?:скриншот|снимок экрана)|take (?:a )?screenshot|нажми(?:те)?|кликни(?:те)?|щ[её]лкни(?:те)?|(?:прокрути|пролистай|листай|листани|(?:про)?скролл?(?:ь|и|ьни))(?:те)?|введи(?:те)? в поле|заполни(?:те)? (?:эту )?форму|посмотри на (?:мой )?экран|(?:left[- ]|right[- ])?click|scroll|look at (?:my |the )?screen)\b"#
        if user.range(of: start, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // The user asks the Agent to look at their screen, then goes on.
        // Not a mention of a screen, a quotation or a refusal.
        let looking = [
            #"^[^«»"“”]{0,80}(?<!не )(?<!not )\b(?:"#,
            #"(?:видишь|посмотри(?:те)?|глянь(?:те)?|взгляни(?:те)?)[, ]+(?:(?:у меня|сейчас|пожалуйста|вот|что)[, ]+){0,3}"#,
            #"(?:на )?(?:мо(?:й|[её]м) )?экране?"#,
            #"|(?:see|look at) (?:what(?:'s| is) on )?my screen)\b"#
        ].joined()
        if user.range(of: looking, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Skip the routing call only for a standalone request. Keep questions
        // about scrolling, quotations and corrections with the full Agent.
        let scroll = [
            #"^(?:(?:ага|а|так|ну|теперь|давай)[, ]+){0,2}"#,
            #"(?:(?:ты )?(?:можешь|можете)[, ]+(?:пожалуйста[, ]+)?(?:прокрутить|пролистать)"#,
            #"|(?:пожалуйста[, ]+)?(?:прокрути|пролистай)(?:те)?) (?:вниз|вверх)"#,
            #"(?: до [\p{L}\p{N}_-]+)?(?:,? пожалуйста)?[.!? ]*$"#
        ].joined()
        return user.range(of: scroll, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Asks for a picture only. Nothing suggests that a follow-up needs the screen.
    static func onlyShot(_ prompt: String) -> Bool {
        let start = #"^User request:\n(?:(?:please|пожалуйста)[, ]+)?(?:сделай(?:те)? (?:скриншот|снимок экрана)|take (?:a )?screenshot)\b"#
        return prompt.range(of: start, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A spoken navigation command in the already-frontmost chat app.
    /// An address in another app, a send, a search or an informational
    /// question still goes through the ordinary tool selection.
    static func opensChat(_ prompt: String, in app: AgentMacAccess.App?) -> Bool {
        guard let app, prompt.hasPrefix("User request:\n"), prompt.utf8.count <= 384 else { return false }
        let service: String
        switch app.bundle.lowercased() {
        case "ru.keepcoder.telegram", "org.telegram.desktop": service = #"(?:telegram|телеграм(?:м)?(?:е)?)"#
        case "com.hnc.discord": service = #"(?:discord|дискорд(?:е)?)"#
        default: return false
        }
        let words = String(prompt.dropFirst("User request:\n".count)).trimmingCharacters(in: .whitespaces)
        guard !words.contains(where: \.isNewline),
              !words.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: {
                  ["не","или","если","но","и","потом","затем","отправь","напиши","нет","стоп","кроме","пришли"].contains($0)
              }) else { return false }
        let start = #"^(?:(?:да|а|так|теперь|давай|ну)[, ]+)?(?:открой(?:те)?|(?:ты )?можешь открыть) (?:мне )?"#
        let chat = #"(?:личный )?чат(?: с)?"#
        let name = #"[\p{L}\p{N}@_&\-]+(?: [\p{L}\p{N}@_&\-]+){0,3}"#
        let pattern = start + "(?:в " + service + " " + chat + " " + name + "|" +
            chat + " " + name + " в " + service + "|" + chat + " с ним|" + chat + " с ней)[ .!?]*$"
        return words.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    @MainActor static func needsView(_ call: NativeAgentToolCall) -> Bool {
        if call.name == name { return call.arguments.isEmpty }
        guard let operation = NativeAgentAppControl.operation(of: call) else { return false }
        return operation.name == AgentWorkCommand.macAction.name || operation.name == AgentWorkCommand.macInspect.name
    }
}

extension AgentWorkTurn {
    /// The first frame can arrive asynchronously. Check the job, input,
    /// front application and permissions again before exposing it.
    /// `stays` is false when only a picture was asked for.
    func enterComputer(options: AgentRunOptions, stays: Bool = true) async throws -> String {
        try validate()
        guard let live = liveTurn, live.automatic, live.canOperate, live == options.liveTurn,
              allowActions, options.allowActions, options.onlyTools == nil, options.codexReadOnly == nil,
              let mac = store.ports.mac else { return "Computer Use is off. No action was performed." }
        if live.usingMac {
            live.stayInComputer()
            return "Computer Use is already active. Check the current view."
        }
        if let computerStartFailure { throw NativeAgentError.message(computerStartFailure) }
        func unavailable(_ reason: String) -> String {
            computerStartFailure = reason
            return reason
        }
        guard options.imageSupport != false else { return unavailable(ModelVision.unavailable) }
        guard !live.hasAddition else { return "Follow the new instruction before requesting the display." }
        guard let app = macSubject, app == mac.front(), app.pid != getpid(),
              !AgentMacAccess.sensitive(app.bundle), app.bundle != "com.apple.systempreferences"
        else { return unavailable("The target app changed or is protected. Bring the requested window to the front and try again.") }
        guard mac.available() else { return unavailable("Computer Use needs Accessibility. Check System Settings → Privacy & Security → Accessibility and exit secure input.") }
        do {
            try live.enterComputer(app: app, stays: stays)
            live.computer?.work = self
            followsDisplay = true
            try await live.waitForScreen()
            try validate()
            try live.checkDelivery(route: .init(options))
            guard live.computer?.closed == false else { throw CancellationError() }
            // The user can switch apps while the first frame or a dictation
            // is pending. That is an answer for the model, not a dead turn.
            guard app == mac.front() else {
                return "Computer Use is active, but the user brought another app to the front. Nothing was attempted. Open only an app the user asked for, or ask them to return to it."
            }
            return "Computer Use is active. Use the latest attached image. No click or typing has happened yet."
        } catch is CancellationError { throw CancellationError() }
        catch LiveFailure.accessibility {
            return unavailable("Allow Whytap in System Settings → Privacy & Security → Accessibility.")
        } catch {
            return unavailable("Could not start Computer Use. Check Screen Recording and Accessibility for Whytap in System Settings → Privacy & Security.")
        }
    }
}
