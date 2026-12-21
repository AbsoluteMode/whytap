import Foundation

/// One bounded, process-local window per source. Never put these transient
/// event identifiers in a checkpoint or in the per-key marks.
struct CaseHistoryEvents: Sendable {
    private enum Form: Sendable { case event, response, custom }

    private struct Mirror: Sendable {
        let time: Date
        var forms: Set<Form>
        var hasID: Bool
    }

    private var recent = Set<Int>()
    private var previous = Set<Int>()
    private var mirrors: [Int: Mirror] = [:]

    // A rollout can be touched, replayed or replaced without a new message.
    // The record's own time is authoritative, even on first discovery.
    static func time(of record: [String: Any], source: CaseHistorySource) -> Date? {
        let value: Any?
        switch source {
        case .antigravity: value = record["created_at"] ?? record["timestamp"]
        case .cline, .roo: value = record["ts"] ?? record["timestamp"]
        default: value = record["timestamp"]
        }
        if let n = value as? NSNumber, n.doubleValue > 0,
           [.cursor, .vscode, .cline, .roo, .antigravity].contains(source) {
            let seconds = n.doubleValue >= 1e12 ? n.doubleValue / 1000 : n.doubleValue
            return Date(timeIntervalSince1970: seconds)
        }
        guard let timestamp = value as? String else { return nil }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains("."))
        return try? format.parse(timestamp)
    }

    mutating func insert(_ record: [String: Any], at time: Date, source: CaseHistorySource,
                         file: String, key: UUID, text: String) -> Bool {
        let payload = record["payload"] as? [String: Any]
        let message = record["message"] as? [String: Any]
        let kind: String
        switch payload?["type"] as? String {
        case "user_message": kind = "user"
        case "agent_message": kind = "assistant"
        case "message": kind = payload?["role"] as? String ?? "message"
        default: kind = source == .codex ? "output" : record["type"] as? String ?? "message"
        }
        let form: Form
        if record["type"] as? String == "event_msg" { form = .event }
        else if payload?["type"] as? String == "custom_tool_call_output" { form = .custom }
        else { form = .response }
        let id = payload?["call_id"] as? String ?? payload?["id"] as? String
            ?? record["uuid"] as? String ?? message?["id"] as? String
        let hasID = id?.isEmpty == false
        var token = Hasher()
        token.combine(key)
        token.combine(kind)
        if let id, hasID {
            token.combine(id)
        } else {
            token.combine(form)
            token.combine(time)
            token.combine(text)
        }
        let identifier = token.finalize()
        guard !recent.contains(identifier), !previous.contains(identifier) else { return false }
        if recent.count == 4096 {
            previous = recent
            recent = []
        }
        recent.insert(identifier)
        guard source == .codex else { return true }

        // Codex can write both event_msg and response_item for one action.
        // Without a shared ID, pair different forms only in this file with
        // equal output, close timestamps and the same key. Seeing a form
        // again at a new time starts a new event even with identical text.
        var body = text[...]
        if kind == "output", form != .event, let header = text.range(of: "Output:\n"),
           header.lowerBound == text.startIndex || text[..<header.lowerBound].last == "\n" {
            body = text[header.upperBound...]
        }
        var signature = Hasher()
        signature.combine(file)
        signature.combine(key)
        signature.combine(kind)
        if kind == "output" { signature.combine(body.trimmingCharacters(in: .whitespacesAndNewlines)) }
        else { signature.combine(body) }
        let pair = signature.finalize()
        if var other = mirrors[pair], !other.forms.contains(form), (!hasID || !other.hasID),
           abs(time.timeIntervalSince(other.time)) <= 2 {
            other.forms.insert(form)
            other.hasID = other.hasID || hasID
            mirrors[pair] = other
            return false
        }
        if mirrors.count == 512 { mirrors.removeAll(keepingCapacity: true) }
        mirrors[pair] = Mirror(time: time, forms: [form], hasID: hasID)
        return true
    }
}
