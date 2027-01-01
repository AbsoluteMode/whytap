import XCTest
@testable import Sidekey

/// The user's three lists as one take applies them.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class DropWordsTests: XCTestCase {
    private let claude = DropReplacement(heard: "клод", wanted: "Claude")

    private func apply(_ words: DropWords, _ text: String) -> (String, DropWords.Fired) {
        var fired = DropWords.Fired()
        return (words.apply(text, fired: &fired), fired)
    }

    func testReplaceRunsBeforeFillerAndBothReportWhatTheyDid() {
        let words = DropWords(fillers: ["типа"], betweenPauses: ["короче"], replacements: [claude])
        let (text, fired) = apply(words, "Короче, спроси типа клод, сделай короче")
        XCTAssertEqual(text, "Спроси Claude, сделай короче")
        XCTAssertEqual(fired, .init(replacements: [claude], fillers: ["типа", "короче"]))
        XCTAssertEqual(apply(words, "Привет").1, .init())
        XCTAssertEqual(apply(words, "Сделай текст короче").1, .init(), "it stayed in the text")
    }

    func testBothModesApplyTheListsAndKeepCodeLiteral() async throws {
        let words = DropWords(fillers: [], replacements: [claude])
        let fast = try await DropOutputPolicy(mode: .fast).prepareDetailed(rawText: "спроси клод", words: words) { "" }
        XCTAssertEqual(fast, .init(text: "спроси Claude", fired: .init(replacements: [claude])))
        let smart = try await DropOutputPolicy(mode: .smart).prepareDetailed(
            rawText: "raw", words: words, preservingMarkdown: { true }) { "Запусти `клод` и спроси клод" }
        XCTAssertEqual(smart.text, "Запусти `клод` и спроси Claude")
    }

    func testTheEditorSeesFillersOfBothKindsAndRemovesEither() throws {
        let suite = "drop-words-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FillerTermsStore(defaults: defaults)
        XCTAssertEqual(store.add("короче", betweenPauses: true), .added)
        XCTAssertEqual(store.add("типа"), .added)
        XCTAssertEqual(store.terms(), ["короче", "типа"])
        XCTAssertEqual(store.add("Короче"), .rejected(.duplicate))
        XCTAssertEqual(DropWords.current(defaults), DropWords(fillers: ["типа"], betweenPauses: ["короче"]))
        XCTAssertEqual(defaults.stringArray(forKey: "sidekey.replace.terms"), ["типа"],
                       "a backup never carries a word an older version would cut everywhere")
        store.remove("КОРОЧЕ")
        XCTAssertEqual(store.terms(), ["типа"])
    }
}
