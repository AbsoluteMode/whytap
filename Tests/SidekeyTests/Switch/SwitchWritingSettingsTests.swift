import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SwitchWritingSettingsTests: XCTestCase {
    /// Keep the session to inspect preference updates without installing
    /// any system filter or changing the Mac's input source.
    private final class Tap: SwitchKeyTapping {
        var session: SwitchSession?
        var eventCount: Int { 0 }
        func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
                   applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
                   onFailure: @escaping @MainActor () -> Void) -> Bool {
            self.session = session
            return true
        }
        func stop() { session = nil }
        func withSession(_ body: (SwitchSession) -> Void) {
            if let session { body(session) }
        }
    }

    func testPreferencesSurviveRestartWithoutTurningOnSwitch() throws {
        let suite = "SwitchWriting-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LayoutSwitchController(defaults: defaults, tap: Tap())
        XCTAssertFalse(controller.isEnabled)
        XCTAssertTrue(controller.fixesTypos)
        XCTAssertTrue(controller.fixesPunctuation)
        controller.setFixesTypos(false)
        let reopened = LayoutSwitchController(defaults: defaults, tap: Tap())
        XCTAssertFalse(reopened.fixesTypos)
        XCTAssertTrue(reopened.fixesPunctuation)
        reopened.setFixesPunctuation(false)
        XCTAssertFalse(LayoutSwitchController(defaults: defaults, tap: Tap()).fixesPunctuation)
        XCTAssertFalse(defaults.bool(forKey: LayoutSwitchController.defaultsKey))
        let backup = try ConfigBackupRegistry.capture(defaults)
        for key in [LayoutSwitchController.typosKey, LayoutSwitchController.punctuationKey] {
            XCTAssertEqual(backup[key], .bool(false))
            XCTAssertFalse(SettingsSyncItem.syncsPreference(key))
        }
    }

    func testPhysicalKeysFromTheMacApplyBothCorrections() throws {
        guard let pair = SwitchSystemLayouts.pair(language: "ru"), pair[1].language == "ru" else {
            throw XCTSkip("Requires a Russian input source")
        }
        let layouts = pair.map(\.layout)
        let core = LayoutSwitcher(layouts: layouts, models: SwitchSessionTests.models, active: 0,
                                  nativeLanguage: pair[1].language)
        core.writing = LayoutWriting(typos: true, punctuation: true)
        var screen = ""
        for press in try XCTUnwrap(layouts[1].presses(typing: "Првиет как дела? ")) {
            if let replacement = core.feed(press) {
                XCTAssertTrue(screen.hasSuffix(replacement.original))
                screen.removeLast(replacement.deleteCount)
                screen += replacement.insert
            }
            screen += layouts[core.active].render([press])
        }
        XCTAssertEqual(screen, "Привет, как дела? ")
        XCTAssertEqual(core.active, 1)
    }

    func testChangingAnOptionUpdatesTheExistingSession() async throws {
        guard SwitchSystemLayouts.pair() != nil else { throw XCTSkip("Needs a supported pair of layouts") }
        let suite = "SwitchWriting-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tap = Tap()
        let controller = LayoutSwitchController(defaults: defaults, tap: tap, loadModels: { _ in SwitchSessionTests.models })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        for _ in 0..<200 where tap.session == nil { try await Task.sleep(for: .milliseconds(20)) }
        let session = try XCTUnwrap(tap.session)
        XCTAssertEqual(session.writing, LayoutWriting(typos: true, punctuation: true))
        controller.setFixesPunctuation(false)
        XCTAssertEqual(session.writing?.punctuation, false)
        controller.setFixesTypos(false)
        XCTAssertNil(session.writing)
        controller.setFixesPunctuation(true)
        XCTAssertEqual(session.writing?.typos, false)
        XCTAssertTrue(tap.session === session)
        controller.setEnabled(false)
        XCTAssertNil(tap.session)
    }

    func testWritingSettingsInFullWindowAndNarrowCard() async throws {
        let suite = "SwitchWriting-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LayoutSwitchController(defaults: defaults, tap: Tap(), loadModels: { _ in SwitchSessionTests.models })
        let fixture = try await FeaturesFixture(.usual, layoutSwitch: controller)
        defer { controller.setEnabled(false); fixture.cleanUp() }
        let directory = FeaturesFixture.renderDirectory
        for dark in [false, true] {
            controller.setEnabled(true)
            let appearance = dark ? "dark" : "light"
            let selection = SettingsWindowSelection(selectedTab: .features)
            selection.open(.layoutSwitch)
            try FeaturesFixture.render(fixture.shell(selection: selection), size: NSSize(width: 960, height: 1000),
                                       dark: dark, to: directory?.appendingPathComponent("switch-\(appearance).png"))
            controller.setEnabled(false)
            let narrow = ScrollView { LayoutSwitchSettings(controller: controller).padding(16) }
                .background(Color(nsColor: .windowBackgroundColor))
            try FeaturesFixture.render(narrow, size: NSSize(width: 480, height: 800), dark: dark,
                                       to: directory?.appendingPathComponent("switch-disabled-\(appearance).png"))
        }
    }
}
