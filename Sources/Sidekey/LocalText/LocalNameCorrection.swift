import Foundation

/// Resolve an explicit spoken replacement before asking for a cleanup. Only
/// the corrected slot changes. The model still cannot replace arbitrary names.
// WHY: .project-docs/decisions/2026-12-15-local-text.md
enum LocalNameCorrection {
    // Limit the repair to adjacent, capitalized names separated by a cue.
    // No sentence, predicate, number or negation may occur inside the cue.
    private static let repair = try? NSRegularExpression(pattern: #"""
        (?x)
        (?<![\p{L}\d'-])
        (?<old>[А-ЯЁ][а-яё]+)
        (?<predicate>\h+дела)?
        (?<stop>[?,.!…]?)\h+
        (?<cue>(?i:(?:ой[\h,]+)?(?:то\h+есть|вернее|точнее|я\h+имею\h+в\h+виду|поправлюсь)))
        [\h,]+(?:(?i:ну|это)[\h,]+)?
        (?:(?<prep>у|с|со|в|к|ко|для|от|о|об|про|на)\h+)?
        (?<new>[А-ЯЁ][а-яё]+)
        (?<echo>\h+как)?
        (?<end>[?,.!…]?)(?=\h|\n|$)
        """#)

    static func apply(_ text: String) -> String {
        guard let repair else { return text }
        let source = text as NSString
        let matches = repair.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            func field(_ name: String) -> String {
                let range = match.range(withName: name)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            let old = field("old")
            let name = field("new")
            let end = field("end")
            let stop = field("stop")
            let prep = field("prep")
            let prefix = source.substring(to: match.range.location)
            let tail = source.substring(from: NSMaxRange(match.range))
            let previous = prefix.split(whereSeparator: \.isWhitespace).last?.lowercased()
            let echoed = !field("echo").isEmpty
            // A longer clause or another person alongside the first one
            // is not evidence that the speaker withdrew the first name.
            let excluded = ["Да", "Нет", "Не", "Но", "Как", "Что", "Это", "Когда", "Он", "Она", "Они", "Мы", "Вы"]
            guard old != name, !excluded.contains(old), !excluded.contains(name),
                  !end.isEmpty || tail.trimmingCharacters(in: .whitespaces).isEmpty,
                  !["и", "или", "либо", "не", "ни"].contains(previous ?? ""),
                  prep.isEmpty || previous == prep,
                  !echoed || (end == "?" && prefix.lowercased().contains("как ")),
                  stop != "?" || end != ",",
                  stop != "?" || end != "?" || echoed || field("cue").lowercased().hasPrefix("ой")
            else { continue }

            let emphatic = field("cue").lowercased() != "то есть"
            guard emphatic || !prep.isEmpty || echoed || stop == "," else { continue }
            let predicate = field("predicate")
            // The second comma can close a spoken aside before a time or
            // place. A comma introducing a dependent clause must remain.
            let closesAside = end == "," && stop == "," && !prep.isEmpty
                && tail.range(of: #"^\h+(?:в|во|к|на|после|до|перед)\h+"#, options: .regularExpression) != nil
            let punctuation = ["?", "!"].contains(stop) ? stop : (closesAside ? "" : end)
            var range = match.range
            var replacement = name + predicate + punctuation
            // When the speaker restarts a "как ...?" question with a
            // nominative subject, keep that case without guessing inflections.
            if echoed, prep.isEmpty, predicate.isEmpty,
               let possessive = prefix.range(of: #"(?i)(?<=\bкак )у (?:тебя|вас)\h+$"#,
                                             options: .regularExpression) {
                let start = NSRange(possessive, in: prefix).location
                range = NSRange(location: start, length: NSMaxRange(range) - start)
                replacement = "там " + name + punctuation
            }
            result.replaceCharacters(in: range, with: replacement)
        }
        return result as String
    }
}
