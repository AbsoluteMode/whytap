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

    func noteInteraction(at point: NSPoint, in window: NSWindow) {
        guard !interacted, let surface, surface.window === window, isVisible(),
              surface.bounds.intersection(surface.visibleRect).contains(surface.convert(point, from: nil)) else { return }
        noteInteraction()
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
                "description": "Use [] by default. Only IDs of Whytap results to dismiss now."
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
