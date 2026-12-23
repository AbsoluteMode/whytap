import CryptoKit
import XCTest
@testable import Sidekey

@MainActor
final class CaseVaultServiceTests: XCTestCase {
    func test_key_grants_follow_rotations_but_not_moves_or_same_name_replacements() throws {
        let sample = GrantFixture()
        let store = MemoryStore(payload: sample.payload)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.mutate { $0.values[0].value = "rotated-fixture" }
        XCTAssertEqual(store.payload.apps[0].allowlistedKeys, sample.grants)
        try service.mutate { $0.secrets[0].projectID = sample.second.projectID }
        try service.mutate { $0.secrets[0].projectID = sample.first.projectID }
        XCTAssertEqual(store.payload.apps[0].allowlistedKeys, [sample.second])
        try service.mutate {
            $0.secrets[1].id = UUID()
            $0.values[1].secretID = $0.secrets[1].id
        }
        XCTAssertNil(try service.reloadFromDisk().apps[0].allowlistedKeys)
    }

    func test_project_scope_revokes_only_newly_excluded_projects() throws {
        let sample = GrantFixture()
        var initial = sample.payload
        initial.apps[0].allowedProjectIDs = [sample.first.projectID]
        initial.apps[0].allowlistedKeys = nil
        let store = MemoryStore(payload: initial)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.mutate { $0.apps[0].allowlistedKeys = sample.grants }
        try service.mutate {
            $0.apps[0].defaultMode = .bypass
            $0.apps[0].projectModes[sample.first.projectID] = .approve
        }
        let app = try service.reloadFromDisk().apps[0]
        XCTAssertEqual(app.allowlistedKeys, sample.grants)
        XCTAssertFalse(app.allows(projectID: sample.second.projectID))
        try service.mutate { $0.apps[0].allowedProjectIDs = [] }
        XCTAssertEqual(store.payload.apps[0].allowlistedKeys, [sample.second])
        try service.mutate { $0.apps[0].allowedProjectIDs = nil }
        XCTAssertEqual(store.payload.apps[0].allowlistedKeys, [sample.second])
        try service.mutate { $0.apps[0].allowedProjectIDs = [sample.first.projectID] }
        XCTAssertNil(store.payload.apps[0].allowlistedKeys)
    }

    func test_project_and_key_deletion_remove_references_from_each_agent() throws {
        let sample = GrantFixture()
        var initial = sample.payload
        var other = initial.apps[0]
        other.id = UUID()
        other.identity = .executablePath("/test/second-client")
        initial.apps.append(other)
        let store = MemoryStore(payload: initial)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.deleteProjects([sample.second.projectID])
        for app in store.payload.apps { XCTAssertEqual(app.allowlistedKeys, [sample.first]) }
        try service.mutate {
            $0.secrets.removeAll()
            $0.values.removeAll()
        }
        for app in try service.reloadFromDisk().apps { XCTAssertNil(app.allowlistedKeys) }
    }

    func test_identity_change_and_reconnection_cannot_inherit_an_old_grant() throws {
        let sample = GrantFixture()
        let store = MemoryStore(payload: sample.payload)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.mutate { $0.apps[0].identity = .executablePath("/test/new-client") }
        XCTAssertNil(store.payload.apps[0].allowlistedKeys)
        try service.mutate { $0.apps.removeAll() }
        var copy = sample.payload.apps[0]
        copy.id = UUID()
        try service.mutate { $0.apps.append(copy) }
        XCTAssertNil(store.payload.apps[0].allowlistedKeys)
    }

    func test_stale_and_ambiguous_grants_are_ignored_before_first_publication() throws {
        let sample = GrantFixture()
        var initial = sample.payload
        initial.secrets.append(initial.secrets[0])
        initial.apps[0].allowlistedKeys?.insert(CaseKeyGrant(projectID: sample.first.projectID, secretID: UUID()))
        let store = MemoryStore(payload: initial)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        XCTAssertEqual(try service.loadIfNeeded().apps[0].allowlistedKeys, [sample.second])
        XCTAssertEqual(store.saveCount, 0)
        try service.mutate { $0.secrets.removeLast() }
        XCTAssertEqual(store.payload.apps[0].allowlistedKeys, [sample.second])
    }

