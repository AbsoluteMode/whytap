import XCTest
@testable import Sidekey

final class OnboardingFlowTests: XCTestCase {
    func testSavedToolsAndSearchOpenSmartEditEvenWhenTryDropIsAvailable() {
        let steps = OnboardingJourney.steps(start: .cleanMac, progress: .init(source: .onThisMac, speechExpected: true))
        for saved in ["toolbox", "search"] {
            XCTAssertEqual(OnboardingLaunch.resumedStep(saved: saved, on: steps), .smartEdit, saved)
        }
    }

    func testSavedScreenRecordingContinuesWithTheNextAvailableStep() {
        var progress = OnboardingProgress(source: .yourKey)
        let skipped = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "screenRecording", on: skipped), .smartEdit)
        progress.speechExpected = true
        let ready = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "screenRecording", on: ready), .tryDrop)
    }

    func testSavedSmartEditAndLanguageModelKeyResumeOnTheirOwnSteps() {
        var progress = OnboardingProgress(source: .yourKey, speechExpected: true)
        progress.wantsLanguageModel = true
        let steps = OnboardingJourney.steps(start: .cleanMac, progress: progress)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "smartEdit", on: steps), .smartEdit)
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "llmKey", on: steps), .llmKey)
    }
}
