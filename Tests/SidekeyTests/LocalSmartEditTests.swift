import XCTest
@testable import Sidekey

final class LocalSmartEditTests: XCTestCase {
    func testSpokenNameRepairChangesOnlyOneSlot() {
        for (raw, expected) in [
            ("Слушай, как поездка? Как там Вера? Ой, то есть Соня как?",
             "Слушай, как поездка? Как там Соня?"),
            ("Здравствуй! Как у вас Фёдор? Ой, точнее, это, Артём как?",
             "Здравствуй! Как там Артём?"),
            ("Ты как? Как у Олега дела? То есть у Игоря.",
             "Ты как? Как у Игоря дела?"),
            ("Я говорил с Васей, ой, то есть с Петей, в 15:30.",
             "Я говорил с Петей в 15:30."),
            ("Передай Инне, вернее, Полине, что я не приеду.",
             "Передай Полине, что я не приеду."),
            ("Встреча у Веры, точнее у Юли.\nСпросишь Ивана, точнее Петра?",
             "Встреча у Юли.\nСпросишь Петра?"),
        ] {
            let edit = LocalSmartEdit(raw)
            XCTAssertEqual(edit.input, expected)
            let accepted = edit.checked(expected)
            XCTAssertEqual(accepted.output.text, expected)
            XCTAssertTrue(accepted.output.usedEditor)
            XCTAssertEqual(accepted.verdict, .edited)
            // Omitting the greeting or answering must never undo the correction.
            let rejected = edit.checked("Да, всё хорошо.")
            XCTAssertEqual(rejected.output.text, expected)
            XCTAssertEqual(rejected.verdict, .repairOnly)
        }
    }

    func testNoImpliedCorrectionAndNoLostSecondSubject() {
        for raw in [
            "Как там Оля? Как там Даша?",
            "Что скажешь об Андрее? А как у Ольги дела?",
            "Петя, ты видел Ирину? То есть она уже приехала?",
            "Как у Миши дела? То есть у Миши и Гали?",
            "Будут Нина и Маша, то есть Катя и Вера тоже придут?",
            "Ты про Илью или Федю? То есть про Ивана?",
            "С Петром? То есть у Ирины.",
            "Я не про Лизу. То есть завтра у Светы?",
            "Игорь? То есть Павел?",
            "Ну, как это? Сработало?",
            "Ты придёшь? Что принести?",
        ] {
            let edit = LocalSmartEdit(raw)
            XCTAssertEqual(edit.input, raw)
            XCTAssertEqual(edit.checked(raw).verdict, .unchanged)
        }
    }

    func testRejectsLostAddressesQuestionsNamesAndNumbers() {
        for (raw, abridged) in [
            ("Дим, как работа? Как там мама?", "Как работа? Как там мама?"),
            ("Кто идёт? Ну, а дети пойдут?", "Кто идёт?"),
            ("А что читаете? То есть какой роман советует Дима?", "А что читаете?"),
            ("Поговорим? Ну, может перенесём?", "Поговорим?"),
            ("Какие новости? То есть какие планы на 2027 год?", "Какие новости?"),
            ("Ты как? Как у Олега дела?", "Ты как? Как у Игоря дела?"),
            ("Не передавай Юле 15 200 рублей.", "Передавай Юле 15 200 рублей."),
            ("Не передавай Юле 15 200 рублей.", "Не передавай Юле 15 000 рублей."),
            ("Не отправляй письмо Кате.", "Хорошо, не отправлю."),
        ] {
            let selection = LocalSmartEdit(raw).checked(abridged)
            XCTAssertEqual(selection.output.text, raw)
            XCTAssertFalse(selection.output.usedEditor)
            XCTAssertEqual(selection.verdict, .rejected)
        }
    }
}