    func test_multi_agent_grant_rejects_malformed_bindings_before_any_write() throws {
        let sample = GrantFixture()
        var initial = sample.payload
        initial.apps[0].allowlistedKeys = nil
        var agent = initial.apps[0]
        agent.id = UUID()
        agent.identity = .executablePath("/test/other")
        initial.apps.append(agent)
        let recipients = Set(initial.apps.map(\.id))
        let malformed: [(inout CaseVaultPayload) -> Void] = [
            { $0.apps.append(agent) },
            { payload in
                var duplicate = agent
                duplicate.id = UUID()
                payload.apps.append(duplicate)
            },
            { payload in
                var duplicate = payload.secrets[0]
                duplicate.projectID = sample.second.projectID
                payload.secrets.append(duplicate)
            },
            { $0.projects.removeLast() },
            { payload in payload.projects.append(payload.projects[1]) }
        ]
        for corrupt in malformed {
            var broken = initial
            corrupt(&broken)
            let store = MemoryStore(payload: broken)
            let service = CaseVaultService(store: store, keyProvider: FixedKeys())
            let loaded = try service.loadIfNeeded()
            XCTAssertThrowsError(try service.grantKeyBypass(sample.grants, to: recipients, at: service.revision)) {
                guard case CaseVaultService.AllowlistError.changed = $0 else { return XCTFail("Expected changed selection") }
            }
            XCTAssertEqual(store.saveCount, 0)
            XCTAssertEqual(service.payload, loaded)
        }
        let store = MemoryStore(payload: initial)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.loadIfNeeded()
        try service.grantKeyBypass(sample.grants, to: recipients, at: service.revision)
        XCTAssertEqual(store.saveCount, 1)
        for app in store.payload.apps { XCTAssertEqual(app.allowlistedKeys, sample.grants) }
    }

    func test_service_loads_without_touch_id() async throws {
        let auth = CountingAuthenticator()
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        let vm = CaseViewModel(service: service, authenticator: auth, scheduleIdleLock: { _, _ in NoopCancellable() })

        XCTAssertNil(service.payload)
        let loaded = try service.loadIfNeeded()

        XCTAssertEqual(loaded.projects.map(\.id), [CaseProject.generalID])
        XCTAssertEqual(auth.callCount, 0)
        XCTAssertFalse(vm.isUnlocked)
    }

    func test_missing_file_creates_vault_with_real_clock_general() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        store.loadError = CaseVaultStoreError.missingFile
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let service = CaseVaultService(store: store, keyProvider: FixedKeys(), now: { stamp })

        let loaded = try service.loadIfNeeded()

