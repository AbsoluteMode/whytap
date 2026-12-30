import Foundation
import WhytapShotText
import WhytapCaseKit

/// A line and its word boxes in the same bottom-left document coordinates
/// as Shot. The model can identify a concept from the transcript and point
/// to precise words without having to estimate any screen coordinates.
struct AgentShotLine {
    struct Word {
        let term: String
        let rect: CGRect?
    }
    let id: Int
    let text: String
    let rect: CGRect
    let words: [Word]

    init(id: Int, text: String, rect: CGRect, bounds: (Range<String.Index>) -> CGRect?) {
        self.id = id
        self.text = text
        self.rect = rect
        words = Self.terms(text).map { Word(term: $0.0, rect: bounds($0.1)) }
    }

    static func terms(_ text: String) -> [(String, Range<String.Index>)] {
        ShotRecognition.ranges(text).map { range in
            (text[range].folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX")), range)
        }
    }

    static func recognize(_ source: AgentShotSource) async throws -> [Self] {
        let image = try ScreenshotTextDetector.recognitionImage(source.image)
        try Task.checkCancellation()
        let rows: [ShotRecognition]
        do { rows = try ShotRecognition.recognize(image) }
        catch {
            try Task.checkCancellation()
            rows = try await AgentShotRecognition.isolated(image)
        }
        return try map(rows, to: source)
    }

    static func map(_ rows: [ShotRecognition], to source: AgentShotSource) throws -> [Self] {
        let scale = CGAffineTransform(scaleX: source.size.width, y: source.size.height)
        var result: [Self] = []
        for row in rows {
            try Task.checkCancellation()
            let box = row.line.applying(scale).intersection(source.bounds)
            guard !box.isNull, !box.isEmpty, !row.text.isEmpty else { continue }
            var boxes = row.words.makeIterator()
            result.append(Self(id: result.count + 1, text: row.text, rect: box) { _ in
                guard let normalized = boxes.next() ?? nil else { return nil }
                let rect = normalized.applying(scale).intersection(source.bounds)
                return rect.isNull || rect.isEmpty ? nil : rect
            })
        }
        return result
    }

    /// Only a unique full word sequence is eligible. One rectangle per
    /// wrapped line keeps unrelated words outside the marked phrase.
    static func match(_ phrase: String, in lines: [Self]) throws -> [CGRect] {
        let needle = terms(phrase).map(\.0)
        guard !needle.isEmpty, needle.count <= 100 else { throw AgentWorkError.invalid }
        let all = lines.flatMap { line in line.words.map { (line: line, word: $0) } }
        var match: Int?
        for index in all.indices where all[index].word.term == needle[0] && index + needle.count <= all.count {
            guard needle.indices.allSatisfy({ all[index + $0].word.term == needle[$0] }) else { continue }
            if match != nil {
                throw AgentWorkError.issue("ambiguous_text", "This phrase occurs more than once. Specify lines as well or ask which occurrence.")
            }
            match = index
        }
        guard let start = match else {
            throw AgentWorkError.issue("text_not_found", "No exact match. Inspect the actual text and use its line numbers or ask. Nothing was marked.")
        }
        var result: [CGRect] = []
        var i = start
        while i < start + needle.count {
            let line = all[i].line
            let end = all[i..<(start + needle.count)].prefix { $0.line.id == line.id }.endIndex
            if end - i == line.words.count {
                result.append(line.rect)
            } else {
                let rects = all[i..<end].compactMap(\.word.rect)
                guard rects.count == end - i else {
                    throw AgentWorkError.issue("word_bounds", "Exact word positions are unavailable. Inspect the image before using coordinates.")
                }
                result.append(rects.reduce(.null) { $0.union($1) })
            }
            i = end
        }
        return result
    }
}

extension AgentShotSource {
    /// Top-left normalized coordinates refer to the original, never the
    /// last crop or a model's scaled version of the image.
    func box(_ rect: CGRect) -> AppControlValue {
        let values = [rect.minX / size.width, 1 - rect.maxY / size.height, rect.width / size.width, rect.height / size.height]
        return .array(values.map { .int(Int(($0 * 1000).rounded())) })
    }

    func point(_ value: AppControlValue?) throws -> CGPoint {
        guard let numbers = value?.array, numbers.count == 2,
              let x = numbers[0].int, let y = numbers[1].int, (0...1000).contains(x), (0...1000).contains(y) else {
            throw AgentWorkError.invalid
        }
        return CGPoint(x: CGFloat(x) * size.width / 1000, y: CGFloat(1000 - y) * size.height / 1000)
    }

    func region(_ value: AppControlValue?) throws -> CGRect {
        guard let numbers = value?.array?.compactMap(\.int), numbers.count == 4, value?.array?.count == 4,
              numbers.allSatisfy({ (0...1000).contains($0) }), numbers[2] > 0, numbers[3] > 0,
              numbers[0] + numbers[2] <= 1000, numbers[1] + numbers[3] <= 1000 else { throw AgentWorkError.invalid }
        return CGRect(x: CGFloat(numbers[0]) * size.width / 1000,
                      y: CGFloat(1000 - numbers[1] - numbers[3]) * size.height / 1000,
                      width: CGFloat(numbers[2]) * size.width / 1000,
                      height: CGFloat(numbers[3]) * size.height / 1000)
    }
}
