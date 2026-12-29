import XCTest
@testable import Sidekey

@MainActor
final class OnboardingLanguageSuggestionTests: XCTestCase {
    func testExactNameKeepsTheMatchWithoutRepeatingIt() throws {
        let language = try XCTUnwrap(AppLanguage.find(code: "ru"))
        for query in ["Russian", " russian ", language.displayName] {
            XCTAssertEqual(OnboardingGlobeSearch.best(query)?.language, language.code)
            XCTAssertTrue(OnboardingGlobeSearch.namesLanguage(language, query: query))
        }
    }

    func testPrefixesCodesAndCountriesStillNeedALanguageSuggestion() throws {
        let language = try XCTUnwrap(AppLanguage.find(code: "ru"))
        for query in ["Rus", "RU", "Russia"] {
            XCTAssertFalse(OnboardingGlobeSearch.namesLanguage(language, query: query))
        }
    }
}
