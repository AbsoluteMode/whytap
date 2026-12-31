import XCTest
@testable import Sidekey

final class DropEditTermTests: XCTestCase {
    private let draft = "📍 banner здесь.\n\nBanner там, banners, my_banner, banner-id и баннеры."
    private let correction = "Не бан-нер, а пин."
    private let pair = #"["edit",[["banner","pin"]],""]"#

    private func request(_ previous: String, _ words: String, mode: TranscriptionMode = .smart,
                         final: Bool = true, preceding: String? = nil) -> DropEditRequest {
        DropEditRequest(previous: previous, speech: words, mode: mode, outputLanguage: nil,
                        formatting: .plain, live: true, recordingEnded: final, precedingCommand: preceding,
                        priorAttempts: ["Старое уточнение"])
    }

    func testMixedLanguageCorrectionUsesWholeTermsInTheLastDraft() async throws {
        for mode in [TranscriptionMode.fast, .smart] {
            let repeated = request("banner здесь, banner там.", correction, mode: mode)
            let result = try await repeated.decode(pair, fillerTerms: [])
            XCTAssertEqual(result.text, "pin здесь, pin там.")
            let variations = request(draft, correction, mode: mode, preceding: "Не банер, а пин")
            let changed = try await variations.decode(pair, fillerTerms: [])
            XCTAssertEqual(changed.text, "📍 pin здесь.\n\npin там, banners, my_banner, banner-id и баннеры.")
        }
    }

    func testDoNotExpandAnUnfinishedTermBeforeALateQualifier() async throws {
        let preview = request("banner здесь, banner там.", correction, final: false)
        do {
            _ = try await preview.decode(pair, fillerTerms: [])
            XCTFail("A later word can still narrow the request")
        } catch DropEditRequest.Failure.waiting {}
        let final = request("banner здесь, banner там.", "Не бан-нер, а пин, только второе.")
        let changed = try await final.decode(#"["edit",[["banner там","pin там"]],""]"#, fillerTerms: [])
        XCTAssertEqual(changed.text, "banner здесь, pin там.")
    }
}

extension DropEditTermTests {
    func testDoesNotGrantScopeToAQuoteSelectionOrContinuation() async throws {
        for speech in ["Только второе: не бан-нер, а пин.", "Он сказал «не бан-нер, а пин».",
                       "Не «banner», а «pin».", "Не бан-нер, а пин справа.", "В заголовке замени banner."] {
            do {
                _ = try await request("banner banner", speech).decode(pair, fillerTerms: [])
                XCTFail("An unqualified model quote cannot choose a particular occurrence")
            } catch DropEditRequest.Failure.invalid(.ambiguousAnchor) {}
        }
        let continuation = request(draft, correction, mode: .fast)
        let result = try await continuation.decode(#"["append",[],""]"#, fillerTerms: [])
        XCTAssertEqual(result.chunk, correction)
        let unchanged = try await continuation.decode(#"["none",[],""]"#, fillerTerms: [])
        XCTAssertEqual(unchanged.text, draft)
    }

    func testTermEditCannotWriteAnythingElse() async throws {
        let term = request("banner и banner", correction)
        for reply in [
            #"["edit",["rewrite","pin и pin"],""]"#,
            #"["edit",[["banner","pin"],["и","или"]],""]"#,
            #"["edit",[["banner","Не бан-нер, а пин."]],""]"#,
            #"["edit",[["banner","sample"]],""]"#,
            #"["edit",[["и","pin"]],""]"#,
            #"["edit",[["бан-нер","pin"]],""]"#,
            #"["both",[["banner","pin"]],"просьба"]"#,
            #"["edit",[["banner","pin"]],"лишний текст"]"#
        ] {
            do {
                _ = try await term.decode(reply, fillerTerms: [])
                XCTFail("Accepted an edit outside the requested term")
            } catch DropEditRequest.Failure.invalid {}
        }
        for text in ["banner_part", "banners", "pre-banner", "banner3", "Старое уточнение", "banner баннер"] {
            do {
                _ = try await request(text, correction).decode(pair, fillerTerms: [])
                XCTFail("No unique whole spelling in \(text)")
            } catch DropEditRequest.Failure.invalid {}
        }
    }

    func testSingleCodeFenceAroundWaitCanKeepTheClarification() async throws {
        do {
            _ = try await request("banner", correction).decode("```json\n[\"wait\",[],\"\"]\n```", fillerTerms: [])
            XCTFail("A wait has no deliverable text")
        } catch DropEditRequest.Failure.waiting {}
    }
}

extension DropEditTermTests {
    func testCompoundAndLiteralBoundaries() async throws {
        let neighbors = "x@banner.dev https://example.org/banner banner.js `banner` [link](https://a/banner) banner+"
        let result = try await request("banner. " + neighbors + " (Banner).", correction).decode(pair, fillerTerms: [])
        XCTAssertEqual(result.text, "pin. " + neighbors + " (pin).")
        let numeric = request("3, 3.14, 3", "Не 3, а 4")
        let numbers = try await numeric.decode(#"["edit",[["3","4"]],""]"#, fillerTerms: [])
        XCTAssertEqual(numbers.text, "4, 3.14, 4")
    }

    func testUniqueContextAndNonliteralNamesKeepExactPatches() async throws {
        let date = request("Буду во вторник.", "Не вторник, а пятница.")
        let edited = try await date.decode(#"["edit",[["во вторник","в пятницу"]],""]"#, fillerTerms: [])
        XCTAssertEqual(edited.text, "Буду в пятницу.")
        let product = request("Запусти Docker.", "Не докер, а Подман.")
        let updated = try await product.decode(#"["edit",[["Docker","Podman"]],""]"#, fillerTerms: [])
        XCTAssertEqual(updated.text, "Запусти Podman.")
    }
}
