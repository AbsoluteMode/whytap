import Foundation

/// The link contains only local identities. Task reports never resolve against
/// the personal board directory, even when a board has the same UUID as its ID.
// WHY: docs/decisions/2026-12-26-task-dash-links.md
public enum DashLink: Equatable, Sendable {
    case task(UUID)
    case board(String, taskID: UUID?)

    public var string: String {
        switch self {
        case .task(let task):
            return "whytap://dash/task/" + task.uuidString
        case .board(let id, let taskID):
            return "whytap://dash/board/" + id + (taskID.map { "?task=" + $0.uuidString } ?? "")
        }
    }

    /// Parse the wire representation, not a decoded or normalized file path.
    public init?(string: String) {
        guard string.utf8.count <= 200, let url = URLComponents(string: string),
              url.scheme?.lowercased() == "whytap", url.percentEncodedHost?.lowercased() == "dash",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return nil }
        let path = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3, path[0].isEmpty else { return nil }
        let value = String(path[2])
        switch path[1] {
        case "task":
            guard url.query == nil, let id = UUID(uuidString: value) else { return nil }
            self = .task(id)
        case "board":
            guard DashIdentifier.isValid(value) else { return nil }
            if let query = url.percentEncodedQuery {
                guard query.hasPrefix("task="), let task = UUID(uuidString: String(query.dropFirst(5))) else { return nil }
                self = .board(value, taskID: task)
            } else {
                self = .board(value, taskID: nil)
            }
        default:
            return nil
        }
        // Reject empty ports, percent escapes and ignored suffixes. Only
        // the scheme, host and UUID hex digits can vary in case.
        guard string.caseInsensitiveCompare(self.string) == .orderedSame else { return nil }
    }
}
