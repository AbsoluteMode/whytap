import Foundation

/// The pages of the first-launch onboarding, in their only order.
// WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
enum OnboardingPage: String, CaseIterable, Equatable {
    /// Where speech is recognized: On this Mac, or the user's own key.
    case speech
    /// Microphone and Keyboard control, until the Drop shortcut is installed.
    case permissions
    /// Hold the Drop shortcut and dictate into a real field.
    case tryDrop
    /// Shortcuts for any tool and the tools hovering the island shows.
    case customize
    /// Google, Meetings, Agent and the coding-agent plugin, then Done.
    case features
}

/// What decides which pages a person sees. Read when the window opens; a
/// page that is already done is never shown.
struct OnboardingConditions: Equatable {
    /// The speech route of the current Drop mode resolves right now.
    var dropSpeechReady: Bool
    /// Microphone and Keyboard control are granted and the Drop shortcut is
    /// installed (`PermissionsSettingsViewModel.allRequiredGranted`).
    var permissionsReady: Bool
}

enum OnboardingFlow {
    static func pages(for conditions: OnboardingConditions) -> [OnboardingPage] {
        var pages: [OnboardingPage] = []
        if !conditions.dropSpeechReady { pages.append(.speech) }
        if !conditions.permissionsReady { pages.append(.permissions) }
        pages.append(contentsOf: [.tryDrop, .customize, .features])
        return pages
    }

    /// The page after `page`, or `nil` after the last one. Without any speech
    /// on the way (the user chose Set up later and nothing downloads) the try
    /// page has nothing to dictate with, so it is passed over.
    static func next(after page: OnboardingPage, in pages: [OnboardingPage], speechExpected: Bool) -> OnboardingPage? {
        guard let index = pages.firstIndex(of: page) else { return nil }
        return pages[(index + 1)...].first { $0 != .tryDrop || speechExpected }
    }

    /// The page Back returns to, or `nil` on the first page. It walks the same
    /// list as `next`, so a hidden page is never reached and the try page is
    /// passed over by the same rule.
    // WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
    static func previous(before page: OnboardingPage, in pages: [OnboardingPage], speechExpected: Bool) -> OnboardingPage? {
        guard let index = pages.firstIndex(of: page) else { return nil }
        return pages[..<index].last { $0 != .tryDrop || speechExpected }
    }

    /// Pages with a permissions page added before the try page, for a Drop
    /// press that found a permission missing after that page was hidden.
    static func addingPermissions(to pages: [OnboardingPage]) -> [OnboardingPage] {
        guard !pages.contains(.permissions) else { return pages }
        var result = pages
        let index = result.firstIndex(of: .tryDrop) ?? result.endIndex
        result.insert(.permissions, at: index)
        return result
    }
}

/// Whether the onboarding opens at launch. It replaces the former one-time
/// Settings -> Permissions presentation on a new Mac.
///
/// Both markers are installation state of this Mac: they are not in
/// `ConfigBackupRegistry.entries`, so backups and settings sync never carry
/// them to another Mac.
// WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
enum OnboardingLaunch {
    /// Set by every launch since 2026-10-26 (the former first-launch
    /// Permissions screen). A Mac that has it has run Whytap before: an
    /// update never shows the onboarding.
    static let presentedKey = "sidekey.permissions.firstLaunchPresented.v1"
    /// Set while an onboarding was shown and not yet finished (Done or the
    /// window closed). A quit in between brings it back on the next launch.
    static let pendingKey = "sidekey.onboarding.pending.v1"
    /// The former onboarding's completion marker (removed 2026-10-17). Its
    /// users ran Whytap before the first-launch marker existed.
    static let legacyCompletedKey = "sidekey.b2b.onboarding.hasCompleted"
    /// The step on screen, so a relaunch (System Settings' Quit & Reopen
    /// after a privacy switch) continues there.
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    static let stepKey = "sidekey.onboarding.step.v1"
    static let taskKey = "sidekey.onboarding.task.v1"

    // The retired meeting output chooser now leads straight to the model pickers.
    private static func bookmarkedStep(_ raw: String) -> OnboardingStep? {
        raw == "meetingOutput" ? .meetingModels : OnboardingStep(rawValue: raw)
    }

    static func tourBookmark(_ raw: String?) -> String? {
        guard let raw else { return nil }
        if ["keyboard", "microphone", "inputMonitoring"].contains(raw) { return OnboardingStep.permissions.rawValue }
        return bookmarkedStep(raw)?.rawValue ?? raw
    }

    static func taskRoute(in defaults: UserDefaults?, savedStep: String?) -> OnboardingTaskRoute {
        guard let raw = tourBookmark(savedStep), let step = bookmarkedStep(raw), step != .search else {
            return OnboardingTaskRoute()
        }
        if let data = defaults?.data(forKey: taskKey),
           let route = try? JSONDecoder().decode(OnboardingTaskRoute.self, from: data),
           (route.opening != nil || route.goal != nil),
           route.steps(dictation: OnboardingStep.allCases.filter { !$0.isTaskStage }).contains(step),
           route.goal?.page != step {
            return route
        }
        // A bookmark from before task selection is an interrupted Drop setup.
        if OnboardingTaskRoute.pages.contains(step) { return OnboardingTaskRoute() }
        if step == .meetingModels { return OnboardingTaskRoute(goal: .notes, needsSetup: true) }
        return OnboardingTaskRoute(goal: !step.isTaskStage || step == .permissions ? .dictate : nil)
    }

    /// Read without consuming the first launch or interrupting a pending journey.
    static func hasRunBefore(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: presentedKey) || defaults.bool(forKey: legacyCompletedKey)
            || defaults.bool(forKey: pendingKey)
    }

    /// `true` when the onboarding should open now. Marks the Mac as launched.
    static func consume(in defaults: UserDefaults) -> Bool {
        if defaults.bool(forKey: pendingKey) { return true }
        let ranBefore = hasRunBefore(in: defaults)
        if !ranBefore { EdgeFanPreferences.prepareForFirstLaunch(in: defaults) }
        defaults.set(true, forKey: presentedKey)
        guard !ranBefore else { return false }
        defaults.set(true, forKey: pendingKey)
        return true
    }

    static func finish(in defaults: UserDefaults) {
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: stepKey)
        defaults.removeObject(forKey: taskKey)
    }

    /// Where a resumed onboarding opens: the saved step while it is still on
    /// the way, else the next one on the way after it, else the first.
    static func resumedStep(saved raw: String?, on steps: [OnboardingStep]) -> OnboardingStep {
        let first = steps.first ?? .thanks
        // Retired post-dictation pages lead straight to the Edge location.
        if ["toolbox", "search", "smartEdit", "tools", "toolPractice"].contains(raw ?? "") {
            return steps.contains(.thanks) ? .thanks : first
        }
        guard let raw, let saved = bookmarkedStep(raw) else { return first }
        if steps.contains(saved) { return saved }
        return OnboardingJourney.next(after: saved, in: steps) ?? first
    }
}
