import Foundation

/// A step in the native first launch. One
/// decision or one action per step; a step whose action succeeds moves on by
/// itself, and only the informational steps have a Next button.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
enum OnboardingStep: String, CaseIterable, Equatable, Codable {
    case welcome
    case meetingSample, meetingOutput, meetingModels, meetingReady
    case callSample, agentSetup, callContext, callSubtitles, callQuestion
    case tools, toolPractice
    /// The language the user speaks, or automatic detection.
    case language
    /// On this Mac or your own key: two cards.
    case source
    /// Your key: the speech provider's key. Its pick sets the shared Speech row.
    case speechKey
    /// Accessibility ("Keyboard control"): the Drop shortcut, the Agent key and paste.
    case keyboard
    /// Microphone: Drop, Agent voice and Meetings.
    case microphone
    /// Input Monitoring: only when the Drop shortcut's event tap could not be
    /// created with Accessibility granted (the lazy fallback).
    case inputMonitoring
    /// Optional Screen Recording for Shot and the Agent's screen capture.
    case screenRecording
    /// Hold the Drop shortcut and dictate into a real field.
    case tryDrop
    /// Only for a language model setup already started in an earlier build.
    case llmKey
    /// Legacy saved step, no longer on the way.
    case search
    /// Edge location, Finish and the website.
    case thanks

    var isTaskStage: Bool {
        switch self {
        case .welcome, .meetingSample, .meetingOutput, .meetingModels, .meetingReady,
             .callSample, .agentSetup, .callContext, .callSubtitles, .callQuestion, .tools, .toolPractice: return true
        default: return false
        }
    }

    /// A step the user can pass without doing it. Required steps still have
    /// "Set up later" in the window; this marks the ones that are a real choice.
    var isOptional: Bool {
        switch self {
        case .llmKey, .search, .screenRecording, .tryDrop: return true
        default: return false
        }
    }

    /// The four acts of the progress bar: wider gaps separate them.
    var act: OnboardingAct {
        switch self {
        case .welcome, .meetingSample, .callSample, .tools: return .engine
        case .meetingOutput, .meetingModels, .agentSetup, .callContext, .callSubtitles: return .access
        case .meetingReady, .callQuestion, .toolPractice: return .tryDrop
        case .source, .speechKey, .search, .language: return .engine
        case .keyboard, .microphone, .inputMonitoring, .screenRecording: return .access
        case .tryDrop: return .tryDrop
        case .llmKey, .thanks: return .island
        }
    }

    /// The step's name in the footer ("Next: Language") and for VoiceOver.
    var shortTitle: String {
        switch self {
        case .welcome: return "Choose a task"
        case .meetingSample: return "Sample meeting"
        case .meetingOutput: return "Meeting output"
        case .meetingModels: return "Meeting models"
        case .meetingReady: return "Take notes"
        case .callSample: return "Sample question"
        case .agentSetup: return "Ask Whytap"
        case .callContext: return "Call context"
        case .callSubtitles: return "Live subtitles"
        case .callQuestion: return "Ask on a call"
        case .tools: return "Find a tool"
        case .toolPractice: return "Try a tool"
        case .source: return "Speech"
        case .speechKey: return "Speech key"
        case .llmKey: return "Language model"
        case .search: return "Web search"
        case .language: return "Language"
        case .keyboard: return "Keyboard"
        case .microphone: return "Microphone"
        case .inputMonitoring: return "Keyboard access"
        case .screenRecording: return "Screen"
        case .tryDrop: return "Try Drop"
        case .thanks: return "Finish"
        }
    }

