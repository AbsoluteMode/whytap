import SwiftUI

/// Only match the five known topics in the 3.0.0 catalog. Older entries,
/// links, clips and unrecognized release notes use the original list.
enum WhatsNewStory: String, CaseIterable {
    case edge, agent, edit, tasks, history

    var title: String {
        switch self {
        case .edge: "Tools at the edge\nof your screen"
        case .agent: "A model for\nyour Agent"
        case .edit: "Change a draft\nwith your voice"
        case .tasks: "Keep an eye\non your tasks"
        case .history: "Paste more than\none entry"
        }
    }
    var steps: [String] {
        switch self {
        case .edge:
            [
                "Hover over the light on the edge of your screen.",
                "Your shortcuts appear beside the light.",
                "Search for a tool by name.",
                "Or choose a shortcut, like Drop.",
            ]
        case .agent:
            [
                "Open Settings → Features → Agent.",
                "Choose a model from a provider you’ve already set up.",
                "Whytap uses your choice for Agent replies.",
            ]
        case .edit:
            [
                "Open Features → Drop with an Edit model already set up.",
                "Turn on Edit.",
                "Dictate a message. Repeat Drop in the same field within 10 seconds.",
                "“Make it a question and say I’ll bring the samples.”",
                "“Move it to Thursday — sorry, Friday. Keep it at three.”",
                "Whytap checks the final edit when you finish speaking.",
            ]
        case .tasks:
            [
                "Filter the list by status.",
                "See just the tasks ready for review.",
                "Clear the filter, then collapse the list.",
                "One needs you, two are ready for review and one is in progress.",
            ]
        case .history:
            [
                "Open History and choose an entry.",
                "⌘Enter marks the first entry.",
                "↓ moves to the next entry.",
                "⌘Enter adds it to the selection.",
                "Enter pastes both entries into Notes.",
                "Both entries appear in the order you marked them.",
            ]
        }
    }

    private static let bySymbol: [String: Self] = [
        "magnifyingglass": .edge, "sparkles": .agent, "pencil": .edit,
        "checklist": .tasks, "clock": .history,
    ]

    static func match(_ release: WhatsNewRelease) -> [Self]? {
        guard release.version == "3.0.0", release.items.count == allCases.count else { return nil }
        let topics = release.items.compactMap { item -> Self? in
            guard item.video == nil, item.link == nil, let symbol = item.symbol,
                let story = bySymbol[symbol], item.title.lowercased().contains(story.rawValue)
            else { return nil }
            return story
        }
        return Set(topics).count == allCases.count ? topics : nil
    }
}

@MainActor
final class WhatsNewPlayback: ObservableObject {
    static let width: CGFloat = 880
    let stories: [WhatsNewStory]
    let height: CGFloat

    @Published private(set) var selection = 0
    @Published private(set) var step = 0
    @Published private(set) var paused = false

    init?(release: WhatsNewRelease, available: CGSize) {
        guard available.width >= Self.width + 20, available.height >= 560,
            let stories = WhatsNewStory.match(release)
        else { return nil }
        self.stories = stories
        self.height = min(608, available.height - 20)
    }

    var story: WhatsNewStory { stories[selection] }
    var caption: String { story.steps[step] }
    var ended: Bool { step == story.steps.count - 1 }

    func select(_ index: Int) {
        guard stories.indices.contains(index) else { return }
        step = 0
        selection = index
        paused = false
    }

    func seek(_ position: Int) {
        guard story.steps.indices.contains(position) else { return }
        paused = true
        step = position
    }

    func toggle(reduced: Bool) {
        if ended { select(selection) } else if reduced { seek(step + 1) } else { paused.toggle() }
    }

    func advance() {
        guard !paused, !ended else { return }
        step += 1
    }

    func browse(key: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        switch key {
        case 123, 126: select(selection - 1)
        case 124, 125: select(selection + 1)
        default: return false
        }
        return true
    }
}
