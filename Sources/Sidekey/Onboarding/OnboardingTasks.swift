import Foundation

/// Only explicit setup goes off the four-page tour. The raw names also
/// recognize interrupted setup from the earlier task chooser.
// WHY: docs/decisions/2026-12-29-first-task-onboarding.md
enum OnboardingGoal: String, Codable {
    case dictate, notes, call

    var page: OnboardingStep {
        switch self {
        case .dictate: return .tryDrop
        case .notes: return .meetingSample
        case .call: return .callSample
        }
    }
}

/// Keep setup choices across a system restart. Never store practice text,
/// task titles, keys, sample playback or answers in the bookmark.
struct OnboardingTaskRoute: Codable, Equatable {
    static let pages: [OnboardingStep] = [.tryDrop, .meetingSample, .callSample, .thanks]

    var goal: OnboardingGoal?
    var chooseOutput = false
    var transcriptOnly = false
    var needsSetup = false
    var needsKeyboard = false
    var subtitles = false

    func steps(dictation: [OnboardingStep]) -> [OnboardingStep] {
        guard let goal else { return Self.pages }
        // The first item is always the feature the Back button returns to.
        var path = [goal.page]
        switch goal {
        case .dictate:
            path += dictation.filter { $0 != .tryDrop && $0 != .thanks }
        case .notes:
            if chooseOutput { path.append(.meetingOutput) }
            if needsSetup { path.append(.meetingModels) }
            path.append(.meetingReady)
        case .call:
            if needsSetup { path.append(.agentSetup) }
            path.append(.callContext)
            if subtitles { path.append(.callSubtitles) }
            if needsKeyboard { path.append(.keyboard) }
            path.append(.callQuestion)
        }
        return path
    }
}

/// One example across all four pages. These strings are always local.
/// The speech animation and the two agent responses never submit a request.
enum OnboardingExample {
    static let message = "Can we test the new layout on Friday?"
    static let reply = "Friday works. I’ll invite the team."
    static let decision = "Test the new layout on Friday."

    enum Question: String, CaseIterable, Identifiable {
        case next = "What should I ask?"
        case recap = "What did I miss?"

        var id: Self { self }
        var answer: String {
            switch self {
            case .next: return "“What time on Friday, and which version should I bring?”"
            case .recap: return "The team will test the new layout on Friday. Maya will send the invites."
            }
        }
    }
}

/// The app binds these to the same destinations used by Edge. No feature
/// activation, microphone, clipboard or agent operation is needed to page through.
@MainActor
struct OnboardingTaskActions {
    var meetingsEnabled: () -> Bool
    var enableMeetings: () -> Void
    var agentEnabled: () -> Bool
    var enableAgent: () -> String?
    var addTask: (String) throws -> Bool
    var openToDo: () -> Void
    var openSubtitles: () -> Void
    var openAgent: () -> Bool = { false }

    static func addTask(_ title: String, to store: PlannerStore) throws -> Bool {
        try store.addTasks([title]).first?.isNew == true
    }
}