    /// How long a success stays on screen before the next step (the dwell),
    /// or `nil` for steps that wait for Continue or Finish.
    var dwell: TimeInterval? {
        switch self {
        case .welcome, .meetingSample, .meetingOutput, .meetingModels, .meetingReady,
             .callSample, .agentSetup, .callContext, .callSubtitles, .callQuestion, .tools, .toolPractice: return nil
        case .source, .language: return 0.62
        // The padlock plays to the end first: the key turns, the shackle opens
        // and settles (the design pass moves on after 1.15 s).
        case .speechKey, .llmKey: return 1.15
        case .search: return 0.78
        // The access figure plays its click first (the design pass moves on
        // after 1.05 s).
        case .keyboard, .microphone, .inputMonitoring, .screenRecording: return 1.05
        case .tryDrop: return nil
        // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
        case .thanks: return nil
        }
    }

    /// A step without an action of its own: it moves on only by Continue (or
    /// Return), never after a pause or a success.
    var isInformational: Bool {
        switch self {
        case .thanks: return true
        default: return false
        }
    }
}

/// Where speech runs, chosen on the first step.
enum OnboardingSpeechSource: Equatable {
    case onThisMac
    case yourKey
}

/// What was already true when the window opened. A step done before the
/// onboarding is never shown, so a person who returns after a quit sees only
/// what is left.
struct OnboardingStart: Equatable {
    /// Every shared Speech feature already has a working route.
    var speechReady = false
    /// The shared LLM already has a working route.
    var llmReady = false
    /// The input language is set (not Auto).
    var languageChosen = false
    var keyboardGranted = false
    var microphoneGranted = false
    /// This Mac can run speech locally (Apple Silicon).
    var onDeviceSupported = true

    static let cleanMac = OnboardingStart()
}

/// What the person did or what macOS reported during this onboarding. Only
/// the facts that change which steps are on the way.
struct OnboardingProgress: Equatable {
    var source: OnboardingSpeechSource?
    /// Preserve an unfinished key setup from older versions only.
    var wantsLanguageModel = false
    /// The Drop shortcut reports that it needs Input Monitoring.
    var needsInputMonitoring = false
    /// Speech is on the way: a working route, or the local model downloading.
    var speechExpected = false
    /// A Drop press found Keyboard control or the microphone missing after
    /// their steps were left out: they come back.
    var permissionsMissing = false
}

enum OnboardingJourney {
    /// The steps on the way, in order. Steps done before the window opened
    /// are left out; steps the choices made unnecessary are left out too, so
    /// the progress bar counts only what this person will see.
    static func steps(start: OnboardingStart, progress: OnboardingProgress) -> [OnboardingStep] {
        OnboardingStep.allCases.filter { isOnTheWay($0, start: start, progress: progress) }
    }

    static func isOnTheWay(_ step: OnboardingStep, start: OnboardingStart, progress: OnboardingProgress) -> Bool {
        switch step {
        case .welcome, .meetingSample, .meetingOutput, .meetingModels, .meetingReady,
             .callSample, .agentSetup, .callContext, .callSubtitles, .callQuestion, .tools, .toolPractice: return false
        case .source:
            // Without local speech there is nothing to choose: your key it is.
            return !start.speechReady && start.onDeviceSupported
        case .speechKey:
            guard !start.speechReady else { return false }
            return !start.onDeviceSupported || progress.source == .yourKey
        case .llmKey:
            return progress.wantsLanguageModel && !start.llmReady
        case .search, .screenRecording:
            return false
        case .language:
            return !start.languageChosen
        case .keyboard:
            return !start.keyboardGranted || progress.permissionsMissing
        case .microphone:
            return !start.microphoneGranted || progress.permissionsMissing
        case .inputMonitoring:
            return progress.needsInputMonitoring
        case .tryDrop:
            return start.speechReady || progress.speechExpected
        case .thanks:
            return true
        }
    }

    static func next(after step: OnboardingStep, in steps: [OnboardingStep]) -> OnboardingStep? {
        guard let index = steps.firstIndex(of: step) else {
            // The step left the way (a choice removed it): continue from its place.
            return steps.first { order($0) > order(step) }
        }
        return steps.indices.contains(index + 1) ? steps[index + 1] : nil
    }

