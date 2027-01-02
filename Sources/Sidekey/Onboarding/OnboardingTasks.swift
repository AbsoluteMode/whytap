import Foundation

/// Only explicit setup leaves the selected tour. The raw names also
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

/// Preserve the pages the person visited for Back, including after a restart.
struct OnboardingOpening: Codable, Equatable {
    enum Choice: String, Codable { case fast, offer, connect, later, connected }
    var language: Bool
    var permissions: Bool
    var speech: Bool
    var localSupported: Bool
    var usingKey = false
    var choice: Choice?

    var steps: [OnboardingStep] {
        var result: [OnboardingStep] = []
        if language { result.append(.language) }
        if permissions { result.append(.permissions) }
        if speech {
            if localSupported { result.append(.source) }
            if !localSupported || usingKey { result.append(.speechKey) }
        }
        result.append(.usage)
        if choice == .offer || choice == .connect || choice == .later { result.append(.modelOffer) }
        if choice == .connect { result.append(.llmKey) }
        result.append(.tryDrop)
        if choice != .fast { result += [.meetingSample, .callSample] }
        result.append(.thanks)
        return result
    }
}

/// Keep setup choices across a system restart. Never store practice text,
/// task titles, keys, sample playback or answers in the bookmark.
struct OnboardingTaskRoute: Codable, Equatable {
    static let pages: [OnboardingStep] = [.tryDrop, .meetingSample, .callSample, .thanks]

    var goal: OnboardingGoal?
    var needsSetup = false
    var needsKeyboard = false
    var subtitles = false
    var opening: OnboardingOpening?

    func steps(dictation: [OnboardingStep]) -> [OnboardingStep] {
        guard let goal else { return opening?.steps ?? Self.pages }
        // The first item is always the feature the Back button returns to.
        var path = [goal.page]
        switch goal {
        case .dictate:
            if dictation.contains(.language) { path.append(.language) }
            if dictation.contains(where: { [.keyboard, .microphone, .inputMonitoring].contains($0) }) {
                path.append(.permissions)
            }
            path += dictation.filter { [.source, .speechKey, .llmKey].contains($0) }
        case .notes:
            if needsSetup { path.append(.meetingModels) }
            path.append(.meetingReady)
        case .call:
            if needsSetup { path.append(.agentSetup) }
            path.append(.callContext)
            if subtitles { path.append(.callSubtitles) }
            if needsKeyboard { path.append(.permissions) }
            path.append(.callQuestion)
        }
        return path
    }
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
