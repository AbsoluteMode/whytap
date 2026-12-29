import XCTest
@testable import Sidekey

final class RussianClausesTests: XCTestCase {
    // Small subset of the context-v1 role flags. These tests also run without the model.
    private let clauses = ClausePunctuation(roles: [
        "нажал": 130, "открыл": 130, "открылось": 518, "меню": 577, "зазвонил": 134, "телефон": 129,
        "купил": 130, "хлеб": 129, "принёс": 130, "погас": 134, "свет": 129, "ответил": 134,
        "пришёл": 134, "ушёл": 134, "позвал": 130, "пришло": 518, "сообщение": 513, "ушла": 262,
        "поторопись": 2048, "опоздаешь": 22, "напиши": 2048, "позвони": 2048, "молоко": 513,
        "покупает": 34, "продаёт": 34, "изделия": 1601, "открылись": 70, "окна": 577,
        "играли": 66, "смеялись": 70, "годы": 193, "дети": 1217, "началась": 262, "гроза": 1281,
        "территории": 321, "возникали": 70, "гибли": 70, "города": 577, "выбрала": 258,
        "поспеши": 2048, "скачайте": 2048, "оплати": 2048, "подтверди": 2048,
        "уйду": 14, "удалится": 38, "закроется": 38, "доступ": 129, "выберите": 2048, "выберу": 10,
        "опоздаю": 14, "потеряет": 34,
        "чашка": 1281, "упала": 262, "ударилась": 262, "дверь": 257, "пол": 385,
        "знаю": 10, "работал": 134, "спал": 134, "днём": 4096, "ночью": 4096,
    ])

    private func gaps(_ phrase: String, score: Float = 0) -> Set<Int> {
        clauses.confirmed(phrase.components(separatedBy: " "), scores: Array(repeating: score, count: 4))
    }

    func testWaitForIndependentActorOrInvertedPredicate() {
        XCTAssertEqual(gaps("Я позвал его и он ответил"), [3])
        XCTAssertEqual(gaps("Он покупает и продаёт изделия"), [])
        XCTAssertEqual(gaps("Я нажал кнопку и открылись окна"), [3])
        XCTAssertEqual(gaps("Я открыл чат и мне пришло сообщение"), [4])
        XCTAssertEqual(gaps("Я нажал «Пуск» и открылось меню"), [3])
        XCTAssertEqual(gaps("Я открыл дверь и тут же зазвонил телефон"), [5])
        for text in [
            "Я открыл дверь и тут же зазвонил", "Я открыл дверь и тут же зазвонил мой телефон",
            "Я купил хлеб и молоко", "Я нажал кнопку и открыл меню", "Я купил молоко и хлеб принёс",
            "Я нажал кнопку, и открылось меню", "Я нажал fn(x) и открылось меню",
        ] {
            XCTAssertEqual(gaps(text), [], text)
        }
    }

    func testInvertedSubjectCanBelongToBothPredicates() {
        for text in [
            "Играли и смеялись маленькие дети", "Долгие годы играли и смеялись наши дети",
            "Рядом на территории края возникали и гибли древние города",
        ] {
            XCTAssertTrue(gaps(text).isEmpty, text)
        }
        XCTAssertEqual(gaps("Он ушёл и смеялись маленькие дети"), [4])
        XCTAssertEqual(gaps("Я открыл дверь и началась сильная гроза"), [4])
    }

    func testRepeatedAlternativesAfterTheGoverningVerb() {
        XCTAssertEqual(gaps("Она выбрала или чай или кофе"), [2])
        XCTAssertEqual(gaps("Я куплю или хлеб или молоко"), [2])
        XCTAssertEqual(gaps("Мы купим или хлеб или молоко"), [2])
        XCTAssertTrue(gaps("Я купил хлеб или молоко").isEmpty)
    }

    func testSharedSubjectOfRepeatedAlternatives() {
        XCTAssertEqual(gaps("Они или работают или спят", score: 0.77), [2])
        XCTAssertEqual(gaps("Это или ошибка или совпадение", score: 0.85), [2])
        XCTAssertTrue(gaps("Они или работают или спят", score: 0.76).isEmpty)
        XCTAssertTrue(gaps("Он или она закажет сок или воду", score: 1).isEmpty)
        XCTAssertTrue(gaps("Они работают или спят?", score: 1).isEmpty)
        XCTAssertTrue(gaps("Они или работают, или спят", score: 1).isEmpty)
    }

    func testSingleWordAfterRepeatedAndNeedsStrongSupport() {
        XCTAssertEqual(gaps("Я позвал и брата и сестру", score: 0.90), [2])
        XCTAssertTrue(gaps("Я позвал и брата и сестру", score: 0.89).isEmpty)
        XCTAssertEqual(gaps("Я позвал и брата и сестру домой", score: 0.62), [3])
        XCTAssertTrue(gaps("Получился и смех и грех", score: 1).isEmpty)
        XCTAssertTrue(gaps("Он работал и днём и ночью", score: 1).isEmpty)
    }