    static func previous(before step: OnboardingStep, in steps: [OnboardingStep]) -> OnboardingStep? {
        guard let index = steps.firstIndex(of: step) else {
            return steps.last { order($0) < order(step) }
        }
        return index > 0 ? steps[index - 1] : nil
    }

    /// The share of the way done when `step` is shown: the first step shows
    /// an empty bar, the last one a full bar.
    static func fraction(at step: OnboardingStep, in steps: [OnboardingStep]) -> Double {
        guard steps.count > 1, let index = steps.firstIndex(of: step) else { return steps.isEmpty ? 0 : 1 }
        return Double(index) / Double(steps.count - 1)
    }

    private static func order(_ step: OnboardingStep) -> Int {
        OnboardingStep.allCases.firstIndex(of: step) ?? 0
    }
}

enum OnboardingAct: String, CaseIterable {
    case engine = "ENGINE"
    case access = "ACCESS"
    case tryDrop = "TRY DROP"
    case island = "ISLAND"
}

/// One segment of the progress bar. A step left out because it was already
/// done counts as completed; one a choice made unnecessary, or one skipped, is
/// a hollow "bypassed" segment, never a false "done".
enum OnboardingSegmentState: Equatable {
    case upcoming
    case current
    case completed
    case bypassed
    /// A passed step reached again by Back: it stays green and is only
    /// highlighted as the one shown, never reset to "in progress".
    case revisited
}

struct OnboardingSegment: Equatable, Identifiable {
    let step: OnboardingStep
    let state: OnboardingSegmentState
    var id: OnboardingStep { step }
}

extension OnboardingJourney {
    /// Every step as a segment, in order; Input Monitoring only when it is on
    /// the way. `done` lists the steps whose action succeeded in this window.
    static func segments(start: OnboardingStart, progress: OnboardingProgress, current: OnboardingStep,
                         done: Set<OnboardingStep>, currentPassed: Bool = false) -> [OnboardingSegment] {
        let order = OnboardingStep.allCases.filter { !$0.isTaskStage }
        let currentIndex = order.firstIndex(of: current) ?? 0
        return order.enumerated().compactMap { index, step in
            let onTheWay = isOnTheWay(step, start: start, progress: progress)
            // Steps that show only in one case have no segment otherwise.
            if [.inputMonitoring, .search, .screenRecording, .speechKey, .llmKey].contains(step), !onTheWay { return nil }
            let state: OnboardingSegmentState
            if step == current {
                // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
                state = currentPassed ? .revisited : .current
            } else if done.contains(step) || (!onTheWay && doneAtStart(step, start)) {
                state = .completed
            } else if step == .tryDrop, [.language, .source, .speechKey].contains(current) {
                state = .upcoming
            } else if !onTheWay {
                state = .bypassed
            } else if index < currentIndex {
                state = step.isInformational ? .completed : .bypassed
            } else {
                state = .upcoming
            }
            return OnboardingSegment(step: step, state: state)
        }
    }

    private static func doneAtStart(_ step: OnboardingStep, _ start: OnboardingStart) -> Bool {
        switch step {
        case .welcome, .meetingSample, .meetingOutput, .meetingModels, .meetingReady,
             .callSample, .agentSetup, .callContext, .callSubtitles, .callQuestion, .tools, .toolPractice: return false
        case .source, .speechKey: return start.speechReady
        case .llmKey: return start.llmReady
        case .language: return start.languageChosen
        case .keyboard: return start.keyboardGranted
        case .microphone: return start.microphoneGranted
        case .screenRecording, .search: return false
        case .inputMonitoring, .tryDrop, .thanks: return false
        }
    }
}

/// Which way a step change went: the next step slides in from the right,
/// Back from the left.
enum OnboardingNavDirection: Int, Equatable {
    case forward = 1
    case backward = -1
}
