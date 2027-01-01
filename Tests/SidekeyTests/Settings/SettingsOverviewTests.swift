import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SettingsOverviewTests: XCTestCase {
    func testOverviewAndEdgeUseOneDestinationPerTool() {
        let pages = OverviewSection.pages
        XCTAssertEqual(pages.count, 16)
        XCTAssertEqual(Set(pages).count, pages.count)
        XCTAssertEqual(OverviewSection.allCases.map(\.rawValue),
                       ["Voice Control", "Meetings & Planning", "Mac Tools", "Workspace"])
        XCTAssertEqual(Set(pages.compactMap(\.feature)), Set(AppFeature.allCases))
        let owned = (pages + [.words, .outputLanguage]).flatMap(\.tools)
        XCTAssertEqual(owned.count, Set(owned).count)
        for tool in HoverTool.allCases {
            let page = SettingsPage.destination(for: tool)
            switch tool {
            case .hotkeys: XCTAssertEqual(page, .tab(.hotkeys))
            case .settings: XCTAssertEqual(page, .tab(.other))
            case .quit: XCTAssertNil(page)
            case .help: XCTAssertEqual(page, .help)
            default: XCTAssertEqual(page?.tools.contains(tool), true, "\(tool)")
            }
        }
    }

    func testHelpOpensBrowserWithoutReplacingSearchOrBackPath() throws {
        var opened: [URL] = []
        let selection = SettingsWindowSelection { opened.append($0) }
        selection.visit(.feature(.hover))
        selection.follow(.edgeShortcuts)
        selection.query = "помощь"
        let match = try XCTUnwrap(SettingsPage.results(selection.query).first)
        XCTAssertEqual(match, .help)
        selection.visit(match)
        selection.follow(try XCTUnwrap(SettingsPage.destination(for: .help)))
        XCTAssertEqual(opened, [BuildConfig.helpCenterURL, BuildConfig.helpCenterURL])
        XCTAssertEqual(selection.query, "помощь")
        XCTAssertEqual(selection.page, .edgeShortcuts)
        selection.returnToParent()
        XCTAssertEqual(selection.page, .feature(.hover))
    }

    func testSearchOpensInlineGroupsWithoutAnExtraNavigationStep() throws {
        let selection = SettingsWindowSelection()
        for (query, target) in [("Advanced", SettingsPage.tab(.apiAndModels)), ("Saved replacements", .words),
                                ("Answer shortcuts", .feature(.agent)), ("Recording shortcut", .feature(.meetings)),
                                ("Word exceptions", .feature(.layoutSwitch)), ("Замены", .words)] {
            selection.query = query
            selection.visit(try XCTUnwrap(SettingsPage.results(query).first, query))
            XCTAssertEqual(selection.page, target, query)
            XCTAssertTrue(selection.query.isEmpty)
        }
    }

    func testSearchAndNestedBackNavigationDoNotRunActions() {
        XCTAssertTrue(SettingsPage.results("   ").isEmpty)
        XCTAssertEqual(SettingsPage.results("OUTPUT language").first, .outputLanguage)
        XCTAssertEqual(SettingsPage.results("паразиты").first, .words)
        XCTAssertEqual(SettingsPage.results("Adaptive Dictation").first, .words)
        XCTAssertEqual(SettingsPage.results("show in edge").first, .edgeShortcuts)
        XCTAssertEqual(SettingsPage.results("subtitles").first, .subtitles)
        XCTAssertEqual(SettingsPage.results("Type Helper").first, .feature(.layoutSwitch))
        let selection = SettingsWindowSelection(selectedTab: .features)
        selection.query = "edge"
        selection.visit(.feature(.hover))
        XCTAssertTrue(selection.query.isEmpty)
        selection.follow(.edgeShortcuts)
        selection.follow(.outputLanguage)
        XCTAssertEqual(selection.parentTitle, "Edge shortcuts")
        selection.showAPIKeys()
        XCTAssertEqual(selection.backLink?.title, "Output Language")
        selection.goBack()
        XCTAssertEqual(selection.page, .outputLanguage)
        selection.returnToParent()
        XCTAssertEqual(selection.page, .edgeShortcuts)
        selection.returnToParent()
        XCTAssertEqual(selection.page, .feature(.hover))
        selection.returnToParent()
        XCTAssertEqual(selection.page, .tab(.features))
        for (tool, page) in [(HoverTool.outputLang, SettingsPage.outputLanguage), (.subtitles, .subtitles),
                             (.vocab, .words), (.filler, .words), (.translate, .feature(.translateSubtitles))] {
            selection.focus(tool)
            XCTAssertEqual(selection.page, page)
        }
        selection.focus(.quit)
        XCTAssertEqual(selection.page, .edgeShortcuts)
        XCTAssertEqual(selection.focusedTool, .quit)
    }

    func testHealthChecksAreLocalToTheActiveActionAndNeverReportUnknownAudioAsDenied() {
        let text = SettingsPage.feature(.translateSubtitles)
        var snapshot = FeatureSetupSnapshot(models: [.translation: .ok])
        XCTAssertTrue(text.problems(in: snapshot).isEmpty)
        XCTAssertEqual(SettingsPage.subtitles.problems(in: snapshot).map(\.requirement.kind), [.subtitlesKey])
        XCTAssertTrue(SettingsPage.outputLanguage.problems(in: snapshot).isEmpty)
        snapshot.subtitlesKeyPresent = true
        snapshot.models = [.translation: .keyProblem, .dropSmart: .ok, .dropSmartCleanup: .ok]
        snapshot.keyboardReady = true
        snapshot.microphoneGranted = true
        snapshot.dropMode = .smart
        XCTAssertTrue(SettingsPage.subtitles.problems(in: snapshot).isEmpty)
        XCTAssertTrue(SettingsPage.outputLanguage.problems(in: snapshot).isEmpty)
        XCTAssertEqual(text.overviewIssue(in: snapshot), "Check key")
        snapshot.dropShortcut = .shortcutInUse
        XCTAssertEqual(SettingsPage.outputLanguage.problems(in: snapshot).map(\.requirement.kind), [.dropShortcut])
        XCTAssertEqual(SettingsPage.feature(.drop).overviewIssue(in: snapshot), "Check shortcut")
        XCTAssertNil(SettingsPage.feature(.history).overviewIssue(in: snapshot))
        snapshot.dropMode = .fast
        XCTAssertTrue(SettingsPage.outputLanguage.problems(in: snapshot).isEmpty)
    }

    func testFeatureAccessAndNativePickerShareMembershipAndBindings() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let store = fixture.hoverStore
        let keys = fixture.hotkeys
        let page = SettingsPage.feature(.history)
        let tool = try XCTUnwrap(page.tools.first)
        let shortcut = HotkeyShortcut.combo(HotkeyTapCombo(keyCode: 0x26, modifiers: CarbonHotkeyMonitor.optionModifier,
                                                            keyTitle: "J"))
        XCTAssertEqual(keys.assignToolShortcut(shortcut, to: tool), .saved)
        let order = store.edgeTools.filter { $0 != tool }
        HoverToolLayout(slots: store.edgeTools).set(tool, on: false, in: store)
        XCTAssertEqual(store.edgeTools, order)
        XCTAssertTrue(EdgeShortcutPicker.choices(store.edgeTools).contains(tool))
        XCTAssertEqual(keys.configuration.edgeBindings()[tool], shortcut)
        store.toggleEdgeTool(tool)
        XCTAssertEqual(store.edgeTools, order + [tool])
        let copy = HoverLayoutStore(defaults: fixture.defaults)
        XCTAssertEqual(copy.edgeTools, store.edgeTools)
        let record = keys.configuration.meetingRecordShortcut
        guard case .conflict = keys.assignToolShortcut(record, to: tool) else { return XCTFail("Must reject Record") }
        XCTAssertEqual(keys.toolShortcuts[tool], shortcut)
        XCTAssertEqual(keys.assignToolShortcut(nil, to: tool), .saved)
        XCTAssertNil(keys.configuration.edgeBindings()[tool])
        XCTAssertEqual(keys.configuration.edgeBindings()[.meetingRecord], record)
        XCTAssertTrue(store.edgeTools.contains(tool))
        let open = FeatureShortcutEditor(hotkey: .openEdge, preferences: keys)
        open.record(shortcut)
        XCTAssertEqual(keys.openEdgeShortcut, shortcut)
        open.clearOptionalShortcut()
        XCTAssertNil(keys.openEdgeShortcut)
        XCTAssertEqual(keys.configuration.meetingRecordShortcut, record)
    }

    func testTranslationExamplesFollowTheSelectedPairAndNeverGuessMissingTranslations() throws {
        let captions = try XCTUnwrap(TranslationExample(target: "ru"))
        XCTAssertEqual(captions.source, "English")
        XCTAssertEqual(captions.translations.first, "До завтра!")
        let text = try XCTUnwrap(TranslationExample(source: "ru", target: "en"))
        XCTAssertEqual(text.lines, captions.translations)
        XCTAssertEqual(captions.lines, text.translations)
        XCTAssertNil(TranslationExample(source: "en", target: "en"))
        XCTAssertNil(TranslationExample(source: "en", target: "unknown"))
    }

    func testVocabularyAndFillerSyncWithEdgeAndUseTheRealFilter() async throws {
        let fixture = try await FeaturesFixture(.usual)
        defer { fixture.cleanUp() }
        let vocabulary = fixture.environment.vocabulary
        let filler = fixture.environment.filler
        let terms = IslandVocabularyViewModel(vocabulary: vocabulary)
        let other = IslandVocabularyViewModel(vocabulary: vocabulary)
        _ = await other.loadIfNeeded()
        terms.query = "Whytap"
        await terms.submitCurrentQuery()
        XCTAssertEqual(other.terms, ["Whytap"])
        other.query = "whytap"
        await other.submitCurrentQuery()
        XCTAssertNotNil(other.rejectionMessage)
        let editor = IslandFillerViewModel(store: filler)
        editor.query = "um"
        editor.submitCurrentQuery()
        XCTAssertEqual(filler.terms(), ["um"])
        let sample = DictationWordsSettings.example(name: terms.terms.last, filler: editor.terms.last)
        XCTAssertEqual(sample.spoken, "um, I use Whytap.")
        XCTAssertEqual(sample.result, "I use Whytap.")
        await other.removeTerm("Whytap")
        editor.removeTerm("um")
        XCTAssertTrue(terms.terms.isEmpty)
        XCTAssertTrue(filler.terms().isEmpty)
        XCTAssertEqual(filler.add("короче", betweenPauses: true), .added)
        XCTAssertEqual(editor.terms, ["короче"])
        XCTAssertEqual(DictationWordsSettings.example(name: "Whytap", filler: editor.terms.last,
                                                       betweenPauses: true).result, "I use Whytap.")
        editor.removeTerm("короче")
        XCTAssertTrue(filler.betweenPauses().isEmpty)
    }

    /// Offscreen, local fixture, no credentials or personal history. Review
    /// both the compact window and the longer scrolling pages with real clips.
    func testRenderNativePages() async throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let previous = FeatureVideo.resourceBundle
        defer { FeatureVideo.resourceBundle = previous }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        FeatureVideo.resourceBundle = try XCTUnwrap(Bundle(url: resources))
        let fixture = try await FeaturesFixture(.usual, dropMode: .fast)
        defer { fixture.cleanUp() }
        let store = fixture.hoverStore
        for tool in store.edgeTools { store.toggleEdgeTool(tool) }
        for tool in [HoverTool.dropMode, .clipboard, .notes, .meetingRecord, .calendar, .tasks, .caseVault, .subtitles] {
            store.toggleEdgeTool(tool)
        }
        let shortcut = HotkeyShortcut.combo(HotkeyTapCombo(keyCode: 0x07, modifiers: CarbonHotkeyMonitor.optionModifier,
                                                            keyTitle: "X"))
        _ = fixture.hotkeys.assignToolShortcut(shortcut, to: .clipboard)
        XCTAssertEqual(fixture.environment.replacements.add(.init(heard: "why tap", wanted: "Whytap")), .added)
        let pages: [SettingsPage] = [.tab(.features)] + OverviewSection.pages + [
            .words, .outputLanguage, .edgeShortcuts, .tab(.other), .tab(.hotkeys), .tab(.permissions),
            .tab(.apiAndModels), .models(.keys)
        ]
        for page in pages {
            let selection = SettingsWindowSelection(selectedTab: .features)
            selection.visit(page)
            let slug = page.title.lowercased().replacingOccurrences(of: " ", with: "-")
            for dark in [false, true] {
                let size = NSSize(width: dark ? 960 : 1040, height: dark ? 560 : 730)
                let url = directory.appendingPathComponent("\(slug)-\(dark ? "dark" : "light").png")
                try FeaturesFixture.render(fixture.shell(selection: selection), size: size, dark: dark, to: url, settle: 0.10)
            }
        }
    }
}
