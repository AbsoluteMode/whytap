import CryptoKit
import Darwin
import LocalAuthentication
import Security
import WhytapCaseKit
import XCTest
@testable import Sidekey

// Shared test broker backend. Its reads are always local and in memory.
extension MemoryTokenStore {
    func read(interactionAllowed: Bool) throws -> String? { try read() }
}

private final class JobTokens: TokenStore {
    enum Failure: Error { case unavailable }

    var stored: String?
    var failRead = false
    var failWrite = false
    var ignoreWrite = false
    var failReadback = false
    var writes = 0
    var readModes: [Bool] = []
    var denySilentRead = false

    func read(interactionAllowed: Bool) throws -> String? {
        readModes.append(interactionAllowed)
        if denySilentRead && !interactionAllowed { throw Failure.unavailable }
        return try read()
    }

    func read() throws -> String? {
        if failRead { throw Failure.unavailable }
        return stored
    }

    func save(_ token: String) throws { try write(token) }
    func delete() throws { try write(nil) }

    private func write(_ value: String?) throws {
        writes += 1
        if failWrite { throw Failure.unavailable }
        if !ignoreWrite { stored = value }
        if failReadback { failRead = true }
    }
}

final class CaseJobStoreTests: XCTestCase {
    private let localKey = SymmetricKey(size: .bits256)

    private func grant(label: String = "example.refresh",
                       ids: [String: UUID] = ["A_TOKEN": UUID(), "B_TOKEN": UUID()],
                       digest: Data = Data(repeating: 7, count: 32)) -> CaseJobGrant {
        let spec = CaseJobSpec(label: label, project: "example / dev", keys: ["A_TOKEN", "B_TOKEN"],
                               script: "/Users/example/refresh.sh")
        return CaseJobGrant(spec: spec, projectID: UUID(), keyIDs: ids, digest: digest)
    }

    func test_keychain_reads_have_a_fresh_noninteractive_context_only_for_scheduled_runs() throws {
        let vault = CaseVaultKeyStore()
        let key = kSecUseAuthenticationContext as String
        let first = try XCTUnwrap(KeychainStore.dataReadQuery([:], interactionAllowed: false)[key] as? LAContext)
        let second = try XCTUnwrap(vault.makeReadQueryForTesting(interactionAllowed: false)[key] as? LAContext)
        XCTAssertTrue(first.interactionNotAllowed)
        XCTAssertTrue(second.interactionNotAllowed)
        XCTAssertFalse(first === second)
        XCTAssertNil(KeychainStore.dataReadQuery([:], interactionAllowed: true)[key])
        XCTAssertNil(vault.makeReadQueryForTesting()[key])
    }

    @MainActor
    func test_scheduled_grant_read_never_retries_with_interaction() async throws {
        let tokens = JobTokens()
        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        let jobs = [grant()]
        try store.replace(jobs)
        XCTAssertEqual(try store.allForScheduledRun(), jobs)
        tokens.denySilentRead = true
        XCTAssertThrowsError(try store.allForScheduledRun())
        XCTAssertEqual(tokens.readModes, [false, false])
        XCTAssertEqual(try store.all(), jobs)
    }

    @MainActor
    func test_failed_readback_after_successful_save_or_revoke_reports_failure() async throws {
        let tokens = JobTokens()
        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        let jobs = [grant()]
        tokens.failReadback = true
        XCTAssertThrowsError(try store.replace(jobs))
        XCTAssertThrowsError(try store.allForScheduledRun())
        tokens.failRead = false
        XCTAssertEqual(try store.all(), jobs)
        XCTAssertThrowsError(try store.replace([]))
        XCTAssertThrowsError(try store.allForScheduledRun())
        tokens.failRead = false
        XCTAssertEqual(try store.all(), [])
    }

    @MainActor
    func test_local_grants_round_trip_without_creating_on_read() async throws {
        let tokens = JobTokens()
        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        XCTAssertFalse(ConfigBackupRegistry.isCredentialAccount(CaseJobStore.account))
        XCTAssertEqual(try store.all(), [])
        XCTAssertEqual(tokens.writes, 0)
        let jobs = [grant(), grant(label: "example.other")]
        try store.replace(jobs)
        let reopened = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        XCTAssertEqual(try reopened.all(), jobs)
        try reopened.replace([])
        XCTAssertEqual(try store.all(), [])
        XCTAssertNil(tokens.stored)
    }

    @MainActor
    func test_missing_record_does_not_fetch_key_and_untrusted_records_fail_closed() async throws {
        let tokens = JobTokens()
        var reads = 0
        let absent = CaseJobStore(store: tokens, key: { reads += 1; return nil })
        XCTAssertEqual(try absent.all(), [])
        XCTAssertEqual(reads, 0)
        let jobs = [grant()]
        XCTAssertThrowsError(try absent.replace(jobs))
        XCTAssertNil(tokens.stored)

        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        try store.replace(jobs)
        let encoded = try XCTUnwrap(tokens.stored)
        XCTAssertFalse(encoded.contains(jobs[0].spec.label))
        XCTAssertThrowsError(try absent.all())
        let elsewhere = CaseJobStore(store: tokens, key: { SymmetricKey(size: .bits256) })
        XCTAssertThrowsError(try elsewhere.all())
        XCTAssertThrowsError(try elsewhere.replace([]))
        XCTAssertEqual(tokens.stored, encoded)

        var modified = try XCTUnwrap(Data(base64Encoded: encoded))
        modified[modified.count - 1] ^= 1
        tokens.stored = modified.base64EncodedString()
        XCTAssertThrowsError(try store.all())
        tokens.stored = try JSONEncoder().encode(jobs).base64EncodedString()
        XCTAssertThrowsError(try store.all())
    }

