import AppKit
import Combine
import CryptoKit
import Foundation
import WhytapCaseKit

enum CaseVaultServiceError: Error, Equatable {
    /// Opening a draft requires a previously configured vault.
    case missingKey
    /// A mutation produced a payload that breaks a structural invariant
    /// (unexpectedly missing General, duplicate project IDs, secret in an unknown project).
    /// Nothing is saved.
    case invalidPayload
    /// `reset()` was asked while a readable vault is loaded (e.g. from a stale
    /// needsReset view). Nothing is set aside.
    case resetWhileLoaded
}

/// Single owner of the decrypted vault payload for the process. The island
/// panel, Settings and (later) the broker all go through one instance so two
/// view models can never overwrite each other's changes.
///
/// `loadIfNeeded()` never authenticates: Touch ID is a UI gate owned by
/// `CaseViewModel`. `lock()` on a view model hides UI state only.
@MainActor
final class CaseVaultService: ObservableObject {
    static let shared = CaseVaultService(
        store: CaseVaultStore(), keyProvider: CaseVaultKeyStore(),
        historyCheck: CaseHistoryCheck(home: FileManager.default.homeDirectoryForCurrentUser, defaults: .standard,
                                       launchedAt: NSRunningApplication.current.launchDate ?? Date(), settings: .shared)
    )

    let historyCheck: CaseHistoryCheck

    /// nil until the first successful load.
    @Published private(set) var payload: CaseVaultPayload? {
        didSet {
            revision &+= 1
            historyCheck.vaultChanged(from: oldValue, to: payload)
        }
    }

    /// Reject a pending deletion after any mutation or reload, including a
    /// same-name replacement. The approval never needs a copy of the values.
    private(set) var revision: UInt64 = 0

    private let store: CaseVaultStoring
    private let keyProvider: CaseVaultKeyProviding
    private let now: () -> Date
    private var key: SymmetricKey?

    init(
        store: CaseVaultStoring,
        keyProvider: CaseVaultKeyProviding,
        historyCheck: CaseHistoryCheck? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.historyCheck = historyCheck ?? CaseHistoryCheck()
        self.store = store
        self.keyProvider = keyProvider
        self.now = now
        self.historyCheck.settings.onChange = { [weak self] in
            guard let self else { return }
            self.historyCheck.protectionChanged(payload: self.payload)
        }
    }

    /// Returns the cached payload or reads the key and vault. With
    /// createIfMissing disabled, neither the key nor the vault is created.
    @discardableResult
    func loadIfNeeded(createIfMissing: Bool = true) throws -> CaseVaultPayload {
        if let payload {
            return payload
        }
        let vaultKey: SymmetricKey
        if createIfMissing {
            vaultKey = try keyProvider.readOrCreateKey()
        } else {
            guard let existing = try keyProvider.readExistingKey() else { throw CaseVaultServiceError.missingKey }
            vaultKey = existing
        }
        return try load(using: vaultKey, createIfMissing: createIfMissing)
    }

    func loadForScheduledRun() throws -> CaseVaultPayload {
        if let payload { return payload }
        guard let existing = try keyProvider.readKeyForScheduledRun() else {
            throw CaseVaultServiceError.missingKey
        }
        return try load(using: existing, createIfMissing: false)
    }

    private func load(using vaultKey: SymmetricKey, createIfMissing: Bool) throws -> CaseVaultPayload {
        let loaded: CaseVaultPayload
        do {
            loaded = try store.load(using: vaultKey)
        } catch CaseVaultStoreError.missingFile where createIfMissing {
            loaded = CaseVaultPayload(projects: [CaseProject.general(now: now())])
            try store.save(loaded, using: vaultKey)
        }
        key = vaultKey
        payload = loaded
        return loaded
    }

    /// Bind local grants to the key of the exact payload the broker is
    /// serving. A different Keychain key cannot authorize a cached vault.
    func makeJobStore() -> CaseJobStore {
        CaseJobStore(key: { [weak self] in
            guard let self else { return nil }
            // Interactive job management loads the vault before this point.
            // A scheduled run may be the first call after launching Whytap.
            _ = try self.loadForScheduledRun()
            return self.key
        })
    }

    /// Applies `change` to a copy, validates, saves, then publishes. If the
    /// change or validation throws, neither disk nor `payload` is touched.
    func mutate(_ change: (inout CaseVaultPayload) throws -> Void) throws {
        var working = try loadIfNeeded()
        guard let key else {
            throw CaseVaultServiceError.invalidPayload
        }
        try change(&working)
        try Self.validate(working)
        try store.save(working, using: key)
        payload = working
    }

    /// Both the Case editor and the broker commit here on the main actor.
    /// Check for a duplicate inside the same mutation that appends the project.
    func createProject(name: String, description: String, at timestamp: Date) throws -> UUID {
        guard let name = CaseProjectInfo.normalizedName(name) else { throw CaseViewModelError.invalidProjectName }
        let id = UUID()
        try mutate { payload in
            guard !payload.hasProject(named: name) else { throw CaseViewModelError.duplicateName }
            payload.projects.append(CaseProject(id: id, name: name, description: description,
                                                createdAt: timestamp, updatedAt: timestamp))
        }
        return id
    }

    /// The editor and the plugin use one atomic save. Removing the last
    /// project from an allowlist leaves an empty set, never unrestricted access.
    func deleteProjects(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty else {
            throw CaseViewModelError.invalidProjectOperation
        }
        try mutate { payload in
            guard ids.isSubset(of: payload.projects.map(\.id)) else { throw CaseViewModelError.missingProject }
            let removed = Set(payload.secrets.filter { ids.contains($0.projectID) }.map(\.id))
            payload.secrets.removeAll { ids.contains($0.projectID) }
            guard !payload.secrets.contains(where: { removed.contains($0.id) }) else {
                throw CaseVaultServiceError.invalidPayload
            }
            payload.values.removeAll { removed.contains($0.secretID) }
            payload.projects.removeAll { ids.contains($0.id) }
            if ids.contains(CaseProject.generalID) { payload.generalDeleted = true }
            for index in payload.apps.indices {
                payload.apps[index].projectModes = payload.apps[index].projectModes.filter { !ids.contains($0.key) }
                payload.apps[index].allowedProjectIDs?.subtract(ids)
            }
        }
    }

    /// Re-reads key and vault from disk, replacing the cached payload (for
    /// when another writer, such as a backup restore, changed the file).
    /// On failure the cache is cleared so stale values are never served.
    @discardableResult
    func reloadFromDisk() throws -> CaseVaultPayload {
        payload = nil
        key = nil
        return try loadIfNeeded()
    }

    /// Sets the unreadable vault aside and forgets cached state; the next
    /// `loadIfNeeded()` starts a fresh vault. Refused while a payload is
    /// loaded: a readable vault is never set aside.
    func reset() throws {
        guard payload == nil else { throw CaseVaultServiceError.resetWhileLoaded }
        try store.reset()
        historyCheck.vaultReset()
        payload = nil
        key = nil
    }

    private static func validate(_ payload: CaseVaultPayload) throws {
        let ids = payload.projects.map(\.id)
        guard ids.contains(CaseProject.generalID) == !payload.generalDeleted,
              Set(ids).count == ids.count,
              payload.secrets.allSatisfy({ secret in ids.contains(secret.projectID) })
        else {
            throw CaseVaultServiceError.invalidPayload
        }
    }
}