    func testPrepositionalObjectIsNotAnInvertedSubject() {
        XCTAssertTrue(gaps("Чашка упала и ударилась об пол").isEmpty)
        XCTAssertTrue(gaps("Чашка упала и ударилась об дверь").isEmpty)
        XCTAssertEqual(gaps("Чашка упала и началась сильная гроза"), [4])
    }

    func testWaitForTheEndingOfAPoliteAlternative() {
        for text in [
            "Поспешите или я уйду", "Выберите вариант или я выберу", "Выберите вариант или я выберу сам?",
            "Оплатите счёт или подписку.", "Оплатите счёт или мы его оплатим позже?",
            "Поторопись или я ему", "Напиши ему или мы им", "Скачайте файл или мы его",
        ] {
            XCTAssertTrue(gaps(text, score: 1).isEmpty, text)
        }
        XCTAssertEqual(gaps("Поспешите или я уйду без вас."), [5])
        XCTAssertEqual(gaps("Скачайте файл или мы его удалим."), [4])
        XCTAssertEqual(gaps("Оплатите счёт или доступ закроется."), [3])
        XCTAssertEqual(gaps("Подтвердите запись или она удалится!"), [3])
        XCTAssertEqual(gaps("Выберите вариант или я выберу сам."), [4])
    }

    func testJustNowNeedsIndependentClauseEvidence() {
        XCTAssertEqual(gaps("Я только что нажал кнопку и открылось меню"), [3])
        XCTAssertEqual(gaps("Он только что пришёл и она ушла"), [3])
        for text in [
            "Я только что нажал кнопку и открыл меню", "Я только что купил хлеб и молоко",
            "Я только что нажал кнопку и тут же открыл меню",
            "Я знаю, что он только что пришёл и она ушла",
            "Я только что узнал что он пришёл и она ушла",
            "Он только что пришёл или она ушла?", "Он только что пришёл, и она ушла",
        ] {
            XCTAssertTrue(gaps(text, score: 1).isEmpty, text)
        }
    }

    func testNeedWithConsequenceWaitsForAnEndingAndANewPredicate() {
        XCTAssertEqual(gaps("Мне нужно идти или я опоздаю."), [3])
        XCTAssertEqual(gaps("Но нам пора уходить или мы опоздаем!"), [3])
        XCTAssertEqual(gaps("Ты должен помочь или он потеряет работу."), [4])
        XCTAssertEqual(gaps("Мне надо проверить доступ или я опоздаю."), [3])
        XCTAssertEqual(gaps("Хочу понять, пришёл ли он или она ушла"), [3])
        for text in [
            "Мне нужно идти или я опоздаю", "Мне нужно идти или я опоздаю?",
            "Мне нужно идти или остаться.", "Тебе надо позвонить или написать.",
            "Мы должны решить он пришёл или она ушла.", "Мне надо уйти или я ему.",
            "Нам нужно узнать, он пришёл или она ушла.", "Хочу уточнить он ушёл или она ушла.",
            "Я знаю, что мне нужно идти или я опоздаю.", "Мне нужно идти, или я опоздаю.",
        ] {
            XCTAssertTrue(gaps(text, score: 1).isEmpty, text)
        }
    }

    func testSharedConditionAndSettingSurviveHighScoresAndAnEarlierComma() {
        for text in [
            "Когда он пришёл, я работал и он спал", "Если он пришёл, я работал и она ушла",
            "Я знаю, что он пришёл и она ушла", "Вчера я работал и он спал",
            "Но в пятницу я работал и он спал", "Я работал и он спал?",
        ] {
            XCTAssertEqual(gaps(text, score: 1), [], text)
        }
    }

    func testAlternativeQuestionAndCommandWithConsequence() {
        for text in [
            "Поторопись или мы", "Напиши или позвони", "Он пришёл или она ушла?",
            "Он пришёл или она ушла", "Он пришёл или она уже", "Молоко или хлеб",
            "Он работал и днём и ночью", "И стар и млад",
        ] {
            XCTAssertEqual(gaps(text, score: 1), [], text)
        }
        XCTAssertEqual(gaps("Поторопись или мы опоздаем"), [3])
        XCTAssertEqual(gaps("Пора уходить или мы опоздаем"), [])
        XCTAssertEqual(gaps("Пора уходить или мы опоздаем?"), [])
        XCTAssertEqual(gaps("Пора уходить или мы опоздаем."), [3])
        XCTAssertEqual(gaps("Поторопись или опоздаешь"), [2])
        XCTAssertEqual(gaps("Я не знаю, пришёл ли он или она ушла"), [3])
        XCTAssertEqual(gaps("Или напиши или позвони"), [2])
        XCTAssertEqual(gaps("И ты и я"), [2])
        XCTAssertEqual(gaps("Я купил и хлеб и молоко"), [2])
    }
}