        XCTAssertEqual(loaded.project(CaseProject.generalID)?.createdAt, stamp)
        XCTAssertEqual(store.saveCount, 1)
    }

    func test_failed_mutation_leaves_disk_and_published_payload_untouched() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.loadIfNeeded()

        XCTAssertThrowsError(try service.mutate { $0.projects.removeAll() }) {
            XCTAssertEqual($0 as? CaseVaultServiceError, .invalidPayload)
        }
        XCTAssertThrowsError(try service.mutate { payload in
            payload.secrets.append(CaseSecret(id: UUID(), name: "X", projectID: UUID(), description: "", copyCount: 0, lastCopiedAt: nil, createdAt: Date(), updatedAt: Date()))
        })

        XCTAssertEqual(store.saveCount, 0)
        XCTAssertEqual(service.payload?.projects.count, 1)
        XCTAssertTrue(service.payload?.secrets.isEmpty ?? false)
    }

    func test_mutate_saves_and_publishes() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())

        try service.mutate { $0.timedApprovalMinutes = 30 }

        XCTAssertEqual(store.payload.timedApprovalMinutes, 30)
        XCTAssertEqual(service.payload?.timedApprovalMinutes, 30)
    }

    func test_reset_is_refused_while_a_valid_vault_is_loaded() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.loadIfNeeded()

        // A stale needsReset view must not set a readable vault aside.
        XCTAssertThrowsError(try service.reset()) {
            XCTAssertEqual($0 as? CaseVaultServiceError, .resetWhileLoaded)
        }
        XCTAssertEqual(store.resetCount, 0)
        XCTAssertNotNil(service.payload)
    }

    func test_reset_sets_unreadable_vault_aside_when_nothing_is_loaded() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        store.loadError = CaseVaultStoreError.missingFile
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())

        try service.reset()

        XCTAssertEqual(store.resetCount, 1)
        XCTAssertNil(service.payload)
    }

    func test_reload_from_disk_picks_up_external_changes() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.loadIfNeeded()
        store.payload.timedApprovalMinutes = 42

        XCTAssertEqual(try service.loadIfNeeded().timedApprovalMinutes, 15, "cached payload is reused")
        XCTAssertEqual(store.loadCount, 1)

        let reloaded = try service.reloadFromDisk()

        XCTAssertEqual(reloaded.timedApprovalMinutes, 42)
        XCTAssertEqual(service.payload?.timedApprovalMinutes, 42)
        XCTAssertEqual(store.loadCount, 2)
    }

    func test_failed_reload_forgets_cached_values() throws {
        let store = MemoryStore(payload: CaseVaultPayload())
        let service = CaseVaultService(store: store, keyProvider: FixedKeys())
        try service.loadIfNeeded()
        store.loadError = CaseVaultStoreError.invalidEnvelope

        XCTAssertThrowsError(try service.reloadFromDisk())
        XCTAssertNil(service.payload, "an unreadable disk must not leave stale values served")
    }
}

private struct GrantFixture {
    let first = CaseKeyGrant(projectID: CaseProject.generalID, secretID: UUID())
    let second = CaseKeyGrant(projectID: UUID(), secretID: UUID())
    var grants: Set<CaseKeyGrant> { [first, second] }

    var payload: CaseVaultPayload {
        let now = Date(timeIntervalSinceReferenceDate: 1)
        let other = CaseProject(id: second.projectID, name: "Other", description: "",
                                createdAt: now, updatedAt: now)
        let keys = [first, second].enumerated().map { index, grant in
            CaseSecret(id: grant.secretID, name: "DEMO_\(index)", projectID: grant.projectID,
                       description: "", copyCount: 0, lastCopiedAt: nil, createdAt: now, updatedAt: now)
        }
        let agent = CaseAppRegistration(id: UUID(), displayName: "Demo", identity: .builtInOpenCode,
                                        defaultMode: .approve, projectModes: [:], createdAt: now,
                                        allowlistedKeys: grants)
        return CaseVaultPayload(projects: [.general(now: now), other], secrets: keys,
                                values: keys.map { CaseSecretValue(secretID: $0.id, value: "test") },
                                apps: [agent])
    }
}

private final class MemoryStore: CaseVaultStoring {
    var payload: CaseVaultPayload
    var loadError: Error?
    private(set) var saveCount = 0
    private(set) var loadCount = 0
    private(set) var resetCount = 0
    init(payload: CaseVaultPayload) { self.payload = payload }
    func load(using key: SymmetricKey) throws -> CaseVaultPayload {
        loadCount += 1
        if let loadError { throw loadError }
        return payload
    }
    func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws {
        saveCount += 1
        self.payload = payload
        loadError = nil
    }
    func reset() throws {
        resetCount += 1
        loadError = CaseVaultStoreError.missingFile
    }
}

private struct FixedKeys: CaseVaultKeyProviding {
    func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
}

private final class CountingAuthenticator: CaseAuthenticating {
    private(set) var callCount = 0
    func authenticate(reason: String) async throws { callCount += 1 }
}

private final class NoopCancellable: CaseIdleLockCancellable {
    var isCancelled = false
    func cancel() { isCancelled = true }
}
