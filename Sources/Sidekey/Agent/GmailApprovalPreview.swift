import Foundation
import libxml2

/// Presentation only. Never rebuild a permission response from these fields.
struct GmailApprovalPreview: Equatable {
    private typealias Object = [String: Any]
    let to: String
    let subject: String
    let detail: String

    init(json: String) {
        guard var fields = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else {
            to = "Gmail"
            subject = ""
            detail = json
            return
        }
        let destination = fields.removeValue(forKey: "to").map(Self.display) ?? ""
        to = destination.isEmpty ? "Gmail" : destination
        let rawSubject = fields.removeValue(forKey: "subject")
        subject = (rawSubject as? String) ?? rawSubject.map(Self.display) ?? ""
        if fields["response_fields"] is [String] { fields.removeValue(forKey: "response_fields") }
        var lines: [String] = []
        for (key, label) in [("from_address", "From"), ("from", "From"), ("cc", "Cc"), ("bcc", "Bcc"),
                             ("reply_to", "Reply to"), ("attachment_files", "Attachments")] {
            if let value = fields.removeValue(forKey: key), !(value is NSNull) {
                let text = Self.display(value)
                if !text.isEmpty { lines.append(label + ": " + text) }
            }
        }
        let payload = fields.removeValue(forKey: "payload")
        lines += Self.remaining(fields)
        var sections = [lines.joined(separator: "\n")]
        if let payload { sections += Self.sections(payload, depth: 0) }
        detail = sections.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func display(_ value: Any) -> String {
        ApprovalFields.render(value)
    }

    private static func remaining(_ fields: Object) -> [String] {
        fields.keys.sorted().compactMap { key in
            guard let value = fields[key], !(value is NSNull) else { return nil }
            let label = PermissionPrompt.sentence(key)
            return (label.isEmpty ? key : label) + ": " + display(value)
        }
    }

    private static func sections(_ value: Any, depth: Int) -> [String] {
        guard depth < 12, var part = value as? Object else { return [display(value)] }
        let type = (part["mime_type"] as? String)?.lowercased().split(separator: ";").first
        let isText = type == "text/html" || type == "text/plain"
        var bodyText = ""
        if isText, var body = part["body"] as? Object, let content = body["content"] as? String {
            body.removeValue(forKey: "content")
            body = body.filter { !($0.value is NSNull) }
            part["body"] = body.isEmpty ? nil : body
            bodyText = type == "text/html" ? staticHTML(content) : content
            part.removeValue(forKey: "mime_type")
            if (part["charset"] as? String)?.lowercased() == "utf-8" { part.removeValue(forKey: "charset") }
        }
        var children: [String] = []
        if let parts = part["parts"] as? [Any] {
            part.removeValue(forKey: "parts")
            if type?.hasPrefix("multipart/") == true {
                part.removeValue(forKey: "mime_type")
                if (part["charset"] as? String)?.lowercased() == "utf-8" { part.removeValue(forKey: "charset") }
            }
            for child in parts { children += sections(child, depth: depth + 1) }
        }
        if let body = part["body"] as? Object, body.values.allSatisfy({ $0 is NSNull }) {
            part.removeValue(forKey: "body")
        }
        let metadata = remaining(part).joined(separator: "\n")
        return [metadata, bodyText] + children
    }

    /// Parse in memory with the system HTML parser. No renderer, scripting,
    /// resource loading or diagnostics containing untrusted message text.
    static func staticHTML(_ html: String) -> String {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard html.utf8.count <= 1_000_000, !html.utf8.contains(0),
              let doc = htmlReadMemory(html, Int32(html.utf8.count), nil, "UTF-8", Int32(options)) else { return html }
        defer { xmlFreeDoc(doc) }
        var text = ""
        let blocks: Set<String> = ["p", "div", "li", "tr", "blockquote", "pre", "section", "h1", "h2", "h3", "h4", "h5", "h6"]
        func newline() {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        }
        func appendNodes(_ first: xmlNodePtr?) {
            var next = first
            while let node = next {
                next = node.pointee.next
                if node.pointee.type == XML_TEXT_NODE, let content = node.pointee.content {
                    text += String(cString: content)
                    continue
                }
                guard node.pointee.type == XML_ELEMENT_NODE else { continue }
                let tag = String(cString: node.pointee.name).lowercased()
                if ["script", "style", "head"].contains(tag) { continue }
                if tag == "br" { text += "\n"; continue }
                if blocks.contains(tag) { newline() }
                if tag == "li" { text += "• " }
                appendNodes(node.pointee.children)
                for key in ["alt", "href", "src", "action"] {
                    if let property = xmlGetProp(node, key) {
                        let value = String(cString: property)
                        xmlFree(property)
                        if !value.isEmpty { text += " (\(value))" }
                    }
                }
                if tag == "td" || tag == "th" { text += " " }
                if blocks.contains(tag) { newline() }
            }
        }
        appendNodes(xmlDocGetRootElement(doc))
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? html : result
    }
}
