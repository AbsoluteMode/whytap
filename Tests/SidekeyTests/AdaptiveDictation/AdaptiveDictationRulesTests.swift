import XCTest
@testable import Sidekey

/// What Adaptive Dictation offers after the user corrected a few takes, and
/// what it must never offer.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class AdaptiveDictationRulesTests: XCTestCase {
    /// Every word is ordinary except the ones a test names.
    private struct Lexicon: AdaptiveLexicon {
        var unknown: Set<String> = []
        func isKnownWord(_ word: String) -> Bool { !unknown.contains(word.lowercased()) }
    }

    private var defaults: UserDefaults!
    private var suite = ""
    private var day = 0
    private var lists = AdaptiveLists(vocabulary: [], fillers: [], replacements: [])
    private var lexicon = Lexicon(unknown: ["клод", "клода", "клоду", "вайтап", "порверь", "claude", "whytap"])

    override func setUp() async throws {
        suite = "adaptive.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// One take a day: pasted, then sent as `sent`.
    @discardableResult
    private func send(_ pasted: String, _ sent: String, raw: String? = nil, account: ProviderAccount? = .deepgram,
                      fired: [DropReplacement] = [], cut: [String] = [], sameDay: Bool = false) -> [AdaptiveSuggestion] {
        if !sameDay { day += 1 }
        let today = Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86_400)
        let take = AdaptiveTake(pasted: pasted, raw: raw ?? pasted, mode: .fast, translated: false,
                                firedReplacements: fired, firedFillers: cut, speechAccount: account)
        let observation = AdaptiveDictationRules.observe(
            take: take, field: sent, context: .init(before: [], after: []), lists: lists, lexicon: lexicon)
        return AdaptiveDictationLedger(defaults: defaults, now: { today }).observe(observation).map(\.suggestion)
    }

    private func rule(_ heard: String, _ wanted: String) -> AdaptiveSuggestion {
        .replaceAdd(DropReplacement(heard: heard, wanted: wanted))
    }

    // MARK: - Vocab first

    func testDifferentEndingsOfASourceCountTowardOneVocabTerm() {
        XCTAssertEqual(send("Позвони клоду завтра", "Позвони Claude завтра"), [])
        XCTAssertEqual(send("Попроси клода проверить", "Попроси Claude проверить"), [.vocabAdd(term: "Claude")])
    }

    func testTwoCorrectionsSeparatedByUnchangedWordsCountIndependently() {
        XCTAssertEqual(send("Открой клод и проверь настройки вайтап сегодня",
                            "Открой Claude и проверь настройки Whytap сегодня", account: .thisMac), [])
        XCTAssertEqual(send("Запусти клод снова", "Запусти Claude снова", account: .thisMac),
                       [.vocabAdd(term: "Claude")])
        XCTAssertEqual(send("Проверь вайтап завтра", "Проверь Whytap завтра", account: .thisMac),
                       [.vocabAdd(term: "Whytap")])
    }

    func testOneWordCorrectedToTwoAtTheEndKeepsTheWholeTerm() {
        lexicon.unknown.insert("клодкод")
        XCTAssertEqual(send("Открой клодкод", "Открой Claude Code", account: .thisMac), [])
        XCTAssertEqual(send("Запусти клодкод", "Запусти Claude Code", account: .thisMac),
                       [.vocabAdd(term: "Claude Code")])
    }

    func testVocabUsesOnlyTheChangedWordAcrossContexts() {
        lexicon.unknown.insert("satorama")
        for account in [ProviderAccount.elevenLabs, .thisMac] {
            defaults.removePersistentDomain(forName: suite)
            XCTAssertEqual(send("Storm.", "satorama", account: account, sameDay: true), [])
            XCTAssertEqual(send("Try storm XR.", "Try satorama  XR.", account: account, sameDay: true),
                           [.vocabAdd(term: "satorama")])
        }
    }

    func testTwoDifferentSourcesForOneTargetInASingleSubmissionCountOnlyOnce() {
        XCTAssertEqual(send("Read storm and stream now", "Read satorama and satorama now"), [])
        XCTAssertEqual(send("Lake", "satorama"), [.vocabAdd(term: "satorama")])
    }

    func testASavedSourceWordDoesNotTurnDifferentChangesIntoOneRemoval() {
        lists.vocabulary = ["cat"]
        XCTAssertEqual(send("cat", "bat"), [])
        XCTAssertEqual(send("cat", "hat"), [])
        XCTAssertEqual(send("cat", "bat"), [.vocabAdd(term: "bat")])
    }

    func testVocabMembershipUsesTheSameComparisonAsTheStore() {
        lists.vocabulary = ["resume"]
        XCTAssertEqual(send("draft", "résumé"), [])
        XCTAssertEqual(send("draft", "résumé"), [.vocabAdd(term: "résumé")])
    }

    func testDifferentTargetsKeepSeparateCountsWhileUnchangedUsesDoNotCount() {
        XCTAssertEqual(send("Try Storm XR", "Try satorama XR"), [])
        XCTAssertEqual(send("Try satorama XR", "Try satorama XR"), [])
        XCTAssertEqual(send("Try Storm XR", "Try aurora XR"), [])
        XCTAssertEqual(send("Try Stream XR", "Try Satorama XR"), [.vocabAdd(term: "Satorama")])
        XCTAssertEqual(send("Storm", "aurora"), [.vocabAdd(term: "aurora")])
    }

    func testAccentDifferencesKeepSeparateVocabTargets() {
        XCTAssertEqual(send("draft", "résumé"), [])
        XCTAssertEqual(send("begin", "resume"), [])
        XCTAssertEqual(send("document", "résumé"), [.vocabAdd(term: "résumé")])
    }

    func testJoinedSourceIsASeparateChangeFromTheWordBesideAnInitialism() {
        XCTAssertEqual(send("Try Storm XR", "Try satorama XR"), [])
        XCTAssertEqual(send("Try StormXR", "Try satorama XR"), [])
        XCTAssertEqual(send("Open Storm VR", "Open satorama VR"), [.vocabAdd(term: "satorama")])
    }

    func testUnchangedWordOutsideTheEditNeverBecomesPartOfReplace() {
        lists.vocabulary = ["satorama"]
        XCTAssertEqual(send("Try Storm XR", "Try satorama XR"), [])
        XCTAssertEqual(send("Storm", "satorama"), [])
        XCTAssertEqual(send("Open Storm VR", "Open satorama VR"), [rule("Storm", "satorama")])
    }

    func testOnlySubmittedChangeCountsEvenWhenSmartChangedTheOriginalSpeech() {
        let spoken = "Please try metal now"
        XCTAssertEqual(send("Please try storm now", "Please try storm now", raw: spoken), [])
        XCTAssertEqual(send("Please try storm now", "Please try comet now", raw: spoken), [])
        XCTAssertEqual(send("Try storm", "Try comet", raw: "Try metal"), [.vocabAdd(term: "comet")])
    }

    func testWordAfterAnEarlierEditKeepsItsOwnBoundaries() throws {
        let take = AdaptiveTake(pasted: "Please try Storm XR now", raw: "please try storm XR now",
                                mode: .smart, translated: false, firedReplacements: [], firedFillers: [],
                                speechAccount: .thisMac)
        let context = try XCTUnwrap(AdaptiveEditDiff.exactPlaces(pasted: take.pasted,
            field: "Draft. Please try Storm XR now").first?.context)
        let observation = AdaptiveDictationRules.observe(take: take, field: "Draft. Please also try satorama XR now",
            context: context, lists: lists, lexicon: lexicon)
        XCTAssertEqual(observation.candidates.map(\.suggestion), [.vocabAdd(term: "satorama")])
    }

    func testTwoIndependentTermsIncludeAnExpansionAndAContraction() {
        let before = "Открой клодкод и проверь супер бейс на наличие ошибок"
        let after = "Открой Claude Code и проверь Supabase на наличие ошибок"
        XCTAssertEqual(send(before, after, account: .thisMac), [])
        XCTAssertEqual(send(before, after, account: .thisMac),
                       [.vocabAdd(term: "Claude Code"), .vocabAdd(term: "Supabase")])
    }

    func testUnrelatedSourcesCanTeachTheSameLocalVocabTerm() {
        XCTAssertFalse(AdaptiveSound.alike("радуга", "Warp"))
        XCTAssertEqual(send("Открой радуга и радуга снова", "Открой Warp и Warp снова", account: .thisMac), [])
        XCTAssertEqual(send("Запусти облако сейчас", "Запусти Warp сейчас", account: .thisMac), [.vocabAdd(term: "Warp")])
    }

    func testWholeWordNeedsNeitherPhoneticSimilarityNorUnchangedNeighbours() {
        XCTAssertFalse(AdaptiveSound.alike("радуга", "Warp"))
        XCTAssertEqual(send("радуга", "Warp", account: .thisMac), [])
        XCTAssertEqual(send("радуга!", "Warp", account: .thisMac), [.vocabAdd(term: "Warp")])
    }

    func testRewritingAConstructionDoesNotTeachIndividualWords() {
        for _ in 0..<6 {
            XCTAssertEqual(send("Пришли мне отчёт по проекту", "Пришли мне краткую сводку по проекту", account: .thisMac), [])
        }
    }

    func testRewrittenRequestWithSimilarTermsIsSkipped() {
        for _ in 0..<5 {
            XCTAssertEqual(send("Открой клодкод и проверь супер бейс на наличие ошибок",
                                "Давай попросим Claude Code разобраться с ошибками в Supabase", account: .thisMac), [])
        }
    }

    func testAnAmbiguousRepeatedWordCanStillBeEditedBeforeSending() {
        let context = AdaptiveEditDiff.Context(before: [], after: [])
        let pasted = "Сверь копию копию перед печатью"
        let field = "Сверь копию перед печатью"
        XCTAssertNotNil(AdaptiveEditDiff.diff(pasted: pasted, field: field, context: context))
        XCTAssertNil(AdaptiveEditDiff.diff(pasted: pasted, field: field, context: context, forLearning: true))
    }

    func testLongDeletedPassageDoesNotTeachItsShortFragments() {
        for _ in 0..<3 {
            XCTAssertEqual(send("Оставь рисунок. Потом, возможно, придётся сделать ещё один вариант обложки.", "Оставь рисунок."), [])
        }
    }

    func testChangedTermsCannotBorrowWordsFromTheOlderDraft() throws {
        let take = AdaptiveTake(pasted: "клодкод", raw: "клодкод", mode: .fast, translated: false,
                                firedReplacements: [], firedFillers: [], speechAccount: .thisMac)
        let context = try XCTUnwrap(AdaptiveEditDiff.exactPlaces(pasted: take.pasted,
            field: "Открой клодкод завтра").first?.context)
        let observation = AdaptiveDictationRules.observe(take: take, field: "Открой Claude Code завтра",
            context: context, lists: lists, lexicon: lexicon)
        XCTAssertEqual(observation.candidates.map(\.suggestion), [.vocabAdd(term: "Claude Code")])
        let ambiguous = AdaptiveDictationRules.observe(take: take, field: "Проверь Claude Code завтра",
            context: context, lists: lists, lexicon: lexicon)
        XCTAssertTrue(ambiguous.candidates.isEmpty)
    }

    func testAnOrdinaryWordHeardForAForeignNameIsATerm() {
        send("Курсор снова завис", "Cursor снова завис")
        XCTAssertEqual(send("Курсор не видит правила", "Cursor не видит правила"), [.vocabAdd(term: "Cursor")])
    }

    func testAOneWordTakeFixedAsAWholeCounts() {
        send("Вайтап.", "whytap")
        XCTAssertEqual(send("Вайтап", "whytap"), [.vocabAdd(term: "whytap")])
    }

    func testSpelledLettersAreTheAbbreviationAlsoAtTheEdgeOfATake() {
        send("Эл эл эм отвечает долго", "LLM отвечает долго")
        XCTAssertEqual(send("Запрос уходит в эл эл эм", "Запрос уходит в LLM"), [.vocabAdd(term: "LLM")])
    }

    func testLocalSpeechUsesVocabBeforeReplaceEvenAfterRetry() {
        let take = DropTake()
        take.begin(mode: .fast, route: FeatureRoute(account: .thisMac, model: "parakeet"))
        take.pendingRetry = .audio(Data([1]), app: nil, pid: nil)
        take.retryInFlight = true
        take.finishRetry(generation: take.generation, phase: .idle)
        XCTAssertEqual(send("Вайтап", "Whytap", account: take.route?.account), [])
        XCTAssertEqual(send("Вайтап", "Whytap", account: take.route?.account), [.vocabAdd(term: "Whytap")])
    }

    func testLocalShortTermsAndMissingRoutesCannotOfferVocab() {
        for _ in 0..<4 {
            XCTAssertEqual(send("Эй ай", "AI", account: .thisMac), [])
            XCTAssertEqual(send("Вайтап", "Whytap", account: nil), [])
        }
        XCTAssertEqual(send("Эй ай", "AI", account: .soniox), [])
        XCTAssertEqual(send("Эй ай", "AI", account: .soniox), [.vocabAdd(term: "AI")])
    }

    func testFullSavedListTakesPrecedenceOverSpareProviderBudget() {
        lists.vocabulary = (0..<VocabularyCache.maxTermCount).map { "t" + String($0) }
        XCTAssertTrue(VocabularyBudget.accepts("Whytap", appendedTo: lists.vocabulary, on: .soniox))
        XCTAssertEqual(send("Вайтап", "Whytap", account: .soniox), [])
        for _ in 0..<3 {
            guard case .vocabFull(term: "Whytap", _)? = send("Вайтап", "Whytap", account: .soniox).first else {
                return XCTFail("A full list must not bypass Vocab")
            }
        }
    }

    // MARK: - Replace when Vocab did not help

    func testReplaceComesOnlyAfterVocabFailedThreeTimes() {
        lists.vocabulary = ["Whytap"]
        send("Открой вайтап сейчас", "Открой Whytap сейчас")
        XCTAssertEqual(send("Закрой вайтап и подожди", "Закрой Whytap и подожди"), [])
        XCTAssertEqual(send("Где лежит вайтап", "Где лежит Whytap"), [rule("вайтап", "Whytap")])
    }

    func testReplaceCountsEachHeardFormSeparatelyEvenWithTheSameVocabTerm() {
        lists.vocabulary = ["Claude"]
        XCTAssertEqual(send("Запусти клод сейчас", "Запусти Claude сейчас"), [])
        XCTAssertEqual(send("Отдай клоду задачу", "Отдай Claude задачу"), [])
        XCTAssertEqual(send("Открой клод снова", "Открой Claude снова"), [])
        XCTAssertEqual(send("Попроси клод проверить", "Попроси Claude проверить"), [rule("клод", "Claude")])
    }

    func testAnotherFormOfAnAcceptedRuleAlsoNeedsItsOwnRepeats() {
        lists.vocabulary = ["Claude"]
        lists.replacements = [DropReplacement(heard: "клод", wanted: "Claude")]
        for _ in 0..<2 { XCTAssertEqual(send("Отдай клоду задачу", "Отдай Claude задачу"), []) }
        XCTAssertEqual(send("Отдай клоду задачу", "Отдай Claude задачу"), [rule("клоду", "Claude")])
    }

    func testUnchangedUsesNeitherCountForNorAgainstARepeatedPair() {
        lists.vocabulary = ["Codex"]
        for _ in 0..<2 {
            XCTAssertEqual(send("Пусть кодекс проверит код", "Пусть Codex проверит код", sameDay: true), [])
            XCTAssertEqual(send("Трудовой кодекс это разрешает", "Трудовой кодекс это разрешает", sameDay: true), [])
        }
        XCTAssertEqual(send("кодекс", "Codex", sameDay: true), [rule("кодекс", "Codex")])
    }

    func testAWordCutNextToAFixIsNotPartOfTheRule() {
        lists.vocabulary = ["Whytap"]
        send("Открой вот вайтап сейчас", "Открой Whytap сейчас")
        send("Закрой вот вайтап сейчас", "Закрой Whytap сейчас")
        XCTAssertTrue(send("Где вот вайтап лежит", "Где Whytap лежит").contains(rule("вайтап", "Whytap")))
        XCTAssertFalse(send("Там вот вайтап лежит", "Там Whytap лежит").contains(rule("вот вайтап", "Whytap")))
    }

    // MARK: - Filler

    func testAFillerBetweenPausesIsOfferedAfterTwoCutsInAnyLanguage() {
        let takes = [
            ("короче", "Короче, я приду завтра", "Я приду завтра", "Завтра, короче, едем проверить", "Завтра, едем проверить"),
            ("you know", "You know, we need a page", "We need a page", "It is, you know, ready now", "It is ready now"),
            ("du coup", "Du coup, on part demain", "On part demain", "Il a, du coup, tout changé", "Il a tout changé"),
        ]
        for (term, pasted, sent, pastedAgain, sentAgain) in takes {
            XCTAssertEqual(send(pasted, sent), [], term)
            XCTAssertEqual(send(pastedAgain, sentAgain), [.fillerAdd(term: term, setOff: true)], term)
        }
    }

    /// Whytap does not judge the word: what the user deletes twice is offered.
    func testAnyWordTheUserDeletesTwiceIsOffered() {
        XCTAssertEqual(send("Das ist halt so gewollt", "Das ist so gewollt"), [])
        XCTAssertEqual(send("Wir machen das halt morgen früh", "Wir machen das morgen früh"),
                       [.fillerAdd(term: "halt", setOff: false)])
    }

    /// Learned between pauses, then deleted inside sentences too.
    func testAFillerCutBetweenPausesCanLaterGoEverywhere() {
        lists.betweenPauses = ["типа"]
        for _ in 0..<3 { XCTAssertEqual(send("Это, типа, уже готово", "Это уже готово"), []) }
        send("Я типа приду завтра", "Я приду завтра")
        XCTAssertEqual(send("Скажи типа привет всем", "Скажи привет всем"), [.fillerAdd(term: "типа", setOff: false)])
    }

    func testFullFillerListOnlyAllowsWideningAnExistingRule() {
        lists.fillers = (1..<FillerTermsStore.maxTermCount).map { "f" + String($0) }
        lists.betweenPauses = ["типа"]
        for _ in 0..<2 {
            XCTAssertEqual(send("Das ist halt so gewollt", "Das ist so gewollt"), [])
            XCTAssertEqual(send("Готово. Спасибо за просмотр!", "Готово."), [])
        }
        send("Я типа приду завтра", "Я приду завтра")
        XCTAssertEqual(send("Скажи типа привет всем", "Скажи привет всем"), [.fillerAdd(term: "типа", setOff: false)])
    }

    func testSeveralFillersInARowCountOneByOne() {
        send("Ну, короче, я приду завтра", "Я приду завтра")
        let offered = send("Слушай, короче, идём дальше", "Идём дальше")
        XCTAssertEqual(offered, [.fillerAdd(term: "короче", setOff: true)])
    }

    /// "Смотри логи" says nothing about ", смотри,".
    func testUsingAWordInItsMeaningDoesNotProtectTheFiller() {
        for _ in 0..<4 { send("Смотри логи каждый день", "Смотри логи каждый час") }
        send("Смотри, мы приступаем", "Мы приступаем")
        XCTAssertEqual(send("Так, смотри, вот план", "Так, вот план"), [.fillerAdd(term: "смотри", setOff: true)])
    }

    // MARK: - Cutting

    func testAFillerIsCutOnlyBetweenPauses() {
        let cases = [
            ("Короче, мы едем проверить", "Мы едем проверить"),
            ("Завтра, короче, едем проверить", "Завтра, едем проверить"),
            ("Пора закончить отчёт, короче.", "Пора закончить отчёт."),
            ("Готово. Короче, идём дальше", "Готово. Идём дальше"),
            ("Ну, короче, я приду", "Я приду"),
            ("Сделай этот текст короче", "Сделай этот текст короче"),
            ("Надо короче и проще", "Надо короче и проще"),
            ("Короче.", "Короче."),
            ("Запусти `echo a, короче, b`", "Запусти `echo a, короче, b`"),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(AdaptiveFillerFilter.apply(text, removing: ["короче", "ну"]), expected)
        }
    }

    func testTheFillerListLeavesNoCommaBeforeTheEndOfASentence() {
        XCTAssertEqual(DropFillerFilter.apply("Закончить отчёт, короче.", removing: ["короче"]), "Закончить отчёт.")
    }

    func testAMadeUpClosingSentenceIsOfferedWhole() {
        send("Проверь сборку. Спасибо за просмотр!", "Проверь сборку.")
        XCTAssertEqual(send("Удали старую ветку. Спасибо за просмотр!", "Удали старую ветку."),
                       [.fillerAdd(term: "спасибо за просмотр", setOff: false)])
    }

    /// No list of protected words: what the user normally keeps is known
    /// from the takes they edited before.
    func testAWordTheUserNormallyKeepsIsNotAFillerInAnyLanguage() {
        let words = [
            ("не", "Это не нужно менять", "Это не надо менять", "Я не думаю об этом", "Я думаю об этом"),
            ("nicht", "Das ist nicht der Plan", "Das ist nicht mein Plan", "Ich gehe nicht nach Hause", "Ich gehe nach Hause"),
            ("завтра", "Встреча завтра утром", "Созвон завтра утром", "Позвони маме завтра вечером", "Позвони маме вечером"),
        ]
        for (word, kept, keptEdited, cut, cutSent) in words {
            send(kept, keptEdited)
            for _ in 0..<2 { XCTAssertEqual(send(cut, cutSent), [], word) }
        }
    }

    func testTakesTheUserDidNotEditSayNothingAboutFillers() {
        for _ in 0..<5 { send("Это, типа, уже готово", "Это, типа, уже готово") }
        send("Типа, я приду завтра", "Я приду завтра")
        XCTAssertEqual(send("Скажи, типа, привет всем", "Скажи привет всем"), [.fillerAdd(term: "типа", setOff: true)])
    }

    func testARepeatedWordIsAStutterNotAFiller() {
        for _ in 0..<8 { XCTAssertEqual(send("Нажми сюда сюда быстро", "Нажми сюда быстро"), []) }
    }

    func testACutFillerTypedBackTwiceOffersToStopCuttingIt() {
        lists.fillers = ["типа"]
        send("Я приду завтра", "Типа я приду завтра", raw: "типа я приду завтра", cut: ["типа"])
        XCTAssertEqual(send("Скажи привет", "Скажи типа привет", raw: "скажи типа привет", cut: ["типа"]),
                       [.fillerRemove(term: "типа")])
    }

    // MARK: - The user changed the message, not the hearing

    func testMovingAWordOrPhraseDoesNotTeachFiller() {
        let moves = [
            ("Пришли, пожалуйста, рисунок утром", "Пришли рисунок утром, пожалуйста"),
            ("Я хочу завтра вместе с командой обсудить проект", "Я хочу завтра обсудить проект вместе с командой"),
        ]
        for (before, after) in moves {
            for _ in 0..<3 { XCTAssertEqual(send(before, after), []) }
        }
    }

    func testASingleSharedConjunctionDoesNotAnchorARewrittenMessage() {
        for _ in 0..<6 {
            XCTAssertEqual(send("Запусти клод и открой отчёт", "Claude и новый логотип готовы"), [])
        }
    }

    func testNumbersAndWholeRewritesTeachNothing() {
        let edits = [
            ("Созвон в 15 часов", "Созвон в 16 часов"),
            ("Собери релиз 2.3.4 сегодня", "Собери релиз 2.3.5 сегодня"),
            ("Собери релиз", "Отложи встречу"),
        ]
        for (pasted, sent) in edits {
            for _ in 0..<8 { XCTAssertEqual(send(pasted, sent), [], "\(pasted) → \(sent)") }
        }
    }

    func testARepeatedWordEditNeedsNoVerdictOnMeaningGrammarOrSpelling() {
        for (from, to) in [("Включи", "Выключи"), ("Пете", "Мите"), ("Сделай", "Сделайте"), ("Проверь", "Порверь")] {
            XCTAssertEqual(send(from, to), [])
            XCTAssertEqual(send(from, to), [.vocabAdd(term: to)])
        }
    }

    func testUndoingAReplacementTwiceOffersToRemoveIt() {
        let fired = DropReplacement(heard: "кодекс", wanted: "Codex")
        lists.replacements = [fired]
        send("Открой трудовой Codex", "Открой трудовой кодекс", raw: "Открой трудовой кодекс", fired: [fired])
        XCTAssertEqual(send("Это налоговый Codex", "Это налоговый кодекс", raw: "Это налоговый кодекс", fired: [fired]),
                       [.replaceRemove(fired)])
    }

    // MARK: - The ledger

    func testFixesOlderThanTheWindowDoNotAddUp() {
        send("Позвони клоду", "Позвони Claude")
        day += AdaptiveDictationLedger.windowDays
        XCTAssertEqual(send("Позвони клоду", "Позвони Claude"), [])
    }

    func testOneTakeCountsOnce() {
        XCTAssertEqual(send("Отдай клоду и клоду тоже отчёт", "Отдай Claude и Claude тоже отчёт"), [])
    }

    func testADeclinedSuggestionIsNeverOfferedAgain() {
        let candidate = AdaptiveCandidate(suggestion: .vocabAdd(term: "Claude"), bar: .vocab, countKey: "fix|claude")
        AdaptiveDictationLedger(defaults: defaults).decline(candidate)
        for _ in 0..<5 { XCTAssertEqual(send("Позвони клоду", "Позвони Claude"), []) }
    }

    func testDraftEraCountersAreIgnoredButExplicitDeclinesSurvive() throws {
        let candidate = AdaptiveCandidate(suggestion: .vocabAdd(term: "Claude"), bar: .vocab, countKey: "fix|claude")
        AdaptiveDictationLedger(defaults: defaults).decline(candidate)
        send("Вайтап", "whytap")
        let key = AdaptiveDictationLedger.key
        let data = try XCTUnwrap(defaults.data(forKey: key))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(legacy.removeValue(forKey: "submittedOnly"))
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: key)
        XCTAssertEqual(send("Вайтап", "whytap"), [])
        XCTAssertEqual(send("Вайтап", "whytap"), [.vocabAdd(term: "whytap")])
        for _ in 0..<3 { XCTAssertEqual(send("Позвони клоду", "Позвони Claude"), []) }
    }

    func testTheLedgerKeepsNoWords() throws {
        send("Позвони клоду завтра", "Позвони Claude завтра")
        send("Типа я приду", "Я приду")
        let data = try XCTUnwrap(defaults.data(forKey: AdaptiveDictationLedger.key))
        let text = String(decoding: data, as: UTF8.self).lowercased()
        for word in ["клод", "claude", "типа", "позвони"] { XCTAssertFalse(text.contains(word), word) }
    }
}
