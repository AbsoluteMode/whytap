import Combine
import Foundation
import XCTest
@testable import Sidekey

/// Shared GitHub stand-in: one file with a version number. Writes are
/// conditional on the version read, like the Contents API blob SHA.
actor FakeSyncRemote: SettingsSyncRemote {
    private(set) var data: Data?
    private(set) var version = 0
    private(set) var puts = 0
    private(set) var fetches = 0
    /// Runs once at the start of the next write: another Mac writes first.
    var interject: (@Sendable (FakeSyncRemote) async -> Void)?
    /// Runs once while the next read is in flight.
    var duringFetch: (@Sendable () async -> Void)?
    var offline = false

    func fetchSyncFile(path: String, etag: String?) async throws -> SettingsSyncFetch {
        if offline { throw URLError(.notConnectedToInternet) }
        if let duringFetch { self.duringFetch = nil; await duringFetch() }
        fetches += 1
        guard let data else { return .missing }
        if etag == "\"\(version)\"" { return .notModified }
        return .found(data: data, sha: "\(version)", etag: "\"\(version)\"")
    }

    func putSyncFile(path: String, data: Data, sha: String?) async throws -> String {
        if let interject { self.interject = nil; await interject(self) }
        guard sha == (self.data == nil ? nil : "\(version)") else { throw SettingsSyncFailure.conflict }
        self.data = data; version += 1; puts += 1
        return "\(version)"
    }

    func overwrite(_ data: Data) { self.data = data; version += 1 }
    func setInterject(_ block: (@Sendable (FakeSyncRemote) async -> Void)?) { interject = block }
    func setDuringFetch(_ block: (@Sendable () async -> Void)?) { duringFetch = block }
    func setOffline(_ value: Bool) { offline = value }
}

final class FakeSecrets: @unchecked Sendable {
    var values: [String: String] = [:]
    var unreadable: Set<String> = []
    var unwritable: Set<String> = []
    func store(_ account: String) -> TokenStore { Store(owner: self, account: account) }
    struct Store: TokenStore {
        let owner: FakeSecrets, account: String
        func save(_ token: String) throws {
            if owner.unwritable.contains(account) { throw KeychainError.unhandledError(-25308) }
            owner.values[account] = token
        }
        func read() throws -> String? {
            if owner.unreadable.contains(account) { throw KeychainError.unhandledError(-25308) }
            return owner.values[account]
        }
        func delete() throws { owner.values[account] = nil }
    }
}

@MainActor
final class SettingsSyncTests: XCTestCase {
    /// One Mac: its own defaults, Keychain and ledger, sharing `remote` and `key`.
    @MainActor final class Mac {
        let defaults: UserDefaults
        let suite: String
        let secrets = FakeSecrets()
        let ledgerURL: URL
        var reloaded: [Set<String>] = []
        /// What a store's setter does on reload: write the value it shows.
        var onReload: ((UserDefaults) -> Void)?
        var key: Data
        var clock: Date
        var service: SettingsSyncService!

        init(remote: FakeSyncRemote, key: Data, clock: Date) {
            suite = "settings-sync-test-" + UUID().uuidString
            defaults = UserDefaults(suiteName: suite)!
            ledgerURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(suite, isDirectory: true).appendingPathComponent("ledger.json")
            self.key = key; self.clock = clock
            service = SettingsSyncService(dependencies: .init(
                defaults: defaults,
                secretStore: { [secrets] in secrets.store($0) },
                backupKey: { [unowned self] in self.key },
                remote: { remote },
                ledgerURL: ledgerURL,
                path: "whytap-sync/settings.v1.json",
                now: { [unowned self] in self.clock },
                isPaused: { false },
                reload: { [unowned self] in self.reloaded.append($0); self.onReload?(self.defaults) }))
        }

