import Foundation

/// The comma network sees only one language at a time. A standalone Russian
/// conjunction can join text across names, digits and other script changes.
/// Work with gaps in the original line so a protected token is never rewritten.
enum Conjunctions {
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<=\h)(?:[аА]|[нН][оО])(?=[\s.,:;?!…]|\z)"#)
    private static let punctuation = Set(".,;:!?…")
    private static let quoteStarts = Set("«„“‘\"'([{")
    private static let quoteEnds = Set("»”\"")
    private static let closing = Set("»”’\"')]}`%‰₽$€+#")
    private static let letterHeads: Set<String> = [
        "буква", "букву", "буквы", "букве", "буквой", "букв", "звук", "звука", "слог", "слога", "литера", "литеру",
        "план", "плана", "плану", "планом", "плане", "пункт", "пункта", "пункту", "пункте", "пунктом",
        "вариант", "варианта", "варианте", "варианту", "вариантом", "группа", "группы", "группу", "группе",
        "класс", "класса", "классе", "классу", "тип", "типа", "маршрут", "маршрута", "станция",
        "корпус", "корпуса", "корпусе", "категория", "категории", "категорию", "кнопка", "кнопку", "кнопки",
        "витамин", "витамина", "витамине", "витамином", "оценка", "оценку", "оценкой", "раздел", "раздела",
        "точка", "точку", "точки", "точке", "уровень", "столбец", "номер", "таблица", "рисунок", "персонаж",
    ]
    private static let symbols = Set("=+-−*/≤≥<>≠≈×÷∈∉≡→∧∨^²³")
    private static let names: Set<String> = [
        "перед", "после", "союз", "союза", "союзом", "союзы", "союзов", "частица", "частицу", "частицы",
        "написание", "написании", "предлога", "предлог",
    ]
    private static let pronouns: Set<String> = ["я", "мы", "ты", "вы", "он", "она", "они", "оно", "это"]
    private static let nominal: Set<String> = [
        "одно", "одного", "одним", "единственное", "большое", "маленькое", "огромное", "важное", "малое", "крошечное",
        "никаких", "всяких", "лишних", "ваших", "твоих", "своих", "этих", "другие", "свои", "мои", "твои", "ваши",
        "много", "столько", "сколько", "несколько", "куча", "масса", "пара", "своё", "свое", "русское",
        "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять",
    ]

    /// A nil decision preserves the model's judgment. False can veto a new
    /// comma but never removes punctuation already present in the user's input.
    private static func decision(
        _ token: String, prior: String, before: String,
        next: String, after: String, ending: String
    ) -> Bool? {
        let word = token.lowercased()
        let left = String(prior.lowercased().drop(while: quoteStarts.contains))
        if names.contains(left) || ["и", "или", "либо"].contains(left) { return false }
        let subject = pronouns.contains(next)
        if ["слово", "слова", "слов", "словом", "словами", "выражение", "значит", "пишется", "произносится"].contains(
            left)
        {
            // Distinguish a literal mention ("слово но") from "взял слово, но ...".
            if next.isEmpty || before == "вместо" || next == "вместо"
                || (["и", "или"].contains(next) && (["а", "но"].contains(after) || after.count == 1))
                || (before.isEmpty && left == "слово")
            {
                return false
            }
            return nil
        }
        if word == "а" {
            // Distinguish labels, spelled letters and simple algebraic expressions.
            // The next completed word distinguishes a conjunction from
            // «петь а капелла». Do not commit the model's early comma.
            if next.isEmpty
                && [
                    "поют", "поём", "поем", "поёт", "поет", "петь", "пел", "пела",
                    "пою", "пели", "исполнили", "исполняют",
                ].contains(left)
            {
                return false
            }
            if left == "ну" || ["ля", "капелла", "капеллу", "капеллой"].contains(next) { return false }
            if left == "так" && before.isEmpty { return nil }
            if next == "до" && left == "от" { return false }
            if next == "б" && after == "в" { return false }
            if next == "не" && left.hasPrefix("букв") { return false }
            if next == "не"
                && ((after.count == 1 && !["с", "в", "к", "у", "я"].contains(after)) || after.hasSuffix("ет")
                    || after.hasSuffix("ит") || after.hasSuffix("ся"))
                && letterHeads.contains(left) && before != "не"
            {
                return false
            }
            if ["и", "или", "вместо"].contains(next) && (after.count == 1 || after == "но") { return false }
            if ["если", "пусть", "переменная"].contains(left) || next.first.map(symbols.contains) == true
                || (next == "с" && after == "б")
            {
                return false
            }
            if ["введи", "напиши", "укажи", "напечатай", "поставь"].contains(left) && next == "не" && after.count == 1 {
                return false
            }
            if ["где", "значение"].contains(left)
                && ["равно", "равна", "больше", "меньше", "равняется", "плюс", "минус", "это"].contains(next)
            {
                return false
            }
            // Uppercase А is commonly an index. Do not confuse it with an
            // uppercase sentence, or with a following lowercase conjunction.
            if token == "А" && (letterHeads.contains(left) || (!prior.upperCaseOnly && !subject)) { return false }
            if next == "а" || next == "но" { return false }
            if letterHeads.contains(left) && next != "не" && !subject && before != "не"
                && ![
                    "потом", "затем", "теперь", "также", "дальше", "уже", "если", "когда", "почему", "где", "то",
                    "вот", "как", "что", "кто", "ещё", "еще",
                ].contains(next)
            {
                if next.isEmpty || before.isEmpty || ["и", "или", "либо", "вместо"].contains(next)
                    || left.hasPrefix("букв") || left.hasPrefix("витамин")
                {
                    return false
                }
                return nil
            }
            if (next.isEmpty && !ending.contains("?")) || (left == "а" && prior != "А") { return nil }
        } else {
            // A substantive: "есть одно но", "без всяких но", "никаких но".
            let tail = next.isEmpty || ["и", "или", "которое", "которые", "которых"].contains(next)
            if left == "без" || (["есть", "бывает"].contains(left) && tail) { return false }
            if nominal.contains(left) && (tail || ["без", "нет"].contains(before)) { return false }
            if left == "одно" && !subject && next != "не"
                && (["", "только", "лишь", "ещё", "еще", "минимум", "есть", "меня", "него", "неё", "нас", "них"]
                    .contains(before)
                    || ["в", "на", "к", "о", "об", "по"].contains(next))
            {
                return false
            }
            if ["есть", "одно", "лишь", "только"].contains(before) && (left.hasSuffix("ое") || left.hasSuffix("ее"))
                && !subject && next != "не"
            {
                return false
            }
            if left == "но" { return nil }
            if next.isEmpty && before.isEmpty && !["да", "нет", "ладно", "хорошо"].contains(left)
                && !ending.contains("…") && !ending.contains("...")
            {
                return nil
            }
        }
        if ["в", "к", "из", "от", "про", "об", "до", "пред", "под", "по", "на", "с", "у", "для", "о"].contains(left) {
            return nil
        }
        return true
    }

    static func apply(to block: TextBlock, protected: Set<String>, edits: inout [Change]) {
        guard candidate.has(block.value) else { return }
        let parts = block.tokens(Pattern.groups)
        var added = Set(edits.map(\.range.location))
        var blocked = Set<Int>()
        func sameLine(_ i: Int) -> Bool {
            guard i > 0, i < parts.count else { return false }
            return block.part(parts[i - 1].end, parts[i].start).allSatisfy { $0.isWhitespace && !$0.isNewline }
        }
        func neighbor(_ i: Int) -> String {
            parts[i].low.withoutSuffix(from: punctuation)
        }
        for i in parts.indices where i > 0 {
            let t = parts[i]
            guard t.text.utf8.count <= 20 else { continue }
            let fragment = t.text.withoutSuffix(from: quoteEnds)
            let key = fragment.withoutSuffix(from: punctuation)
            let low = key.lowercased()
            if fragment != t.text && key == fragment { continue }
            guard low == "а" || low == "но", !protected.contains(low),
                block.free(t.range), sameLine(i)
            else { continue }
            let previous = parts[i - 1]
            guard let tail = previous.text.last,
                tail.isLetter || tail.isNumber || closing.contains(tail)
            else { continue }
            // A closing quote may also close a whole sentence or a line of dialogue.
            if closing.contains(tail), let last = previous.text.withoutSuffix(from: closing).last,
                punctuation.contains(last)
            {
                continue
            }
            let before = sameLine(i - 1) ? neighbor(i - 2) : ""
            let next = sameLine(i + 1) && (key == t.text || t.text == key + ",") ? neighbor(i + 1) : ""
            let after = !next.isEmpty && sameLine(i + 2) ? neighbor(i + 2) : ""
            let gap = previous.end
            guard
                let insert = decision(
                    key, prior: previous.text, before: before, next: next, after: after,
                    ending: String(t.text.dropFirst(key.count)))
            else { continue }
            if !insert {
                blocked.insert(gap)
            } else if added.insert(gap).inserted {
                // Use the same single-space convention as spacing() on an
                // existing comma. Never collapse nonbreaking spaces.
                let span = block.part(gap, t.start)
                let plain = span.allSatisfy { $0 == " " || $0 == "\t" }
                let range = NSRange(location: gap, length: plain ? t.start - gap : 0)
                edits.append(Change(range, plain ? ", " : ","))
            }
        }
        if !blocked.isEmpty { edits.removeAll { blocked.contains($0.range.location) } }
    }
}
