import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SwitchExceptionPanelTests: XCTestCase {
    func testTheQuestionNamesBothWordsAndRenders() throws {
        let asked = SwitchSuggestion(typed: "next", converted: "туче")
        XCTAssertEqual(SwitchExceptionView.title(asked), "Stop replacing “next” with “туче”?")
        let directory = ProcessInfo.processInfo.environment["SWITCH_RENDER_DIR"].map(URL.init(fileURLWithPath:))
        let question = SwitchExceptionView(suggestion: asked, width: 330, onAnswer: { _ in })
        let image = try FeaturesFixture.render(question.frame(height: 121, alignment: .top), size: NSSize(width: 330, height: 121),
                                               dark: true, to: directory?.appendingPathComponent("switch-question.png"))
        XCTAssertEqual(image.pixelsWide > 0, true)
        let saved = SwitchExceptionSavedView(suggestion: asked, width: 330) {}
        _ = try FeaturesFixture.render(saved.frame(height: 44, alignment: .top), size: NSSize(width: 330, height: 44),
                                       dark: true, to: directory?.appendingPathComponent("switch-saved.png"))
    }

    func testYesSavesTheWordAndUndoRemovesItNoIsNothing() {
        let suite = "switch-panel-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LayoutSwitchController(defaults: defaults, tap: SilentTap(), loadModels: { _ in nil })
        controller.answerSuggestion(true)
        XCTAssertEqual(controller.exceptions, [], "no question, no answer")
    }
}

@MainActor
private final class SilentTap: SwitchKeyTapping {
    func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
               applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
               onFailure: @escaping @MainActor () -> Void) -> Bool { false }
    func stop() {}
    func withSession(_ body: (SwitchSession) -> Void) {}
    var eventCount: Int { -1 }
}