        func turnOn() async { service.setEnabled(true); await service.syncNow() }
        func sync(after seconds: TimeInterval = 5) async { clock.addTimeInterval(seconds); await service.syncNow() }
        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: ledgerURL.deletingLastPathComponent())
        }
    }

    private let mode = "sidekey.preferences.transcriptionMode"
    private let meetingKey = "hotkeys.meetingRecordShortcut"
    private let vocabulary = "sidekey.preferences.vocabularyTerms"
    private let display = "sidekey.dynamicIsland.preferredDisplayUUID"
    private let soniox = "byok.soniox.api_key"
    private let openRouter = "byok.openrouter.llm_api_key"

    private var macs: [Mac] = []
    private var remote: FakeSyncRemote!
    private var key: Data!

    override func setUp() async throws {
        remote = FakeSyncRemote()
        key = ConfigBackupArchive.makeKey()
    }

    override func tearDown() async throws {
        macs.forEach { $0.cleanUp() }
        macs = []
    }

    private func mac(at offset: TimeInterval = 0) -> Mac {
        let mac = Mac(remote: remote, key: key, clock: Date(timeIntervalSince1970: 1_800_000_000 + offset))
        macs.append(mac)
        return mac
    }

    private func shared() async throws -> SettingsSyncDocument {
        let stored = await remote.data
        let data = try XCTUnwrap(stored)
        return try SettingsSyncEnvelope.open(data, key: key)
    }

    // MARK: Scenarios

    func testExplicitEdgeOrderIncludingAnEmptyListSurvivesLegacyToolboxEdits() async throws {
        let first = mac(), second = mac(at: 10)
        let key = HoverLayoutStore.edgeKey
        let legacy = HoverLayoutStore.defaultsKey
        first.defaults.set(["notes", "settings"], forKey: legacy)
        first.defaults.set([String](), forKey: key)
        first.defaults.set("left", forKey: "sidekey.dynamicIsland.position")
        first.defaults.set(0.07, forKey: "sidekey.dynamicIsland.edgeFraction")
        second.defaults.set("top", forKey: "sidekey.dynamicIsland.position")
        second.defaults.set(0.82, forKey: "sidekey.dynamicIsland.edgeFraction")
        await first.turnOn()
        await second.turnOn()
        XCTAssertEqual(second.defaults.stringArray(forKey: key), [])
        XCTAssertTrue(second.reloaded.contains { $0.contains(SettingsSyncItem.preference(key)) })
        second.defaults.set(["monitor", "settings"], forKey: legacy)
        await second.sync()
        await first.sync(after: 20)
        XCTAssertEqual(first.defaults.stringArray(forKey: legacy), ["monitor", "settings"])
        XCTAssertEqual(HoverLayoutStore(defaults: first.defaults).edgeTools, [])
        first.defaults.set(["settings", "notes"], forKey: key)
        await first.sync()
        await second.sync()
        XCTAssertEqual(HoverLayoutStore(defaults: second.defaults).edgeTools, [.settings, .notes])
        let position = EdgeFanPreferences(defaults: second.defaults, center: NotificationCenter())
        XCTAssertEqual(position.edge, EdgeAnchor(side: .top, fraction: 0.82))
        first.defaults.removeObject(forKey: key)
        await first.sync()
        await second.sync()
        XCTAssertEqual(HoverLayoutStore(defaults: second.defaults).edgeTools, [.monitor, .settings])
    }

    func testFirstMacUploadsItsSettingsAndKeysButNotItsDisplay() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        first.defaults.set("display-1", forKey: display)
        first.secrets.values[soniox] = "soniox-secret"
        await first.turnOn()

        XCTAssertEqual(first.service.status, .synced(first.clock))
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(mode)]?.value, .preference(.string("smart")))
        XCTAssertEqual(document.entries[SettingsSyncItem.secret(soniox)]?.value, .secret("soniox-secret"))
        XCTAssertNil(document.entries[SettingsSyncItem.preference(display)])
        // GitHub only ever sees ciphertext.
        let remoteData = await remote.data
        let stored = try XCTUnwrap(remoteData)
        XCTAssertNil(String(decoding: stored, as: UTF8.self).range(of: "soniox-secret"))
    }

    func testJoiningMacTakesSharedSettingsAndKeepsItsOwnExtras() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        first.secrets.values[soniox] = "from-first"
        await first.turnOn()

        let second = mac(at: 3600)
        second.defaults.set("fast", forKey: mode)
        second.defaults.set("display-2", forKey: display)
        second.secrets.values[soniox] = "stale-on-second"
        second.secrets.values[openRouter] = "only-on-second"
        await second.turnOn()

        XCTAssertEqual(second.defaults.string(forKey: mode), "smart", "a joining Mac takes the shared value even though its own edit is later")
        XCTAssertEqual(second.secrets.values[soniox], "from-first")
        XCTAssertEqual(second.defaults.string(forKey: display), "display-2", "the island display stays per Mac")
        XCTAssertTrue(second.reloaded.contains { $0.contains(SettingsSyncItem.preference(mode)) })

        await first.sync()
        XCTAssertEqual(first.secrets.values[openRouter], "only-on-second", "a key only the joining Mac had reaches the other Mac")
        XCTAssertEqual(first.defaults.string(forKey: mode), "smart")
    }

    func testEditsToDifferentSettingsOnBothMacsBothSurvive() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        first.defaults.set("smart", forKey: mode)
        second.defaults.set(["Whytap", "Soniox"], forKey: vocabulary)
        await first.sync()
        await second.sync()
        await first.sync()

        XCTAssertEqual(first.defaults.stringArray(forKey: vocabulary), ["Whytap", "Soniox"])
        XCTAssertEqual(second.defaults.string(forKey: mode), "smart")
    }

    private final class SyncTap: SwitchKeyTapping {
        let session = SwitchSession(switcher: LayoutSwitcher(
            layouts: SwitchSessionTests.layouts, models: SwitchSessionTests.models, active: 0))
        func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
                   applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
                   onFailure: @escaping @MainActor () -> Void) -> Bool { XCTFail(); return false }
        func stop() {}
        var eventCount: Int { 0 }
        func withSession(_ body: (SwitchSession) -> Void) { body(session) }
    }

    @MainActor
    func testSyncedSwitchShortcutYieldsToMeetingAndRecoversWhenRemoved() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let tap = SyncTap()
        let controller = LayoutSwitchController(defaults: defaults, tap: tap)
        let key = LayoutSwitchController.flipShortcutKey
        let meeting = SwitchShortcut(keyCode: 46, option: true)
        defaults.set(try JSONEncoder().encode(meeting), forKey: key)
        controller.reloadSyncedPreferences()
        XCTAssertEqual(tap.session.flipShortcut, meeting)
        XCTAssertFalse(tap.session.flipEnabled)
        controller.addException("example")
        XCTAssertFalse(tap.session.flipEnabled)
        defaults.removeObject(forKey: key)
        controller.reloadSyncedPreferences()
        XCTAssertEqual(tap.session.flipShortcut, .standard)
        XCTAssertTrue(tap.session.flipEnabled)
    }

    func testIncomingListsReachOpenEditorsAndSwitchSessionBeforeALocalEditIsSyncedBack() async throws {
        let first = mac(), second = mac(at: 60)
        let cache = VocabularyCache(defaults: second.defaults)
        let editor = IslandVocabularyViewModel(vocabulary: cache)
        _ = await editor.loadIfNeeded()
        let tap = SyncTap()
        let controller = LayoutSwitchController(defaults: second.defaults, tap: tap)
        second.onReload = { [unowned second] defaults in
            SettingsSyncLiveReload.reload(items: second.reloaded.last!, defaults: defaults,
                                          layoutSwitch: controller, vocabulary: cache)
        }
        let exceptions = LayoutSwitchController.exceptionsKey, always = LayoutSwitchController.alwaysKey
        let flip = LayoutSwitchController.flipShortcutKey
        let shortcut = SwitchShortcut(keyCode: 42, command: true)
        let neverWords = (0..<1_000).map { "never\($0)" }
        let alwaysWords = (0..<1_000).map { "always\($0)" }
        let terms = (0..<257).map { "term\($0)" }
        first.defaults.set(true, forKey: LayoutSwitchController.defaultsKey)
        first.defaults.set("uk", forKey: LayoutSwitchController.languageKey)
        first.defaults.set(neverWords, forKey: exceptions)
        first.defaults.set(alwaysWords, forKey: always)
        first.defaults.set(try JSONEncoder().encode(shortcut), forKey: flip)
        first.defaults.set(terms, forKey: vocabulary)
        await first.turnOn()
        await second.turnOn()

        XCTAssertEqual(editor.terms, terms)
        XCTAssertEqual(controller.exceptions, neverWords)
        XCTAssertEqual(controller.always, alwaysWords)
        XCTAssertEqual(controller.flipShortcut, shortcut)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(controller.language)
        XCTAssertEqual(tap.session.exceptions, Set(neverWords))
        XCTAssertEqual(tap.session.forced, Set(alwaysWords))
        XCTAssertEqual(tap.session.flipShortcut, shortcut)

        controller.addException("local")
        editor.query = "local"
        await editor.submitCurrentQuery()
        await second.sync()
        await first.sync()
        XCTAssertEqual(first.defaults.stringArray(forKey: exceptions), neverWords + ["local"])
        XCTAssertEqual(first.defaults.stringArray(forKey: always), alwaysWords)
        XCTAssertEqual(first.defaults.stringArray(forKey: vocabulary), terms + ["local"])

        first.defaults.removeObject(forKey: flip)
        first.defaults.removeObject(forKey: always)
        await first.sync(after: 120)
        await second.sync()
        XCTAssertEqual(controller.flipShortcut, .standard)
        XCTAssertEqual(tap.session.flipShortcut, .standard)
        XCTAssertTrue(tap.session.forced.isEmpty)
        XCTAssertNil(second.defaults.object(forKey: flip))
        XCTAssertNil(second.defaults.object(forKey: always))
    }

    func testTheLaterEditOfOneSettingWins() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        first.defaults.set("option+m", forKey: meetingKey)
        first.clock.addTimeInterval(10)
        second.defaults.set("control+m", forKey: meetingKey)
        second.clock.addTimeInterval(20)
        // The earlier edit reaches GitHub first; the later one still wins.
        await first.service.syncNow()
        await second.service.syncNow()
        await first.sync()

        XCTAssertEqual(first.defaults.string(forKey: meetingKey), "control+m")
        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "control+m")
    }

    func testRemovingAKeyOnOneMacRemovesItOnTheOther() async throws {
        let first = mac(), second = mac()
        first.secrets.values[soniox] = "secret"
        await first.turnOn(); await second.turnOn()
        XCTAssertEqual(second.secrets.values[soniox], "secret")

        first.secrets.values[soniox] = nil
        await first.sync()
        await second.sync()

        XCTAssertNil(second.secrets.values[soniox])
        let document = try await shared()
        XCTAssertNotNil(document.entries[SettingsSyncItem.secret(soniox)])
        XCTAssertNil(document.entries[SettingsSyncItem.secret(soniox)]?.value, "the removal is recorded, so the key does not come back")
    }

    func testUnreadableKeychainStopsTheRoundInsteadOfDeletingTheKeyEverywhere() async throws {
        let first = mac(), second = mac()
        first.secrets.values[soniox] = "secret"
        await first.turnOn(); await second.turnOn()
        let putsBefore = await remote.puts

        first.secrets.unreadable = [soniox]
        await first.sync()

        if case .failed = first.service.status {} else { XCTFail("expected a visible failure, got \(first.service.status)") }
        let puts = await remote.puts
        XCTAssertEqual(puts, putsBefore)
        await second.sync()
        XCTAssertEqual(second.secrets.values[soniox], "secret")
    }

    func testAWriteThatLosesTheRaceIsMergedAndRetried() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        second.defaults.set(["Whytap"], forKey: vocabulary)
        first.defaults.set("smart", forKey: mode)
        let secondService = second.service!
        await remote.setInterject { _ in await secondService.syncNow() }
        await first.sync()

        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(mode)]?.value, .preference(.string("smart")))
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(vocabulary)]?.value, .preference(.strings(["Whytap"])))
        XCTAssertEqual(first.defaults.stringArray(forKey: vocabulary), ["Whytap"])
        XCTAssertEqual(first.service.status, .synced(first.clock))
    }

    func testAnotherRecoveryCodeIsReportedAndNeverOverwritten() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        await first.turnOn()
        let before = await remote.data

        let other = mac()
        other.key = ConfigBackupArchive.makeKey()
        other.defaults.set("fast", forKey: mode)
        await other.turnOn()

        XCTAssertEqual(other.service.status, .differentKey)
        let after = await remote.data
        XCTAssertEqual(after, before)
        XCTAssertEqual(other.defaults.string(forKey: mode), "fast")
    }

    func testWithoutABackupKeySyncAsksForABackup() async throws {
        let first = mac()
        first.key = Data()
        await first.turnOn()
        XCTAssertEqual(first.service.status, .needsBackup)
        let fetches = await remote.fetches
        XCTAssertEqual(fetches, 0)
    }

    func testTurningSyncOffAndOnRejoinsAndTakesTheSharedSettings() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()
        second.service.setEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.ledgerURL.path))

        first.defaults.set("smart", forKey: mode)
        await first.sync()
        second.defaults.set("fast", forKey: mode)
        second.clock.addTimeInterval(60)
        await second.turnOn()

        XCTAssertEqual(second.defaults.string(forKey: mode), "smart")
    }

    func testUnknownItemsFromANewerAppAndInvalidValuesAreLeftAlone() async throws {
        let first = mac()
        await first.turnOn()
        var document = try await shared()
        document.entries["pref:some.future.setting"] = .init(value: .preference(.string("x")), modifiedAt: .distantFuture, device: "Z")
        document.entries[SettingsSyncItem.preference(mode)] = .init(value: .preference(.bool(true)), modifiedAt: .distantFuture, device: "Z")
        await remote.overwrite(try SettingsSyncEnvelope.seal(document, key: key))

        first.defaults.set("smart", forKey: mode)
        await first.sync()

        XCTAssertEqual(first.defaults.string(forKey: mode), "smart", "a wrongly typed shared value is not written into defaults")
        XCTAssertNil(first.defaults.object(forKey: "some.future.setting"))
        let merged = try await shared()
        XCTAssertNotNil(merged.entries["pref:some.future.setting"], "a newer app's item survives this Mac's write")
        XCTAssertEqual(merged.entries[SettingsSyncItem.preference(mode)]?.value, .preference(.string("smart")))
    }

    func testAnUnchangedRoundWritesNothing() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        await first.turnOn()
        let puts = await remote.puts
        await first.sync()
        await first.sync()
        let after = await remote.puts
        XCTAssertEqual(after, puts)
    }

    // MARK: Review findings

    func testAKeySavedWhileGitHubAnswersIsKeptAndShared() async throws {
        let first = mac(), second = mac()
        first.secrets.values[soniox] = "old"
        await first.turnOn(); await second.turnOn()
        second.secrets.values[soniox] = nil
        await second.sync()

        let firstSecrets = first.secrets, account = soniox
        await remote.setDuringFetch { firstSecrets.values[account] = "new" }
        await first.sync(after: 30)
        await second.sync()

        XCTAssertEqual(first.secrets.values[soniox], "new", "the removal read from GitHub must not delete a key saved meanwhile")
        XCTAssertEqual(second.secrets.values[soniox], "new")
    }

    func testAnEditMadeOfflineKeepsItsTimeAndLosesToALaterEdit() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        await remote.setOffline(true)
        first.defaults.set("option+m", forKey: meetingKey)
        await first.sync(after: 10)
        await remote.setOffline(false)
        second.defaults.set("control+m", forKey: meetingKey)
        await second.sync(after: 100)
        await first.sync(after: 1000)

        XCTAssertEqual(first.defaults.string(forKey: meetingKey), "control+m")
        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "control+m")
    }

    func testANewRecoveryCodeNeverReusesTheDocumentOpenedWithTheOldOne() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        await first.turnOn()
        let before = await remote.data

        first.key = ConfigBackupArchive.makeKey()
        first.defaults.set("fast", forKey: mode)
        await first.sync()

        XCTAssertEqual(first.service.status, .differentKey)
        let after = await remote.data
        XCTAssertEqual(after, before, "the shared settings are not re-sealed with the new code")
    }

    func testAJoinThatLosesTheWriteRaceStillTakesTheSharedValues() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        await first.turnOn()

        let second = mac(at: 3600)
        second.defaults.set("fast", forKey: mode)
        second.defaults.set("control+m", forKey: meetingKey)
        let firstMac = first
        await remote.setInterject { _ in
            await MainActor.run { firstMac.defaults.set(["Whytap"], forKey: "sidekey.preferences.vocabularyTerms") }
            await firstMac.sync(after: 1)
        }
        await second.turnOn()

        XCTAssertEqual(first.clock, Date(timeIntervalSince1970: 1_800_000_001), "the other Mac wrote during the join")
        XCTAssertEqual(second.defaults.string(forKey: mode), "smart", "the retried join still yields to shared values")
        XCTAssertEqual(second.defaults.stringArray(forKey: vocabulary), ["Whytap"])
        XCTAssertEqual(second.service.status, .synced(second.clock))
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(meetingKey)]?.value, .preference(.string("control+m")))
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(mode)]?.value, .preference(.string("smart")))
    }

    func testAKeyTheKeychainRefusesIsRetriedNotTreatedAsRemoved() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()
        first.secrets.values[soniox] = "secret"
        first.defaults.set("smart", forKey: mode)
        await first.sync()

        second.secrets.unwritable = [soniox]
        await second.sync()
        if case .failed = second.service.status {} else { XCTFail("expected a visible failure") }
        XCTAssertEqual(second.defaults.string(forKey: mode), "smart", "other items still apply")

        second.secrets.unwritable = []
        await second.sync(after: 1000)
        XCTAssertEqual(second.secrets.values[soniox], "secret")
        await first.sync()
        XCTAssertEqual(first.secrets.values[soniox], "secret", "the refused write never becomes a removal")
    }

    func testAnEditDuringBackoffKeepsItsTime() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        await remote.setOffline(true)
        await first.sync(after: 1)                       // fails, backs off for a minute
        first.clock.addTimeInterval(10)
        first.defaults.set("option+m", forKey: meetingKey)
        first.service.requestSync()                      // skipped by backoff, edit still noticed
        await remote.setOffline(false)
        second.defaults.set("control+m", forKey: meetingKey)
        await second.sync(after: 100)
        await first.sync(after: 1000)

        XCTAssertEqual(first.defaults.string(forKey: meetingKey), "control+m")
    }

    func testAKeyDroppedBeforeTheFirstSharedRoundIsNotSharedAsARemoval() async throws {
        let first = mac()
        first.secrets.values[soniox] = "first"
        await remote.setOffline(true)
        await first.turnOn()                             // join fails offline
        first.secrets.values[soniox] = nil
        await remote.setOffline(false)
        await first.sync(after: 1000)

        let second = mac(at: 2000)
        second.secrets.values[soniox] = "second"
        await second.turnOn()

        XCTAssertEqual(second.secrets.values[soniox], "second")
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.secret(soniox)]?.value, .secret("second"))
    }

    func testASettingRemovedOnTheOtherMacStaysRemovedWhenAStoreSavesItsDefault() async throws {
        let first = mac(), second = mac()
        first.defaults.set("option+m", forKey: meetingKey)
        await first.turnOn(); await second.turnOn()
        let key = meetingKey
        second.onReload = { defaults in if defaults.object(forKey: key) == nil { defaults.set("default", forKey: key) } }

        first.defaults.removeObject(forKey: meetingKey)
        await first.sync()
        await second.sync()
        await second.sync()
        await first.sync()

        XCTAssertNil(second.defaults.object(forKey: meetingKey))
        XCTAssertNil(first.defaults.object(forKey: meetingKey), "the store's default never comes back as an edit")
    }

    func testARestoredKeyForARemovedServerIsNotUploadedAgain() async throws {
        let first = mac(), second = mac()
        let id = UUID()
        let server = "byok.server.\(id.uuidString.lowercased()).api_key"
        let endpoint = ServerEndpoint(id: id, name: "Lab", baseURL: "https://lab.example", keyAccount: server)
        func routing(_ servers: [ServerEndpoint]) throws -> Data {
            try JSONEncoder().encode(AIRoutingState(routes: [:], migratedRoutes: [:], servers: servers, migrationVersion: 4))
        }
        first.defaults.set(try routing([endpoint]), forKey: AIRoutingStore.defaultsKey)
        first.secrets.values[server] = "server-key"
        await first.turnOn()
        // Removing the server removes its key.
        first.defaults.set(try routing([]), forKey: AIRoutingStore.defaultsKey)
        first.secrets.values[server] = nil
        await first.sync()
        let removal = try await shared()
        XCTAssertNotNil(removal.entries[SettingsSyncItem.secret(server)])
        XCTAssertNil(removal.entries[SettingsSyncItem.secret(server)]?.value)

        // An old backup on the other Mac still holds the key, without the server.
        second.secrets.values[server] = "server-key"
        await second.turnOn()
        await second.sync(after: 1000)

        XCTAssertNil(second.secrets.values[server], "joining takes the shared removal")
        let document = try await shared()
        XCTAssertNil(document.entries[SettingsSyncItem.secret(server)]?.value)
    }

    func testAKeyRemovedWhileTheJoiningWriteIsInFlightIsRemovedOnlyAsTheUsersEdit() async throws {
        let first = mac()
        first.secrets.values[soniox] = "shared"
        await first.turnOn()

        let second = mac(at: 100)
        second.defaults.set("control+m", forKey: meetingKey)
        let secondMac = second, account = soniox
        await remote.setInterject { _ in
            await MainActor.run {
                secondMac.secrets.values[account] = nil
                secondMac.service.requestSync()
            }
        }
        await second.turnOn()
        XCTAssertEqual(second.service.status, .synced(second.clock))

        // The removal was the user's own edit after receiving the key: it is
        // shared once, from the round that follows the join, never lost.
        await first.sync(after: 1000)
        XCTAssertNil(first.secrets.values[soniox])
        XCTAssertNil(second.secrets.values[soniox])
    }

    func testAReceivedKeyRemovedDuringAConflictingJoinWriteStaysRemoved() async throws {
        let first = mac()
        first.secrets.values[soniox] = "shared"
        await first.turnOn()

        let second = mac(at: 100)
        second.defaults.set("control+m", forKey: meetingKey)
        let firstMac = first, secondMac = second, account = soniox
        await remote.setInterject { _ in
            await MainActor.run {
                secondMac.clock.addTimeInterval(1)
                secondMac.secrets.values[account] = nil
                secondMac.service.requestSync()
                firstMac.defaults.set(["Whytap"], forKey: "sidekey.preferences.vocabularyTerms")
            }
            await firstMac.sync(after: 50)               // makes the joining write conflict
        }
        await second.turnOn()

        XCTAssertNil(second.secrets.values[soniox], "the user's removal survives the retried write")
        await first.sync(after: 1000)
        XCTAssertNil(first.secrets.values[soniox])
        XCTAssertEqual(second.defaults.stringArray(forKey: vocabulary), ["Whytap"])
    }

    func testAnEditSeenDuringAWriteKeepsTheTimeItWasSeen() async throws {
        let first = mac(), second = mac()
        await first.turnOn(); await second.turnOn()

        first.defaults.set("smart", forKey: mode)        // gives the next round something to write
        let firstMac = first, secondMac = second, key = meetingKey
        await remote.setInterject { _ in
            await MainActor.run {
                firstMac.clock.addTimeInterval(1)
                firstMac.defaults.set("option+m", forKey: key)
                firstMac.service.requestSync()
                secondMac.defaults.set("control+m", forKey: key)
            }
            await secondMac.sync(after: 50)
            await MainActor.run { firstMac.clock.addTimeInterval(500) }
        }
        await first.sync(after: 10)
        await second.sync(after: 1000)

        XCTAssertEqual(first.defaults.string(forKey: meetingKey), "control+m", "the later edit on the other Mac wins")
        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "control+m")
    }

    func testAValueFromBeforeJoiningNeverReplacesASharedOneEvenAfterARefusedWrite() async throws {
        let first = mac()
        first.secrets.values[soniox] = "a-key"
        await first.turnOn()

        let second = mac(at: 100)
        // The greatest possible device ID: an epoch tie would go to this Mac.
        try FileManager.default.createDirectory(at: second.ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.settingsSync.encode(SettingsSyncLedger(device: "ZZZZ")).write(to: second.ledgerURL)
        second.secrets.values[soniox] = "b-key"
        second.secrets.unwritable = [soniox]
        await second.turnOn()                            // joins, but the Keychain refuses the shared key
        second.secrets.unwritable = []
        await second.sync(after: 1000)

        XCTAssertEqual(second.secrets.values[soniox], "a-key")
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.secret(soniox)]?.value, .secret("a-key"))
    }

    func testChangingAShortcutBackAndForthDuringAWriteKeepsTheLastTime() async throws {
        let first = mac(), second = mac()
        first.defaults.set("x", forKey: meetingKey)
        await first.turnOn(); await second.turnOn()

        first.defaults.set("smart", forKey: mode)
        let firstMac = first, secondMac = second, key = meetingKey
        await remote.setInterject { _ in
            await MainActor.run {
                firstMac.clock.addTimeInterval(1)
                firstMac.defaults.set("y", forKey: key); firstMac.service.requestSync()
                firstMac.clock.addTimeInterval(1)
                firstMac.defaults.set("x", forKey: key); firstMac.service.requestSync()
                secondMac.clock.addTimeInterval(20)
                secondMac.defaults.set("z", forKey: key)
            }
            await secondMac.sync(after: 0)
            await MainActor.run {
                firstMac.clock.addTimeInterval(40)
                firstMac.defaults.set("y", forKey: key); firstMac.service.requestSync()
                firstMac.clock.addTimeInterval(500)
            }
        }
        await first.sync(after: 10)
        await second.sync(after: 1000)

        XCTAssertEqual(first.defaults.string(forKey: meetingKey), "y", "the last edit on this Mac is later than the other Mac's")
        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "y")
    }

    func testOnlyAnAppliedRestoreRejoinsWhatItReplaced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-restore-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        func reset() throws {
            var ledger = SettingsSyncLedger(device: "A"); ledger.joined = true
            try JSONEncoder.settingsSync.encode(ledger).write(to: ledgerURL)
        }
        func rejoin() throws -> [String]? {
            try JSONDecoder.settingsSync.decode(SettingsSyncLedger.self, from: Data(contentsOf: ledgerURL)).rejoin
        }

        try reset()
        try SettingsSyncService.restoreWillStart(rejoining: ["pref:", "key:"], ledgerURL: ledgerURL)
        SettingsSyncService.restoreFinished(applied: false, ledgerURL: ledgerURL)
        SettingsSyncService.resolveInterruptedRestore(ledgerURL: ledgerURL)
        XCTAssertNil(try rejoin(), "a rolled back restore changes nothing")

        try SettingsSyncService.restoreWillStart(rejoining: ["pref:"], ledgerURL: ledgerURL)
        SettingsSyncService.restoreFinished(applied: true, ledgerURL: ledgerURL)
        XCTAssertEqual(try rejoin(), ["pref:"], "only the replaced section joins again")

        try reset()
        try SettingsSyncService.restoreWillStart(rejoining: [], ledgerURL: ledgerURL)
        SettingsSyncService.restoreFinished(applied: true, ledgerURL: ledgerURL)
        XCTAssertNil(try rejoin(), "a restore without settings or keys leaves sync alone")

        try SettingsSyncService.restoreWillStart(rejoining: ["key:"], ledgerURL: ledgerURL)  // the app stopped mid-restore
        SettingsSyncService.resolveInterruptedRestore(ledgerURL: ledgerURL)
        XCTAssertEqual(try rejoin(), ["key:"], "a finished restore whose marker survived counts as applied")
        let legacy = try JSONDecoder.settingsSync.decode(SettingsSyncLedger.self, from: Data(contentsOf: ledgerURL))
        XCTAssertTrue(legacy.rejoins(SettingsSyncItem.secret(soniox)))
        XCTAssertFalse(legacy.rejoins(SettingsSyncItem.preference(mode)))
    }

    func testARestoreResumedWithoutItsPlanKeepsItsOwnItems() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-restore-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        let marker = directory.appendingPathComponent("restore-in-progress")

        let item = SettingsSyncItem.preference(meetingKey)
        try SettingsSyncService.restoreWillStart(rejoining: [item], ledgerURL: ledgerURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "no ledger, nothing to protect")

        var ledger = SettingsSyncLedger(device: "A"); ledger.joined = true
        try JSONEncoder.settingsSync.encode(ledger).write(to: ledgerURL)
        try SettingsSyncService.restoreWillStart(rejoining: [item], ledgerURL: ledgerURL)
        // Relaunched after a crash past the plan's removal: use the durable marker.
        SettingsSyncService.resolveInterruptedRestore(ledgerURL: ledgerURL)
        let resumed = try JSONDecoder.settingsSync.decode(SettingsSyncLedger.self, from: Data(contentsOf: ledgerURL))
        XCTAssertEqual(resumed.rejoin, [item])
        XCTAssertTrue(resumed.rejoins(item))
        XCTAssertFalse(resumed.rejoins(item + "Suffix"))
    }

    func testAMarkerThatCannotBeWrittenStopsTheRestore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-restore-" + UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        try JSONEncoder.settingsSync.encode(SettingsSyncLedger(device: "A")).write(to: ledgerURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        XCTAssertThrowsError(try SettingsSyncService.restoreWillStart(
            rejoining: [SettingsSyncItem.secret(soniox)], ledgerURL: ledgerURL))
    }

    func testARestoredValueEqualToAnUnsyncedEditTakesTheSharedValue() async throws {
        let first = mac(), second = mac()
        second.defaults.set("x", forKey: meetingKey)
        await second.turnOn(); await first.turnOn()      // shared: x
        first.defaults.set("y", forKey: meetingKey)
        await first.sync(after: 10)                       // shared: y
        await second.sync(after: 10)                      // second agrees on y

        await remote.setOffline(true)
        second.defaults.set("x", forKey: meetingKey)      // back to x while offline: a late edit time
        await second.sync(after: 100)
        try SettingsSyncService.restoreWillStart(rejoining: [SettingsSyncItem.preference(meetingKey)], ledgerURL: second.ledgerURL)
        second.defaults.set("x", forKey: meetingKey)      // the backup holds x too
        SettingsSyncService.restoreFinished(applied: true, ledgerURL: second.ledgerURL)
        await remote.setOffline(false)
        await second.sync(after: 10)

        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "y", "a restored value never replaces a newer shared one")
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(meetingKey)]?.value, .preference(.string("y")))
    }

    func testRestoringOnlySettingsKeepsAKeyRemovedWhileOffline() async throws {
        let first = mac(), second = mac()
        second.secrets.values[soniox] = "a-key"
        second.defaults.set("fast", forKey: mode)
        await second.turnOn(); await first.turnOn()

        await remote.setOffline(true)
        second.secrets.values[soniox] = nil              // removed while GitHub is unreachable
        await second.sync(after: 10)
        first.defaults.set("smart", forKey: mode)
        await remote.setOffline(false)
        await first.sync(after: 10)

        // A settings-only restore on the second Mac puts back an old mode.
        try SettingsSyncService.restoreWillStart(rejoining: [SettingsSyncItem.preference(mode)], ledgerURL: second.ledgerURL)
        second.defaults.set("fast", forKey: mode)
        SettingsSyncService.restoreFinished(applied: true, ledgerURL: second.ledgerURL)
        await second.sync(after: 1000)
        await first.sync(after: 10)

        XCTAssertEqual(second.defaults.string(forKey: mode), "smart", "restored settings take the shared values")
        XCTAssertNil(second.secrets.values[soniox], "the key removal survives a restore that did not include keys")
        XCTAssertNil(first.secrets.values[soniox])
        let document = try await shared()
        XCTAssertNil(document.entries[SettingsSyncItem.secret(soniox)]?.value)
    }

    func testHotkeysRestorePreservesOfflineEditsOutsideTheArchive() async throws {
        let first = mac(), second = mac()
        let newHotkey = "hotkeys.googleSearchTextShortcut"
        first.defaults.set("fast", forKey: mode)
        first.defaults.set("shared-shortcut", forKey: meetingKey)
        first.defaults.set("shared-search", forKey: newHotkey)
        await first.turnOn(); await second.turnOn()

        await remote.setOffline(true)
        second.defaults.set("smart", forKey: mode)
        second.defaults.set("local-search", forKey: newHotkey)
        await second.sync(after: 10)

        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        var environment = target.environment()
        environment.defaults = second.defaults
        let oldSnapshot = ConfigBackupSnapshot(reason: "Old hotkeys", preferences: [:], knownKeys: [meetingKey])
        let (archive, group) = try BackupSettingsBlockRestore.archive(oldSnapshot, section: .hotkeys, key: key, directory: target.root)
        try await ArtifactBackupEngine(environment: environment).stageRestore(from: archive, key: key, sections: [group])
        let outcome = try environment.transaction().applyIfPending { items in
            XCTAssertEqual(items, [SettingsSyncItem.preference(meetingKey)])
            try SettingsSyncService.restoreWillStart(rejoining: items, ledgerURL: second.ledgerURL)
        }
        XCTAssertEqual(outcome?.state, .applied)
        XCTAssertNil(second.defaults.object(forKey: meetingKey), "a known but absent hotkey is reset")
        SettingsSyncService.resolveInterruptedRestore(ledgerURL: second.ledgerURL)

        await remote.setOffline(false)
        await second.sync()
        await first.sync()

        XCTAssertEqual(second.defaults.string(forKey: meetingKey), "shared-shortcut")
        XCTAssertEqual(first.defaults.string(forKey: mode), "smart")
        XCTAssertEqual(first.defaults.string(forKey: newHotkey), "local-search")
        XCTAssertEqual(second.defaults.string(forKey: mode), "smart")
        XCTAssertEqual(second.defaults.string(forKey: newHotkey), "local-search")
    }

    func testTurningSyncOffAndOnQuicklyStillSyncs() async throws {
        let first = mac()
        first.defaults.set("smart", forKey: mode)
        first.service.setEnabled(true)
        first.service.setEnabled(false)
        first.service.setEnabled(true)
        await first.service.syncNow()
        XCTAssertEqual(first.service.status, .synced(first.clock))
        let document = try await shared()
        XCTAssertEqual(document.entries[SettingsSyncItem.preference(mode)]?.value, .preference(.string("smart")))
    }

    // MARK: Envelope

    func testEnvelopeDetectsTamperingAndNewerFormats() throws {
        let document = SettingsSyncDocument(entries: ["key:" + soniox: .init(value: .secret("s"), modifiedAt: Date(timeIntervalSince1970: 1_800_000_000.123), device: "A")])
        var sealed = try SettingsSyncEnvelope.seal(document, key: key)
        XCTAssertEqual(try SettingsSyncEnvelope.open(sealed, key: key), document)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: sealed) as? [String: Any])
        var bytes = try XCTUnwrap(Data(base64Encoded: object["sealed"] as! String))
        bytes[bytes.count - 1] ^= 0xFF
        object["sealed"] = bytes.base64EncodedString()
        sealed = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try SettingsSyncEnvelope.open(sealed, key: key)) {
            XCTAssertEqual($0 as? SettingsSyncEnvelope.Failure, .damaged)
        }

        object["version"] = 2
        XCTAssertThrowsError(try SettingsSyncEnvelope.open(try JSONSerialization.data(withJSONObject: object), key: key)) {
            XCTAssertEqual($0 as? SettingsSyncEnvelope.Failure, .newerFormat)
        }
    }

    // MARK: GitHub Contents API

    func testGitHubFileIsReadConditionallyAndWrittenWithItsSHA() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        StubURLProtocol.reset()
        defer { StubURLProtocol.reset() }
        let payload = Data("sealed-bytes".utf8)
        var stored: Data?
        StubURLProtocol.handler = { request in
            if request.url?.path == "/repos/developer/Exodia-Backup" {
                return (200, [:], try JSONSerialization.data(withJSONObject: ["name": "Exodia-Backup", "private": true]))
            }
            XCTAssertEqual(request.url?.path, "/repos/developer/Exodia-Backup/contents/whytap-sync/settings.v1.json")
            if request.httpMethod == "PUT" {
                let body = try JSONSerialization.jsonObject(with: StubURLProtocol.capturedBodies.last!) as! [String: Any]
                if stored != nil, body["sha"] as? String != "abc" { return (409, [:], Data()) }
                stored = Data(base64Encoded: body["content"] as! String)
                return (stored == nil ? 422 : 200, [:], try JSONSerialization.data(withJSONObject: ["content": ["sha": "abc"]]))
            }
            guard let stored else { return (404, [:], Data()) }
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"e1\"" { return (304, [:], Data()) }
            let base64 = stored.base64EncodedString().enumerated().map { $0.offset % 60 == 59 ? "\($0.element)\n" : "\($0.element)" }.joined()
            return (200, ["ETag": "\"e1\""], try JSONSerialization.data(withJSONObject: [
                "sha": "abc", "content": base64, "encoding": "base64", "size": stored.count]))
        }
        let transport = try GitHubBackupTransport(token: "token", owner: "developer", session: session)

        let missing = try await transport.fetchSyncFile(path: "whytap-sync/settings.v1.json", etag: nil)
        XCTAssertEqual(missing, .missing)
        let created = try await transport.putSyncFile(path: "whytap-sync/settings.v1.json", data: payload, sha: nil)
        XCTAssertEqual(created, "abc")
        let found = try await transport.fetchSyncFile(path: "whytap-sync/settings.v1.json", etag: nil)
        XCTAssertEqual(found, .found(data: payload, sha: "abc", etag: "\"e1\""))
        let notModified = try await transport.fetchSyncFile(path: "whytap-sync/settings.v1.json", etag: "\"e1\"")
        XCTAssertEqual(notModified, .notModified)
        do {
            _ = try await transport.putSyncFile(path: "whytap-sync/settings.v1.json", data: payload, sha: "stale")
            XCTFail("a stale SHA must not overwrite the file")
        } catch {
            XCTAssertEqual(error as? SettingsSyncFailure, .conflict)
        }
    }
}

