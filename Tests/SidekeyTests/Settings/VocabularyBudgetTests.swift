import XCTest
@testable import Sidekey

/// The Vocab list is one saved list; each request takes the part its route
/// accepts. Kept when Drop learning was shelved: it is manual Vocab behaviour.
/// WHY: .project-docs/decisions/2026-11-23-vocabulary-route-budget.md
@MainActor
final class VocabularyBudgetTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "vocab-budget.\(UUID().uuidString)")! }

    // MARK: - Vocab budget per route

    func testElevenLabsRealtimeSendsAHundredTermsInListOrder() {
        let list = ["a-very-long-term-over-twenty"] + (1...120).map { "term\($0)" }
        let sent = VocabularyBudget.terms(list, for: .elevenLabsRealtime)
        XCTAssertEqual(sent, Array(list.prefix(100)))
        XCTAssertEqual(VocabularyBudget.usage(list, on: .elevenLabsRealtime), .init(used: 100, limit: 100, unit: .terms))
    }

    /// 1,000 characters for the whole list; a shorter term further down still
    /// takes the room a longer one could not.
    func testElevenLabsRealtimeStopsAtItsCharacterTotal() {
        let long = (10..<40).map { "\($0)" + String(repeating: "я", count: 46) }
        let sent = VocabularyBudget.terms(long + ["Whytap"], for: .elevenLabsRealtime)
        XCTAssertEqual(sent, Array(long.prefix(20)) + ["Whytap"])
        XCTAssertEqual(sent.map(\.unicodeScalars.count).reduce(0, +), 966)
        let url = ElevenLabsRealtimeURL.make(model: "scribe_v3_live", language: "ru", terms: long + ["Whytap"])
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, VocabularyBudget.queryByteBudget + 500)
    }

    func testElevenLabsRealtimeLeavesOutCharactersTheProviderRefuses() {
        XCTAssertEqual(VocabularyBudget.terms(["List<T>", "a[0]", "{x}", "back\\slash", "R&D", "C++"], for: .elevenLabsRealtime),
                       ["R&D", "C++"])
    }

    /// A bare `+` in a query reads as a space on the provider's side.
    func testPlusIsEncodedInEveryQueryThatCarriesTerms() throws {
        let terms = ["C++", "R&D", "Клод Код"]
        let encoded = ["C%2B%2B", "R%26D", "%D0%9A%D0%BB%D0%BE%D0%B4%20%D0%9A%D0%BE%D0%B4"]
        let urls = [
            ("keyterms", ElevenLabsRealtimeURL.make(model: "scribe_v3_live", language: "ru", terms: terms)),
            ("keyterm", try DeepgramRealtimeURL.make(model: "nova-3", language: "ru", terms: terms)),
            ("keyterm", try RecordedMeetingTranscriber.deepgramURL(model: "nova-3", language: "ru", terms: terms)),
        ]
        for (name, url) in urls {
            XCTAssertTrue(url.absoluteString.hasSuffix(encoded.map { "&\(name)=\($0)" }.joined()), url.absoluteString)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.filter { $0.name == name }.map(\.value), terms)
        }
    }

    func testDeepgramStopsAtItsTokenBudgetWithCyrillicCountedConservatively() {
        let list = (1...400).map { "Севастополь\($0)" }
        let sent = VocabularyBudget.terms(list, for: .deepgram)
        let tokens = sent.map(VocabularyBudget.estimatedTokens).reduce(0, +)
        XCTAssertLessThanOrEqual(tokens, VocabularyBudget.deepgramTokenBudget)
        XCTAssertLessThan(sent.count, 400)
        XCTAssertGreaterThan(sent.count, 30)
        let url = try! DeepgramRealtimeURL.make(model: "nova-3", language: "ru", terms: list)
        let keyterms = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == "keyterm" }
        XCTAssertEqual(keyterms.map(\.value), sent)
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, VocabularyBudget.queryByteBudget + 500)
    }

    func testOtherRoutes() {
        let list = (1...2_000).map { "Term\($0)" }
        XCTAssertEqual(VocabularyBudget.terms(list, for: .none), [])
        XCTAssertLessThanOrEqual(
            VocabularyBudget.terms(list, for: .soniox).map(VocabularyBudget.estimatedTokens).reduce(0, +),
            VocabularyBudget.sonioxTokenBudget)
        let prompt = VocabularyBudget.terms(list, for: .openAIPrompt)
        XCTAssertLessThanOrEqual(VocabularyBudget.usage(prompt, on: .openAIPrompt)!.used, VocabularyBudget.openAIPromptTokenBudget)
        XCTAssertEqual(VocabularyBudget.terms(list, for: .elevenLabsBatch).count, 1_000)
        XCTAssertEqual(VocabularyBudget.terms(["Whytap", "whytap", " ", "Line\nbreak"], for: .soniox), ["Whytap"])
    }

    func testAcceptsTellsWhetherANewTermWouldBeSent() {
        let full = (1...100).map { "t\($0)" }
        XCTAssertFalse(VocabularyBudget.accepts("Claude", appendedTo: full, on: .elevenLabsRealtime))
        XCTAssertTrue(VocabularyBudget.accepts("Claude", appendedTo: full, on: .deepgram))
        XCTAssertFalse(VocabularyBudget.accepts("Claude", appendedTo: [], on: .none))
    }

    func testRealtimeTransportFollowsTheAccount() {
        XCTAssertEqual(VocabularyTransport.realtime(for: .deepgram), .deepgram)
        XCTAssertEqual(VocabularyTransport.realtime(for: .elevenLabs), .elevenLabsRealtime)
        XCTAssertEqual(VocabularyTransport.realtime(for: .soniox), .soniox)
        XCTAssertEqual(VocabularyTransport.realtime(for: .server(UUID())), .openAIPrompt)
        XCTAssertEqual(VocabularyTransport.realtime(for: .thisMac), .none)
    }

    // MARK: - The saved list is no longer capped at 50 x 20

    func testVocabularyAcceptsMoreThanFiftyAndLongerTerms() {
        let cache = VocabularyCache(defaults: defaults())
        cache.setTerms((1...50).map { "t\($0)" })
        XCTAssertEqual(cache.add("Twenty-one characters"), .added)
        XCTAssertEqual(cache.terms.count, 51)
        XCTAssertEqual(cache.add(String(repeating: "x", count: 51)), .rejected(.tooLong))
        cache.remove("T1")
        XCTAssertFalse(cache.terms.contains("t1"))
    }

}
