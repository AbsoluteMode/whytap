import SwiftUI

extension SettingsPage {
    /// Reuse the same evidence as Permissions and Models. A permission macOS
    /// cannot check and a step waiting on a prerequisite are not failures.
    func checks(in snapshot: FeatureSetupSnapshot) -> [FeatureCheck] {
        switch self {
        case .feature(.translateSubtitles), .subtitles:
            return FeatureCatalog.checks(for: .translateSubtitles, snapshot: snapshot).compactMap { check in
                let kind = check.requirement.kind
                let matches = self == .subtitles ? kind == .subtitlesKey || kind == .permission(.systemAudio)
                                                : kind == .model(.translation)
                guard matches else { return nil }
                var requirement = check.requirement
                // The two tools were optional within the former shared page.
                // Each is necessary for its own action.
                requirement.optional = false
                return FeatureCheck(requirement: requirement, state: check.state)
            }
        case .outputLanguage:
            guard snapshot.dropMode == .smart else { return [] }
            return SettingsPage.feature(.drop).checks(in: snapshot)
        case .feature(let feature):
            guard FeatureCatalog.isOn(feature, snapshot: snapshot) else { return [] }
            return FeatureCatalog.checks(for: feature, snapshot: snapshot).filter {
                // Fast is inactive in Smart. Its unused model cannot block Smart.
                if feature == .drop, $0.requirement.optional { return false }
                return true
            }
        default: return []
        }
    }

    func problems(in snapshot: FeatureSetupSnapshot) -> [FeatureCheck] {
        checks(in: snapshot).filter {
            guard case .unmet = $0.state else { return false }
            // Screen capture is only used on explicit request. The dedicated
            // permission row remains available in Permissions.
            if $0.requirement.optional, $0.requirement.kind == .permission(.screenRecording) { return false }
            if self == .feature(.display), !snapshot.brightnessKeysUnavailable { return false }
            return true
        }
    }

    /// Keep an unused feature quiet. Surface proven failures and a single
    /// entry point for first-run dictation instead of a count of missing steps.
    func overviewIssue(in snapshot: FeatureSetupSnapshot) -> String? {
        let problems = problems(in: snapshot)
        for check in problems {
            switch check.requirement.kind {
            case .model(let model):
                switch snapshot.modelStatus(model) {
                case .keyProblem: return "Check key"
                case .billingProblem: return "Check billing"
                case .removedByProvider, .notSupported: return "Check model"
                default: break
                }
            case .dropShortcut: return "Check shortcut"
            case .permission(.microphone) where snapshot.microphoneDenied: return "Microphone"
            case .permission where check.action == .restartWhytap: return "Restart"
            default: break
            }
        }
        if self == .feature(.drop), problems.contains(where: \.isBlocking) { return "Set up" }
        if self == .feature(.translateSubtitles), snapshot.outputLanguageSet, snapshot.dropMode == .smart,
           problems.isEmpty, SettingsPage.outputLanguage.problems(in: snapshot).contains(where: \.isBlocking) {
            return "Text only"
        }
        return nil
    }
}
