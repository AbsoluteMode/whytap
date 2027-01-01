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

    func testExampleFollowsTheThreeIndependentPreferences() {
        for mask in UInt8(0)...7 {
            let result = TypeHelperCorrections.example(TypeHelperOptions(rawValue: mask), mistyped: "Ерфтлы")
            XCTAssertEqual(result.hasPrefix("Thanks"), mask & 1 != 0)
            XCTAssertEqual(result.contains(" the "), mask & 2 != 0)
            XCTAssertEqual(result.hasSuffix("help!"), mask & 4 != 0)
        }
    }

    func testPreferencesSurviveRestartWithoutTurningOnSwitch() throws {
        let suite = "SwitchWriting-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LayoutSwitchController(defaults: defaults, tap: Tap())
        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(controller.activeCorrections, [])
        XCTAssertEqual(controller.corrections, .all)
        defaults.set(false, forKey: LayoutSwitchController.typosKey)
        let reopened = LayoutSwitchController(defaults: defaults, tap: Tap())
        XCTAssertFalse(reopened.isEnabled)
        XCTAssertEqual(reopened.corrections, [.layout, .punctuation])
        defaults.set(false, forKey: LayoutSwitchController.punctuationKey)
        XCTAssertEqual(LayoutSwitchController(defaults: defaults, tap: Tap()).corrections, [.layout])
        XCTAssertFalse(defaults.bool(forKey: LayoutSwitchController.defaultsKey))
        defaults.set(false, forKey: LayoutSwitchController.automaticLayoutKey)
        let backup = try ConfigBackupRegistry.capture(defaults)
        for key in [LayoutSwitchController.typosKey, LayoutSwitchController.punctuationKey, LayoutSwitchController.automaticLayoutKey] {
            XCTAssertEqual(backup[key], .bool(false))
            XCTAssertFalse(SettingsSyncItem.syncsPreference(key))
        }
    }

    func testLegacySwitchKeepsLayoutOnlyUntilTheUserChoosesMore() throws {
        _ = NSApplication.shared
        for enabled in [true, false] {
            let suite = "TypeHelper-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(enabled, forKey: LayoutSwitchController.defaultsKey)
            let c = LayoutSwitchController(defaults: defaults, tap: Tap(), enabledSources: { [] })
            defer { c.stop() }
            XCTAssertEqual(c.isEnabled, enabled)
            XCTAssertEqual(c.corrections, .layout)
            c.setEnabled(true)
            XCTAssertEqual(c.activeCorrections, .layout)
            c.setCorrection(.all, enabled: true)
            XCTAssertEqual(LayoutSwitchController(defaults: defaults, tap: Tap()).activeCorrections, .all)
        }
    }

    func testFirstEnableOfTypeHelperRemembersAllThree() throws {
        _ = NSApplication.shared
        let suite = "TypeHelper-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let c = LayoutSwitchController(defaults: defaults, tap: Tap(), enabledSources: { [] })
        defer { c.stop() }
        c.setEnabled(true)
        XCTAssertEqual(LayoutSwitchController(defaults: defaults, tap: Tap()).activeCorrections, .all)
    }

    func testOneChoiceFromOffAllAndResumeSurviveReopening() throws {
        _ = NSApplication.shared
        let suite = "TypeHelper-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let c = LayoutSwitchController(defaults: defaults, tap: Tap(), loadModels: { _ in SwitchSessionTests.models })
        defer { c.setEnabled(false) }
        c.setCorrection(.punctuation, enabled: true)
        XCTAssertTrue(c.isEnabled)
        XCTAssertEqual(c.activeCorrections, [.punctuation])
        c.setCorrection(.typos, enabled: true)
        XCTAssertEqual(c.activeCorrections, [.typos, .punctuation])
        let restored = LayoutSwitchController(defaults: defaults, tap: Tap())
        XCTAssertEqual(restored.activeCorrections, [.typos, .punctuation])
        c.setEnabled(false)
        XCTAssertTrue(c.activeCorrections.isEmpty)
        c.setEnabled(true)
        XCTAssertEqual(c.activeCorrections, [.typos, .punctuation])
        c.setCorrection(.all, enabled: true)
        XCTAssertEqual(c.activeCorrections, .all)
        c.setCorrection(.typos, enabled: false)
        c.setCorrection(.punctuation, enabled: false)
        XCTAssertEqual(c.activeCorrections, [.layout])
        c.setCorrection(.layout, enabled: false)
        XCTAssertFalse(c.isEnabled)
        XCTAssertTrue(c.activeCorrections.isEmpty)
        c.setCorrection(.typos, enabled: true)
        XCTAssertEqual(c.activeCorrections, [.typos])
        c.setEnabled(false)
        c.setCorrection(.all, enabled: true)
        XCTAssertEqual(c.activeCorrections, .all)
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

    func testWritingOnlyPrefersRussianUnlessAnotherSecondLanguageWasChosen() throws {
        let suite = "SwitchWriting-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LayoutSwitchController(defaults: defaults, tap: Tap(), enabledSources: { [] })
        let offered = ["he", "ru", "uk"]
        XCTAssertEqual(controller.preferredLanguage(in: offered), "he")
        controller.setCorrection(.typos, enabled: true)
        XCTAssertEqual(controller.preferredLanguage(in: offered), "ru")
        XCTAssertEqual(controller.preferredLanguage(in: ["he", "uk"]), "he")
        XCTAssertNil(controller.preferredLanguage(in: []))
        controller.setCorrection(.layout, enabled: true)
        XCTAssertEqual(controller.preferredLanguage(in: offered), "he")
        controller.setCorrection(.punctuation, enabled: true)
        controller.setCorrection(.layout, enabled: false)
        controller.setCorrection(.typos, enabled: false)
        XCTAssertEqual(controller.preferredLanguage(in: offered), "ru")
        controller.setLanguage("uk")
        XCTAssertEqual(controller.preferredLanguage(in: offered), "uk")
        XCTAssertEqual(controller.preferredLanguage(in: ["he", "ru"]), "ru")
        controller.setEnabled(false)
    }

    func testChangingAnOptionUpdatesTheExistingSession() async throws {
        _ = NSApplication.shared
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
        controller.setCorrection(.punctuation, enabled: false)
        XCTAssertEqual(session.writing?.punctuation, false)
        controller.setCorrection(.typos, enabled: false)
        XCTAssertNil(session.writing)
        controller.setCorrection(.punctuation, enabled: true)
        XCTAssertEqual(session.writing?.typos, false)
        controller.setCorrection(.layout, enabled: false)
        XCTAssertFalse(session.automaticLayout)
        XCTAssertEqual(controller.activeCorrections, [.punctuation])
        XCTAssertTrue(tap.session === session)
        controller.setCorrection(.punctuation, enabled: false)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(tap.session)
    }

    func testOneInstalledKeyboardCanCorrectTextWithoutCapturingTheFlipShortcut() async throws {
        _ = NSApplication.shared
        guard let keyboards = SwitchSystemLayouts.pair(language: "ru"), keyboards[1].language == "ru" else {
            throw XCTSkip("Needs a Russian layout to simulate each keyboard in isolation")
        }
        let models = SwitchSessionTests.models
        for source in keyboards {
            let suite = "TypeHelper-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let tap = Tap()
            let controller = LayoutSwitchController(defaults: defaults, tap: tap,
                enabledSources: { [source] }, loadModels: { $0 == "en" ? [models[0], models[0]] : models })
            defer { controller.setEnabled(false) }
            controller.setCorrection(.layout, enabled: true)
            XCTAssertEqual(controller.state, .needsLayouts)
            XCTAssertNil(tap.session)
            controller.setCorrection(.typos, enabled: true)
            for _ in 0..<200 where tap.session == nil { try await Task.sleep(for: .milliseconds(20)) }
            let session = try XCTUnwrap(tap.session)
            XCTAssertEqual(controller.singleLanguage, source.language)
            XCTAssertNil(controller.currentLanguage)
            XCTAssertFalse(session.automaticLayout)
            controller.setCorrection(.all, enabled: true)
            XCTAssertFalse(session.automaticLayout)
            session.destination = .external
            session.systemLayoutChanged(to: 0)
            let input = source.language == "en" ? "teh ?" : "првет ?"
            let word = source.language == "en" ? "the" : "привет"
            let edits = try XCTUnwrap(source.layout.presses(typing: input)).compactMap { press in
                session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1).edit
            }
            XCTAssertEqual(edits.map(\.text), [word + " ", word + "?"])
            XCTAssertTrue(edits.allSatisfy { $0.layout == 0 })
            XCTAssertFalse(session.keyDown(keyCode: 6, modifiers: .init(option: true), now: 2).swallow)
            controller.setCorrection(.typos, enabled: false)
            controller.setCorrection(.punctuation, enabled: false)
            XCTAssertNil(tap.session)
            XCTAssertEqual(controller.state, .needsLayouts)
            controller.setCorrection(.layout, enabled: false)
            controller.setCorrection(.punctuation, enabled: true)
            XCTAssertEqual(tap.session?.writing, .init(typos: false, punctuation: true))
        }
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
            controller.setCorrection(.all, enabled: true)
            let appearance = dark ? "dark" : "light"
            let selection = SettingsWindowSelection(selectedTab: .features)
            selection.open(.layoutSwitch)
            try FeaturesFixture.render(fixture.shell(selection: selection), size: NSSize(width: 960, height: 1000),
                                       dark: dark, to: directory?.appendingPathComponent("type-helper-\(appearance).png"))
            controller.setCorrection(.layout, enabled: false)
            let narrow = ScrollView {
                VStack(spacing: 18) {
                    TypeHelperCorrections(controller: controller)
                    LayoutSwitchSettings(controller: controller)
                }.padding(16)
            }.background(Color(nsColor: .windowBackgroundColor))
            try FeaturesFixture.render(narrow, size: NSSize(width: 460, height: 800), dark: dark,
                                       to: directory?.appendingPathComponent("type-helper-custom-\(appearance).png"))
            controller.setEnabled(false)
            try FeaturesFixture.render(fixture.shell(selection: selection), size: NSSize(width: 840, height: 740),
                                       dark: dark, to: directory?.appendingPathComponent("type-helper-off-\(appearance).png"))
        }
    }
}
