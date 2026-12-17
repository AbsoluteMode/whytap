import Foundation

/// In-process handoff to the island. Only the broker resolves the authorized
/// project. A successful handoff opens a draft and never confirms a write.
@MainActor
final class CaseKeyDraftPresenter {
    struct Request: Equatable {
        let projectID: UUID
        let name: String?
        let description: String?
    }

    static let shared = CaseKeyDraftPresenter()
    var onPresent: ((Request) -> Bool)?

    func present(projectID: UUID, name: String?, description: String?) -> Bool {
        onPresent?(Request(projectID: projectID, name: name, description: description)) ?? false
    }
}
