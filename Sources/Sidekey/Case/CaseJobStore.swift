import CryptoKit
import Darwin
import Foundation
import WhytapCaseKit

/// Only the approval's bindings live here. The script and key values are
/// looked up again for every invocation and never stored with a grant.
struct CaseJobGrant: Codable, Equatable, Sendable {
    let spec: CaseJobSpec
    let projectID: UUID
    let keyIDs: [String: UUID]
    let digest: Data

    fileprivate var isValid: Bool {
        spec.isValid && digest.count == SHA256.byteCount &&
            keyIDs.count == spec.keys.count && Set(keyIDs.keys) == Set(spec.keys) &&
            Set(keyIDs.values).count == keyIDs.count
    }
}

/// A separate local Keychain account keeps machine-specific approvals out of
/// the vault and its backups. Never use a cached permission on a failed read.
@MainActor
final class CaseJobStore {
    nonisolated static let account = "case.background_jobs.v1"
    private let store: any TokenStore
    private let key: () throws -> SymmetricKey?
    private enum Failure: Error { case invalidGrants, keyUnavailable, writeNotConfirmed }

    init(store: any TokenStore = KeychainStore(account: CaseJobStore.account),
         key: @escaping () throws -> SymmetricKey? = { try CaseVaultKeyStore().readKeyForScheduledRun() }) {
        self.store = store
        self.key = key
    }

    func all() throws -> [CaseJobGrant] {
        guard let encoded = try store.read() else { return [] }
        return try open(encoded, using: sealingKey())
    }

    func allForScheduledRun() throws -> [CaseJobGrant] {
        guard let encoded = try store.read(interactionAllowed: false) else { return [] }
        return try open(encoded, using: sealingKey())
    }

    func replace(_ jobs: [CaseJobGrant]) throws {
        try validate(jobs)
        let current = try store.read()
        if current == nil && jobs.isEmpty { return }
        let material = try sealingKey()
        if let current, try open(current, using: material) == jobs { return }

        let expected: String?
        if jobs.isEmpty {
            try store.delete()
            expected = nil
        } else {
            let data = try JSONEncoder().encode(jobs)
            guard let box = try AES.GCM.seal(data, using: material).combined
            else { throw Failure.invalidGrants }
            let encoded = box.base64EncodedString()
            try store.save(encoded)
            expected = encoded
        }
        guard try store.read() == expected else { throw Failure.writeNotConfirmed }
    }

    // A login Keychain lookup by name alone does not establish who created
    // the item. Accept only records authenticated by this Mac's vault key,
    // with an independent encryption domain for this service and format.
    private func sealingKey() throws -> SymmetricKey {
        guard let existing = try key(), existing.bitCount == 256 else { throw Failure.keyUnavailable }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: existing,
                                      salt: Data(BuildConfig.keychainService.utf8),
                                      info: Data(Self.account.utf8), outputByteCount: 32)
    }

    private func open(_ encoded: String, using material: SymmetricKey) throws -> [CaseJobGrant] {
        guard let bytes = Data(base64Encoded: encoded) else { throw Failure.invalidGrants }
        let box = try AES.GCM.SealedBox(combined: bytes)
        let data = try AES.GCM.open(box, using: material)
        let jobs = try JSONDecoder().decode([CaseJobGrant].self, from: data)
        try validate(jobs)
        return jobs
    }

    private func validate(_ jobs: [CaseJobGrant]) throws {
        guard jobs.allSatisfy(\.isValid), Set(jobs.map(\.spec.label)).count == jobs.count
        else { throw Failure.invalidGrants }
    }
}

/// Review, digest comparison and execution must use the same bytes. In
/// particular, the executor must never ask the shell to reopen the path.
struct CaseJobScript: Equatable, Sendable {
    let data: Data
    let digest: Data
    private enum Failure: Error { case invalidScript }

    static func read(path: String) throws -> CaseJobScript {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Failure.invalidScript }
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        guard fd >= 0 else { throw Failure.invalidScript }
        defer { close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_uid == getuid(), before.st_mode & (S_IWGRP | S_IWOTH) == 0,
              before.st_size > 0, before.st_size <= CaseJobSpec.maxScriptBytes
        else { throw Failure.invalidScript }

        var bytes = Data(count: Int(before.st_size))
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        var after = stat()
        guard count == bytes.count, fstat(fd, &after) == 0,
              before.st_size == after.st_size, before.st_uid == after.st_uid,
              before.st_mode == after.st_mode,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              CaseJobSpec.validScript(bytes)
        else { throw Failure.invalidScript }
        return CaseJobScript(data: bytes, digest: Data(SHA256.hash(data: bytes)))
    }
}
