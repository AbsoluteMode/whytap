import AppKit

// WHY: .project-docs/decisions/2026-12-26-agent-live.md
/// The app owns the result and its lifetime. A provider only gets references
/// to the cards for this conversation, never an arbitrary window identifier.
@MainActor
final class LiveAnswerCard: Identifiable {
    let id = "card-" + UUID().uuidString.prefix(8).lowercased()
    let session: String
    let turn: String
    let shot: String?
    let content: AskResponseStore
    let selection = UsefulLinksSelectionState()
    /// Local shortcuts have no matching assistant reply in the provider history.
    var turnsAgo: Int?
    weak var surface: NSView?
    var isVisible: () -> Bool = { false }
    private(set) var interacted = false

    init(session: String, turn: String, shot: String?, content: AskResponseStore, local: Bool) {
        self.session = session
        self.turn = turn
        self.shot = shot
        self.content = content
        turnsAgo = local ? nil : 0
    }

    func noteInteraction() { interacted = true }

    /// Something the user can still work with beside the next answer: a Shot,
    /// a draft, links or a card they opened. Plain text gives way.
    // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
    var staysBesideNext: Bool { shot != nil || !content.blocks.isEmpty || interacted }

    /// A corrected answer replaces the unresolved one only when it arrives.
    /// Do not infer dismissal from elapsed time, activity or word overlap alone.
    func superseded(by next: LiveAnswerCard) -> Bool {
        guard session == next.session, turnsAgo == 0, next.turnsAgo == 0,
              shot == nil, next.shot == nil,
              content.blocks.isEmpty, next.content.blocks.isEmpty,
              content.taskSteps.isEmpty, next.content.taskSteps.isEmpty,
              !content.streamingText.isEmpty, !next.content.streamingText.isEmpty,
              let old = content.chatTitle, let new = next.content.chatTitle else { return false }
        let request = AgentLiveSession.normalized(new)
        let previous = AgentLiveSession.normalized(old)
        let words = Set(previous.split(separator: " ").filter { $0.count > 2 })
        guard words.count >= 3 else { return false }
        if request == previous { return true }
        let markers = ["я же у тебя спрашиваю", "я же спрашиваю", "я же спросил", "я же спросила",
                       "я спрашивал", "я спрашивала", "я просил проверить", "i asked you", "i was asking"]
        let keep = ["сравни", "оставь", "сохрани", "не закрывай", "покажи оба", "compare", "keep both", "don't close"]
        guard markers.contains(where: request.contains), !keep.contains(where: request.contains) else { return false }
        // Spoken restatements may reorder the subject and verb. Require
        // every significant word of the earlier request in the correction.
        return words.isSubset(of: Set(request.split(separator: " ")))
    }

    func noteInteraction(at point: NSPoint, in window: NSWindow) {
        guard !interacted, let surface, surface.window === window, isVisible(),
              surface.bounds.intersection(surface.visibleRect).contains(surface.convert(point, from: nil)) else { return }
        noteInteraction()
    }
}

/// Only complete commands naming a Whytap reply/card. "Close the window",
/// "close the first tab" and text being dictated into another app stay out.
enum LiveCardDismissal {
    case first, second, last, all

    init?(_ phrase: String) {
        let words = AgentLiveSession.normalized(phrase).split(separator: " ")
        guard let verb = words.first,
              ["закрой", "убери", "скрой", "close", "hide", "dismiss"].contains(verb) else { return nil }
        var target = words.dropFirst()
        if target.first == "the" { target = target.dropFirst() }
        switch target.joined(separator: " ") {
        case "первый ответ", "верхний ответ", "первую карточку", "верхнюю карточку",
             "first answer", "first card", "top answer", "top card": self = .first
        case "второй ответ", "вторую карточку", "second answer", "second card": self = .second
        case "ответ", "карточку", "нижний ответ", "нижнюю карточку", "последний ответ", "последнюю карточку",
             "answer", "card", "last answer", "last card", "bottom answer", "bottom card": self = .last
        case "оба ответа", "обе карточки", "все ответы", "все карточки", "ответы", "карточки",
             "both answers", "both cards", "all answers", "all cards": self = .all
        default: return nil
        }
    }

    func ids(in captured: [String]) -> Set<String> {
        switch self {
        case .first: return Set(captured.prefix(1))
        case .second: return Set(captured.dropFirst().prefix(1))
        case .last: return Set(captured.suffix(1))
        case .all: return Set(captured)
        }
    }
}

/// Sample the presentation once per request. Use a fixed schema even when
/// no cards exist, so a new answer doesn't change the cached tool catalog.
struct LiveCardContext {
    private(set) var references = ""
    private var offered = Set<String>()

    @MainActor
    init(_ cards: [LiveAnswerCard], session: String) {
        let matching = cards.filter { $0.session == session }
        guard !matching.isEmpty else { return }
        references = "\nWhytap result cards in screen order (top first):"
        for card in matching {
            let visible = card.isVisible()
            let kind = card.shot != nil ? "shot" : card.content.blocks.isEmpty ? "text" : "result"
            let origin = card.turnsAgo.map { "replies_since=\($0)" } ?? "local_only"
            references += "\n\(card.id) kind=\(kind) \(origin)"
                + " visible=\(visible) interacted=\(card.interacted)"
            if visible || card.interacted { offered.insert(card.id) }
        }
    }

    private static func terminal(_ name: String) -> Bool {
        name == LiveSilence.name || name == NativeAgentFinalAnswer.toolName || name == LiveMacCommand.textUser.rawValue
    }

    static func configure(_ tools: inout [[String: Any]]) {
        for i in tools.indices {
            guard let name = tools[i]["name"] as? String, terminal(name),
                  var schema = tools[i]["parameters"] as? [String: Any],
                  var properties = schema["properties"] as? [String: Any],
                  var required = schema["required"] as? [String] else { continue }
            properties["close_cards"] = [
                "type": "array", "items": ["type": "string"],
                "description": "Dismiss the ID of a visible Shot, draft or links card that this answer corrects or replaces. Plain text answers are replaced by the app. Otherwise []."
            ]
            required.append("close_cards")
            schema["properties"] = properties
            schema["required"] = required
            tools[i]["parameters"] = schema
        }
    }

    /// Remove UI-only metadata before applying the ordinary, strict terminal
    /// validators. A malformed list cannot hide a card or void a real answer.
    func extract(from calls: inout [NativeAgentToolCall]) -> Set<String> {
        var close = Set<String>()
        for i in calls.indices where Self.terminal(calls[i].name) {
            let call = calls[i]
            var args = call.arguments
            guard let raw = args.removeValue(forKey: "close_cards") else { continue }
            calls[i] = .init(id: call.id, name: call.name, arguments: args)
            guard calls.count == 1, let ids = raw as? [String], (1...2).contains(ids.count),
                  ids.count == Set(ids).count, offered.isSuperset(of: ids) else { continue }
            close = Set(ids)
        }
        return close
    }
}
