import Foundation

/// An incoming message does not require a preceding user question.
struct LumiMessage: Codable, Identifiable, Equatable, Sendable {
    enum Author: String, Codable, Sendable { case user, lumi, notice }
    let id: UUID
    let author: Author
    let text: String
    let date: Date
    let replyTo: UUID?
    let signal: LumiSignal?
    private(set) var routeID: String?
    fileprivate var localSource: UUID?
    var readAt: Date?
    var unread: Bool { author != .user && readAt == nil }

    init(_ author: Author, _ text: String, date: Date = Date(), replyTo: UUID? = nil,
         signal: LumiSignal? = nil, routeID: String? = nil) {
        id = UUID()
        self.author = author
        self.text = text
        self.date = date
        self.replyTo = replyTo
        self.signal = signal
        self.routeID = routeID
        readAt = author == .user ? date : nil
    }

    fileprivate mutating func confirmSend(on route: String) {
        guard author == .user, routeID == nil else { return }
        routeID = route
    }
}

struct LumiConversation: Codable, Equatable, Sendable {
    static let limit = 500
    private(set) var messages: [LumiMessage] = []
    var firstUnread: UUID? { messages.first(where: \.unread)?.id }
    var unreadCount: Int { messages.lazy.filter(\.unread).count }

    func message(_ id: UUID?) -> LumiMessage? {
        guard let id else { return nil }
        return messages.first { $0.id == id }
    }

    @discardableResult
    mutating func append(_ message: LumiMessage) -> Bool {
        if let signal = message.signal, messages.contains(where: { $0.signal?.key == signal.key }) {
            return false
        }
        messages.append(message)
        if messages.count > Self.limit { messages.removeFirst(messages.count - Self.limit) }
        return true
    }

    mutating func read(_ visible: Set<UUID>, at date: Date = Date()) {
        for i in messages.indices where messages[i].unread && visible.contains(messages[i].id) {
            messages[i].readAt = date
        }
    }

    /// A question enters automatic context only when its reply arrives.
    /// Cancellation, failed requests and local replies keep a nil route.
    mutating func confirmSend(_ id: UUID, on route: String) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].confirmSend(on: route)
    }

    mutating func confirmLocal(_ id: UUID, source: UUID?) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].localSource = source
    }

    /// Follow the selected thread, never an unrelated alert received while typing.
    func signal(for target: UUID?) -> LumiSignal? {
        var cursor = target
        for row in messages.reversed() where row.id == cursor {
            if let signal = row.signal { return signal }
            // Local replies point directly to their source. A model reply
            // points to the user question and starts a different topic.
            if row.author == .user && row.id != target && row.localSource == nil { return nil }
            cursor = row.localSource ?? row.replyTo
            if cursor == nil { break }
        }
        return nil
    }

    /// Calendar, Tasks, errors and conversations on another route are local boundaries.
    func context(for route: String?, endingAt target: UUID?) -> [LumiTurn] {
        guard let route, let target, let end = messages.firstIndex(where: { $0.id == target }) else { return [] }
        var turns = [LumiTurn]()
        var budget = 8_000
        for row in messages[...end].reversed().prefix(10) {
            guard row.author != .notice, row.signal == nil, row.routeID == route else { break }
            let excerpt = String(row.text.prefix(budget))
            turns.append(LumiTurn(isUser: row.author == .user, text: excerpt))
            budget -= excerpt.count
            if budget == 0 { break }
        }
        return turns.reversed()
    }
}

/// Only the serial writer touches the private chat file. An unreadable file
/// stays intact. Drafts and the editor selection live only for this process.
struct LumiArchive: Sendable {
    let url: URL
    private static let maxBytes = 24 * 1024 * 1024

    func load() throws -> LumiConversation {
        guard FileManager.default.fileExists(atPath: url.path) else { return LumiConversation() }
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true,
              let size = meta.fileSize, size <= Self.maxBytes else { throw CocoaError(.fileReadCorruptFile) }
        let thread = try JSONDecoder().decode(LumiConversation.self, from: Data(contentsOf: url))
        guard thread.messages.count <= LumiConversation.limit,
              Set(thread.messages.map(\.id)).count == thread.messages.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return thread
    }

    func save(_ thread: LumiConversation) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(thread)
        guard data.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        let temp = dir.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard FileManager.default.createFile(atPath: temp.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]),
              rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