/// Stores that keep their own copy pick up values another Mac wrote.
@MainActor
final class SettingsSyncLiveReloadTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "settings-sync-reload-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    func testRoutingStoreReadsAnotherMacsRoutes() throws {
        let store = AIRoutingStore(defaults: defaults)
        XCTAssertNil(store.route(for: .translation))
        let route = FeatureRoute(account: .anthropic, model: "claude-opus-5-5")
        let state = AIRoutingState(routes: [AIFeature.translation.rawValue: route], migratedRoutes: [:], servers: [], migrationVersion: 4)
        defaults.set(try JSONEncoder().encode(state), forKey: AIRoutingStore.defaultsKey)

        store.reloadFromDefaults()

        XCTAssertEqual(store.route(for: .translation), route)
    }

    func testHotkeysPublishOnlyWhatChanged() {
        let preferences = HotkeyPreferences(defaults: defaults)
        let replacement = HotkeyConfiguration.defaults.agentCloseShortcut
        XCTAssertNotEqual(preferences.meetingRecordShortcut, replacement)
        var published = 0
        let subscription = preferences.$agentTextShortcut.dropFirst().sink { _ in published += 1 }
        defaults.set(replacement.rawValue, forKey: "hotkeys.meetingRecordShortcut")

        preferences.reloadFromDefaults()

        XCTAssertEqual(preferences.meetingRecordShortcut, replacement)
        XCTAssertEqual(published, 0, "an unchanged shortcut is not reassigned, so its hotkey is not rebuilt")
        subscription.cancel()
    }

    func testLiveReloadReadsBothToolListsWithExplicitEdgeFirst() {
        let store = HoverLayoutStore(defaults: defaults)
        let vocabulary = VocabularyCache(defaults: defaults)
        func reload(_ key: String) {
            SettingsSyncLiveReload.reload(items: [SettingsSyncItem.preference(key)], defaults: defaults,
                                          vocabulary: vocabulary, hoverStore: store)
        }
        defaults.set([String](), forKey: HoverLayoutStore.edgeKey)
        reload(HoverLayoutStore.edgeKey)
        XCTAssertEqual(store.edgeTools, [])
        defaults.set(["monitor", "notes"], forKey: HoverLayoutStore.defaultsKey)
        reload(HoverLayoutStore.defaultsKey)
        XCTAssertEqual(store.edgeTools, [])
        defaults.removeObject(forKey: HoverLayoutStore.edgeKey)
        reload(HoverLayoutStore.edgeKey)
        XCTAssertEqual(store.edgeTools, [.monitor, .notes, .settings])
    }

    func testToolboxLayoutReloads() {
        let store = HoverLayoutStore(defaults: defaults)
        let original = store.slots
        let reordered = [original[1], original[0]] + original.dropFirst(2)
        defaults.set(reordered.map(\.rawValue), forKey: HoverLayoutStore.defaultsKey)

        store.reloadFromDefaults()

        XCTAssertEqual(store.slots, reordered)
    }
}
