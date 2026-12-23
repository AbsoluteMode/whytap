#if WHYTAP_OWNER_DROP_JOURNAL
import CryptoKit
import Foundation

/// A verified Drop owns only the span between unchanged neighbours. Neither
/// neighbour is kept as text, even when the Drop replaced a selection.
/// WHY: docs/decisions/2026-12-23-owner-drop-pairs.md
struct OwnerDropDraft {
    private struct Edge {
        let length: Int
        let digest: SHA256.Digest

        init(_ text: String) {
            length = text.utf16.count
            digest = SHA256.hash(data: Data(text.utf8))
        }

        func matches(_ text: String) -> Bool {
            digest == SHA256.hash(data: Data(text.utf8))
        }
    }

    private let left: Edge
    private let right: Edge
    let before: String
    private(set) var latest: String
    private var signal: (trigger: String, time: TimeInterval)?
    private var cleared: TimeInterval?
    var settling: Bool { signal != nil || cleared != nil }

    /// The button may take focus before the editor clears. A count alone
    /// can keep this candidate alive, but cannot supply any new text.
    mutating func buttonLostFocus(count: Int, clicked: Bool, at now: TimeInterval) -> Result {
        if count == 0, clicked || signal?.trigger == "sendButton" {
            return observe("", at: now, trigger: clicked ? "sendButton" : nil)
        }
        guard cleared == nil, count == left.length + latest.utf16.count + right.length else { return .discard }
        if clicked { signal = ("sendButton", now) }
        guard let signal, signal.trigger == "sendButton", now - signal.time <= 1.5 else { return .discard }
        return .observing
    }

    func canAppend(at offset: Int, in value: String) -> Bool {
        guard !settling, offset == value.utf16.count - right.length,
              let current = fragment(in: value) else { return false }
        return current.utf8.elementsEqual(latest.utf8)
    }

    init?(text: String, range: NSRange, value: String, continuing prior: Self? = nil) {
        guard !text.isEmpty, let slice = Range(range, in: value),
              value[slice].utf8.elementsEqual(text.utf8) else { return nil }
        // A second independent take at the end of this same draft joins the
        // baseline. A verified voice replacement supersedes its old baseline.
        if let prior, !prior.settling, range.location > prior.left.length,
           NSMaxRange(range) == value.utf16.count - prior.right.length,
           let current = prior.fragment(in: value),
           current.utf8.elementsEqual((prior.latest + text).utf8) {
            left = prior.left
            right = prior.right
            before = prior.before + text
            latest = current
        } else {
            left = Edge(String(value[..<slice.lowerBound]))
            right = Edge(String(value[slice.upperBound...]))
            before = text
            latest = text
        }
    }

    private func fragment(in value: String) -> String? {
        let n = value.utf16.count - left.length - right.length
        guard n > 0, let slice = Range(NSRange(location: left.length, length: n), in: value),
              left.matches(String(value[..<slice.lowerBound])),
              right.matches(String(value[slice.upperBound...])) else { return nil }
        return String(value[slice])
    }

    enum Result: Equatable {
        case observing
        case discard
        case submit(String)
    }

    /// AppKit may deliver the passive event just after AX reports an empty
    /// editor. Require two blank readings and a nearby explicit send gesture.
    mutating func observe(_ value: String, at now: TimeInterval, trigger: String? = nil) -> Result {
        if let old = signal, now - old.time > 1.5 { signal = nil }
        if value.isEmpty || value == "\n" {
            let first = cleared ?? now
            cleared = first
            if let trigger, signal == nil, now - first <= 0.12 { signal = (trigger, now) }
            guard now - first >= 0.08 else { return .observing }
            if let signal { return .submit(signal.trigger) }
            return now - first >= 0.12 ? .discard : .observing
        }
        // Never follow a cleared field into the next message.
        guard cleared == nil, let current = fragment(in: value) else { return .discard }
        if !current.utf8.elementsEqual(latest.utf8) { signal = nil }
        latest = current
        if let trigger { signal = (trigger, now) }
        return .observing
    }
}
#endif
