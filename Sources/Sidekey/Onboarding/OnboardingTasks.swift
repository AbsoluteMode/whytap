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

/// The examples share a conversation. They never read the microphone,
/// meeting history or subtitles, and submit no request to a provider.
enum OnboardingExample {
    static let message = "Can we move the launch to Friday?"
    static let reply = "Yes. I’ll send the new date to the team today."
    static let question = "We need until Friday for testing. How do I say it?"
    static let answer = "“We’re moving the launch to Friday so we can finish testing.”"
}

/// Only explicit configuration and saving a task can affect the real app.
/// No feature launcher belongs in this interface.
@MainActor
struct OnboardingTaskActions {
    var meetingsEnabled: () -> Bool
    var enableMeetings: () -> Void
    var agentEnabled: () -> Bool
    var enableAgent: () -> String?
    var addTask: (String) throws -> Bool

    static func addTask(_ title: String, to store: PlannerStore) throws -> Bool {
        try store.addTasks([title]).first?.isNew == true
    }
}
