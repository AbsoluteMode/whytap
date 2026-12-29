import XCTest
@testable import Sidekey

final class OnboardingFlowTests: XCTestCase {
    func testRetiredStepsResumeAtFinishEvenWhenTryDropIsAvailable() {
        let steps = OnboardingJourney.steps(start: .cleanMac, progress: .init(source: .onThisMac, speechExpected: true))
        for saved in ["smartEdit", "toolbox", "search"] {
            XCTAssertEqual(OnboardingLaunch.resumedStep(saved: saved, on: steps), .thanks, saved)
        }
    }

    func testSavedScreenRecordingContinuesWithTheNextAvailableStep() {
        var progress = OnboardingProgress(source: .yourKey)
        let skipped = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "screenRecording", on: skipped), .thanks)
        progress.speechExpected = true
        let ready = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "screenRecording", on: ready), .tryDrop)
    }

    func testLanguageModelSetupOnlyResumesWhenAlreadyStarted() {
        var progress = OnboardingProgress(source: .yourKey, speechExpected: true)
        let fresh = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertFalse(fresh.contains(.llmKey))
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "llmKey", on: fresh), .thanks)

        progress.wantsLanguageModel = true
        let steps = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "llmKey", on: steps), .llmKey)
    }
}
