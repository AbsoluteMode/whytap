import Foundation

/// A display-only projection of an argument object. Promote a value only
/// when we can display it completely. Everything else stays in the scroll area.
struct ApprovalFields {
    typealias Object = [String: Any]
    var values: Object
    private static let order = [
        "action", "operation", "audience", "permission", "role", "access", "anyone at company", "visibility",
        "delete", "permanent", "overwrite", "replace all", "recursive", "force", "public",
        "from", "from address", "to", "recipient", "recipients", "channel", "cc", "bcc", "user email",
        "connector", "team", "project", "cloud id", "parent", "repository full name", "project key", "project id",
        "branch", "head", "base", "name", "filename", "path", "url",
        "start date", "start time", "end date", "end time", "timezone str", "attendees",
        "assignee", "priority", "due date", "notify", "attachments", "attachment files", "attachment urls"
    ]
    private static let labels = [
        "url": "URL", "id": "ID", "cc": "Cc", "bcc": "Bcc", "user email": "User email",
        "timezone str": "Time zone", "repository full name": "Repository", "from address": "From",
        "attachment urls": "Attachment URLs", "attachment files": "Attachments", "mime type": "MIME type",
        "body ru": "Text (RU)", "body en": "Text (EN)", "title en": "Title (EN)", "title ru": "Title (RU)",
        "cwd": "Working directory", "argv": "Arguments", "args": "Arguments",
        "cloud id": "Cloud ID", "page id": "Page ID", "data source id": "Data source ID",
        "assignee account id": "Assignee account ID", "reply thread id": "Reply thread ID",
        "reply to message id": "Reply to message ID"
    ]

    mutating func take(_ keys: [String]) -> String? {
        for key in keys {
            if let value = values[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                values.removeValue(forKey: key)
                return value
            }
        }
        return nil
    }

    var lines: String { Self.lines(values, depth: 0) }

    private static func lines(_ fields: Object, depth: Int) -> String {
        if fields.isEmpty { return depth == 0 ? "" : "{}" }
        let format = (fields["mime_type"] ?? fields["contentFormat"] ?? fields["content_type"]) as? String
        let html = ["text/html", "html"].contains(format?.lowercased() ?? "")
        let rows = fields.keys.map { key -> (key: String, label: String, rank: Int) in
            let words = SourceToolClassifier.words(key).joined(separator: " ")
            let prose = ["body", "description", "content", "message", "text", "payload", "body ru", "body en"]
            let rank = order.firstIndex(of: words) ?? (order.count + (prose.contains(words) ? 1 : 0))
            let label = labels[words] ?? PermissionPrompt.sentence(key)
            return (key, label.isEmpty ? key : label, rank)
        }.sorted { ($0.rank, $0.key) < ($1.rank, $1.key) }
        let counts = Dictionary(grouping: rows, by: \.label)
        let interval = Timestamp.interval(in: fields)
        return rows.compactMap { row -> String? in
            if let interval {
                if row.key == "start_time" { return interval }
                if row.key == "end_time" { return nil }
            }
            let label = counts[row.label]?.count == 1 ? row.label : row.key
            let value = fields[row.key]!
            if ["start_time", "end_time", "planned_at", "scheduled_at", "publish_at", "due_at",
                "startTime", "endTime", "dateTime"].contains(row.key), let time = Timestamp(value) {
                return label + ": " + time.display
            }
            if row.key == "assignee", let object = value as? Object, object.count == 1,
               let name = object["name"] as? String, !name.isEmpty {
                return label + ": " + name
            }
            if ["args", "argv", "arguments"].contains(row.key), let args = value as? [String],
               let data = try? JSONSerialization.data(withJSONObject: args, options: .withoutEscapingSlashes) {
                return label + ": " + String(decoding: data, as: UTF8.self)
            }
            if let source = value as? String, ["html", "html_body"].contains(row.key)
                || (html && ["body", "content", "description"].contains(row.key)) {
                return label + ": " + GmailApprovalPreview.staticHTML(source)
            }
            if html, row.key == "body", let body = value as? Object,
               body.count == 1, let source = body["content"] as? String {
                return label + ": " + GmailApprovalPreview.staticHTML(source)
            }
            let text = render(value, depth: depth + 1)
            if value is Object || text.contains("\n") {
                return label + ":\n" + indent(text)
            }
            return label + ": " + text
        }.joined(separator: "\n")
    }

    private static func indent(_ text: String) -> String {
        "  " + text.replacingOccurrences(of: "\n", with: "\n  ")
    }

    static func render(_ value: Any, depth: Int = 0) -> String {
        if value is NSNull { return "null" }
        if depth >= 7 { return PermissionPrompt.plain(value) }
        if let object = value as? Object { return lines(object, depth: depth) }
        if let list = value as? [Any] {
            if list.isEmpty { return "[]" }
            let items = list.map { render($0, depth: depth + 1) }
            if list.allSatisfy({ !($0 is Object || $0 is [Any]) }),
               items.allSatisfy({ !$0.contains(",") && !$0.contains("\n") }) {
                return items.joined(separator: ", ")
            }
            if items.count == 1 { return items[0] }
            return items.enumerated().map { "\($0.offset + 1). " + $0.element }.joined(separator: "\n")
        }
        if let text = value as? String, text.isEmpty { return "\"\"" }
        return PermissionPrompt.plain(value)
    }

    static func sections(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

// Only named scheduling fields reach this parser. Keep the written wall time,
// fractional seconds and offset verbatim, independent of the Mac's time zone.
private struct Timestamp {
    let day: String
    let time: String
    let zone: String
    var display: String { "\(day), \(time)\(zone)" }

    init?(_ value: Any?) {
        guard let raw = value as? String, raw.utf8.count <= 64,
              let match = raw.wholeMatch(of: #/^([0-9]{4})-([0-9]{2})-([0-9]{2})T((?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9](?:\.[0-9]+)?)?)(Z|[+-][0-9]{2}:?[0-9]{2})?$/#),
              let month = Int(match.2), (1...12).contains(month),
              let date = Int(match.3), (1...31).contains(date) else { return nil }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        day = "\(date) \(months[month - 1]) \(match.1)"
        time = String(match.4)
        zone = match.5.map { $0 == "Z" ? " UTC" : " UTC" + $0 } ?? ""
    }

    static func interval(in fields: ApprovalFields.Object) -> String? {
        guard let start = Timestamp(fields["start_time"]), let end = Timestamp(fields["end_time"]),
              start.day == end.day, start.zone == end.zone else { return nil }
        return "\(start.day), \(start.time)–\(end.time)\(start.zone)"
    }
}
