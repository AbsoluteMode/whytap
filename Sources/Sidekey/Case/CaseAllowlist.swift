import Foundation
import WhytapCaseKit

/// Only the local card knows the available agents. The plugin supplies key
/// names, never a recipient, and receives no information about other agents.
struct CaseAllowlistReview: Equatable {
    let keys: [CaseAllowlistKey]
    let agents: [CaseAppRegistration]
    let requesterID: UUID
}

extension CaseAppRegistration {
    func hasBypass(for secret: CaseSecret) -> Bool {
        allowlistedKeys?.contains(CaseKeyGrant(projectID: secret.projectID, secretID: secret.id)) == true
    }
}

extension CaseVaultService {
    enum AllowlistError: Error { case changed }

    /// The unlocked picker and broker share a single all-or-nothing save.
    /// No client may substitute a name, recipient or project after review.
    // WHY: docs/decisions/2026-12-22-case-key-bypass.md
    func grantKeyBypass(_ keys: Set<CaseKeyGrant>, to recipients: Set<UUID>, at expectedRevision: UInt64) throws {
        guard !keys.isEmpty, !recipients.isEmpty, revision == expectedRevision, let payload
        else { throw AllowlistError.changed }

        // Check the whole vault, including unselected rows. An ambiguous
        // binding would otherwise be pruned from only part of the save.
        let apps = Dictionary(grouping: payload.apps, by: \.id)
        let identities = Dictionary(grouping: payload.apps, by: \.identity)
        for id in recipients {
            guard let matches = apps[id], matches.count == 1, identities[matches[0].identity]?.count == 1
            else { throw AllowlistError.changed }
        }
        let projects = Dictionary(grouping: payload.projects, by: \.id)
        let secrets = Dictionary(grouping: payload.secrets, by: \.id)
        for key in keys {
            guard projects[key.projectID]?.count == 1, let matches = secrets[key.secretID],
                  matches.count == 1, matches[0].projectID == key.projectID
            else { throw AllowlistError.changed }
        }
        try mutate { current in
            for index in current.apps.indices where recipients.contains(current.apps[index].id) {
                current.apps[index].allowlistedKeys = (current.apps[index].allowlistedKeys ?? []).union(keys)
            }
        }
    }
}
