import Foundation

/// All four paths are available on this Mac. The choice only determines
/// what the next few screens are, never which features are allowed.
// WHY: docs/decisions/2026-12-29-first-task-onboarding.md
enum OnboardingGoal: String, Codable, CaseIterable, Identifiable {
    case dictate, notes, call, tools
    var id: Self { self }

    var title: String {
        switch self {
        case .dictate: return "Dictate a message"
        case .notes: return "Get notes after a call"
        case .call: return "Get help during a call"
        case .tools: return "Explore everyday tools"
        }
    }

    var icon: String {
        switch self {
        case .dictate: return "mic"
        case .notes: return "doc.text"
        case .call: return "bubble.left.and.bubble.right"
        case .tools: return "square.grid.2x2"
        }
    }
}

enum OnboardingTool: String, Codable, CaseIterable, Identifiable {
    case todo, history, hotkeys
    var id: Self { self }

    var title: String {
        switch self {
        case .todo: return "To Do"
        case .history: return "History"
        case .hotkeys: return "Hotkeys"
        }
    }

    var icon: String {
        switch self {
        case .todo: return "checklist"
        case .history: return "clock.arrow.circlepath"
        case .hotkeys: return "keyboard"
        }
    }

    static func matching(_ query: String) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return allCases.filter { tool in
            let words: String
            switch tool {
            case .todo: words = "to do todo tasks checklist"
            case .history: words = "history clipboard paste copy"
            case .hotkeys: words = "hotkeys keyboard shortcuts"
            }
            return terms.allSatisfy { words.contains($0) }
        }
    }
}

/// Only navigation is resumable. No question, key, dictated text or task title
/// is serialized. A settings change never silently reshuffles the Back path.
struct OnboardingTaskRoute: Codable, Equatable {
    var goal: OnboardingGoal?
    var sampleShown = false
    var chooseOutput = false
    var transcriptOnly = false
    var needsSetup = false
    var needsKeyboard = false
    var subtitles = false
    var tool: OnboardingTool?
    var deferredAt: OnboardingStep?

    func steps(dictation: [OnboardingStep]) -> [OnboardingStep] {
        var path: [OnboardingStep] = [.welcome]
        switch goal {
        case nil: return path
        case .dictate: return path + dictation
        case .notes:
            path.append(.meetingSample)
            if chooseOutput { path.append(.meetingOutput) }
            if needsSetup { path.append(.meetingModels) }
            path.append(.meetingReady)
        case .call:
            path.append(.callSample)
            if needsSetup { path.append(.agentSetup) }
            path.append(.callContext)
            if subtitles { path.append(.callSubtitles) }
            if needsKeyboard { path.append(.keyboard) }
            path.append(.callQuestion)
        case .tools: return path + [.tools, .toolPractice]
        }
        if let deferredAt, let index = path.firstIndex(of: deferredAt) {
            path = Array(path.prefix(through: index))
        }
        return path + [.thanks]
    }
}

/// External actions only run from the corresponding button. In particular
/// neither of the two sample conversations has an audio or agent dependency.
@MainActor
struct OnboardingTaskActions {
    var meetingsEnabled: () -> Bool
    var enableMeetings: () -> Void
    var agentEnabled: () -> Bool
    var enableAgent: () -> String?
    var addTask: (String) throws -> Bool
    var openTool: (OnboardingTool) -> Void
    var openSubtitles: () -> Void

    static func addTask(_ title: String, to store: PlannerStore) throws -> Bool {
        try store.addTasks([title]).first?.isNew == true
    }
}
