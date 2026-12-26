import Foundation

/// Private to the task archive. Only an explicit send shares a batch with its chosen recipient.
/// Neither list nor the link read exposes draft text, agent answers or reply identifiers.
// WHY: docs/decisions/2026-12-26-file-feedback.md
public struct HandoffBatch: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case draft, sending, unavailable, queued, accepted, uncertain, replied, approved
    }

    public struct Comment: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let quote: String?
        public let text: String

        public init(id: UUID = UUID(), quote: String? = nil, text: String) {
            self.id = id
            self.quote = quote
            self.text = text
        }
    }

    public let id: UUID
    public let revision: String
    public let author: HandoffAuthor?
    public var comments: [Comment]
    public var state: State
    public var reply: String?
    public var date: Date

    public init(id: UUID = UUID(), revision: String, author: HandoffAuthor?,
                comments: [Comment], state: State = .draft, reply: String? = nil, date: Date = Date()) {
        self.id = id
        self.revision = revision
        self.author = author
        self.comments = comments
        self.state = state
        self.reply = reply
        self.date = date
    }
}