    @MainActor
    func test_unavailable_or_damaged_store_never_falls_back_to_cached_permissions() async throws {
        let tokens = JobTokens()
        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        let jobs = [grant()]
        try store.replace(jobs)
        tokens.failRead = true
        XCTAssertThrowsError(try store.all())
        XCTAssertThrowsError(try store.replace([]))
        tokens.failRead = false
        tokens.failWrite = true
        XCTAssertThrowsError(try store.replace([]))
        XCTAssertThrowsError(try store.replace([grant()]))
        XCTAssertEqual(try store.all(), jobs)
        tokens.failWrite = false
        tokens.ignoreWrite = true
        XCTAssertThrowsError(try store.replace([]))
        tokens.stored = "invalid"
        XCTAssertThrowsError(try store.all())
        XCTAssertThrowsError(try store.replace(jobs))
    }

    @MainActor
    func test_rejects_ambiguous_or_incomplete_bindings_on_read_and_write() async throws {
        let tokens = JobTokens()
        let store = CaseJobStore(store: tokens, key: { [localKey] in localKey })
        let duplicate = UUID()
        for bad in [
            [grant(), grant()],
            [grant(label: "")],
            [grant(ids: ["A_TOKEN": UUID()])],
            [grant(ids: ["A_TOKEN": UUID(), "C_TOKEN": UUID()])],
            [grant(ids: ["A_TOKEN": duplicate, "B_TOKEN": duplicate])],
            [grant(digest: Data(repeating: 1, count: 31))]
        ] {
            tokens.stored = nil
            XCTAssertThrowsError(try store.replace(bad))
            tokens.stored = String(decoding: try JSONEncoder().encode(bad), as: UTF8.self)
            XCTAssertThrowsError(try store.all())
        }
        XCTAssertEqual(tokens.writes, 0)
    }

    private func temporaryDirectory() throws -> URL {
        // Foundation can retain the /var symlink in a temporary URL.
        let path = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(path) }
        let dir = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    func test_digest_covers_the_exact_snapshot_including_whitespace_and_final_newline() throws {
        let url = try temporaryDirectory().appendingPathComponent("job.sh")
        let contents = Data("#!/bin/sh\n\t# Проверка\nexit 0\n".utf8)
        try contents.write(to: url)
        XCTAssertEqual(chmod(url.path, 0o600), 0)
        let original = try CaseJobScript.read(path: url.path)
        try (contents + Data([10])).write(to: url)
        let edited = try CaseJobScript.read(path: url.path)
        XCTAssertEqual(original.data, contents)
        XCTAssertEqual(original.digest, Data(SHA256.hash(data: contents)))
        XCTAssertNotEqual(original.digest, edited.digest)
        XCTAssertThrowsError(try CaseJobScript.read(path: url.path + "\0suffix"))
    }

    func test_script_limit_and_strict_shell_header_and_text() throws {
        let url = try temporaryDirectory().appendingPathComponent("job.sh")
        let header = Data("#!/bin/sh\n".utf8)
        let full = header + Data(repeating: 32, count: 65_536 - header.count)
        try full.write(to: url)
        XCTAssertEqual(chmod(url.path, 0o600), 0)
        XCTAssertEqual(try CaseJobScript.read(path: url.path).data, full)
        for invalid in [full + Data([10]), Data(), Data("#!/bin/bash\n".utf8),
                        Data("#!/bin/sh -e\n".utf8), Data("#!/bin/sh\r\n".utf8),
                        header + Data([0]), header + Data([0xFF]),
                        header + Data("echo\u{202E} hidden\n".utf8)] {
            try invalid.write(to: url)
            XCTAssertThrowsError(try CaseJobScript.read(path: url.path))
        }
    }

    func test_rejects_writable_by_others_links_in_any_component_and_non_regular_files() throws {
        let dir = try temporaryDirectory()
        let folder = dir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("job.sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        for mode: mode_t in [0o620, 0o602] {
            XCTAssertEqual(chmod(file.path, mode), 0)
            XCTAssertThrowsError(try CaseJobScript.read(path: file.path))
        }
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        XCTAssertNoThrow(try CaseJobScript.read(path: file.path))
        let fileLink = dir.appendingPathComponent("file-link")
        let directoryLink = dir.appendingPathComponent("dir-link")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: file)
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: folder)
        let fifo = dir.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        for bad in [fileLink, directoryLink.appendingPathComponent("job.sh"), folder, fifo] {
            XCTAssertThrowsError(try CaseJobScript.read(path: bad.path))
        }
    }
}
