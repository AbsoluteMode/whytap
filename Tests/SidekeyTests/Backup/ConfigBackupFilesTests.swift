import CryptoKit
import XCTest
@testable import Sidekey

final class ConfigBackupFilesTests: XCTestCase {
    func testPrivateAtomicVersionsSurviveAnUnreadableSibling() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try ConfigBackupFiles.ensurePrivateDirectory(root)
        let store = ConfigBackupFiles(root: root)
        let key = ConfigBackupArchive.makeKey()
        let snapshot = ConfigBackupSnapshot(reason: "Saved version", preferences: [:])
        let url = try await store.save(ConfigBackupArchive.seal(snapshot, key: key), id: snapshot.id)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        let invalid = root.appendingPathComponent(UUID().uuidString + ".exodiabackup")
        try Data("damaged".utf8).write(to: invalid)
        let loaded = try await store.load(key: key)
        XCTAssertEqual(loaded, [snapshot])
        try await store.prune(removing: [snapshot.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.path))
    }

    func testRejectsSymlinkForReadingAndWriting() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let victim = root.appendingPathComponent("unchanged.txt")
        try Data("unchanged".utf8).write(to: victim)
        let id = UUID()
        let link = root.appendingPathComponent(id.uuidString.lowercased() + ".exodiabackup")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)
        let store = ConfigBackupFiles(root: root)
        do { _ = try await store.save(Data("replace".utf8), id: id); XCTFail("Must reject symbolic links") }
        catch {}
        do { _ = try await store.read(link); XCTFail("Must reject symbolic links") }
        catch {}
        XCTAssertEqual(try String(contentsOf: victim), "unchanged")
    }

    func testTwoDevicesKeepIndependentVersionFiles() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try ConfigBackupFiles.ensurePrivateDirectory(root)
        let store = ConfigBackupFiles(root: root)
        let first = try await store.save(Data([1]), id: UUID())
        let second = try await store.save(Data([2]), id: UUID())
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
    }
    func testRecoveryRetainsHistoryWrittenWithThePreviousLocalKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ConfigBackupFiles(root: root)
        let firstKey = ConfigBackupArchive.makeKey(), secondKey = ConfigBackupArchive.makeKey()
        let first = ConfigBackupSnapshot(reason: "Before recovery", preferences: [:])
        let second = ConfigBackupSnapshot(reason: "After recovery", preferences: ["sidekey.models.byokProvider": .string("soniox")])
        _ = try await files.save(ConfigBackupArchive.seal(first, key: firstKey), id: first.id)
        _ = try await files.save(ConfigBackupArchive.seal(second, key: secondKey), id: second.id)
        let versions = try await files.load(keys: [firstKey, secondKey])
        XCTAssertEqual(Set(versions.map(\.id)), [first.id, second.id])
    }

    func testHistoryScanChecksEachFileAndUsesOnlyTheSuppliedKeys() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ConfigBackupFiles(root: root)
        let previousKey = ConfigBackupArchive.makeKey()
        let currentKey = ConfigBackupArchive.makeKey()
        var old = ConfigBackupSnapshot(createdAt: Date(timeIntervalSinceReferenceDate: 1),
                                       reason: "Legacy", preferences: [:])
        old.schemaVersion = 1
        old.knownKeys = nil
        let current = ConfigBackupSnapshot(createdAt: Date(timeIntervalSinceReferenceDate: 2),
                                           reason: "Today", preferences: ["setting": .string("☁️")])
        _ = try await files.save(ConfigBackupArchive.seal(old, key: previousKey), id: old.id)
        let data = try ConfigBackupArchive.seal(current, key: currentKey)
        let url = try await files.save(data, id: current.id)
        let envelope = try ConfigBackupArchive.readEnvelope(data)
        var wrongFormat = envelope
        wrongFormat.format = "other"
        var unsupported = envelope
        unsupported.version += 1
        var modified = envelope.sealed
        modified[modified.startIndex] ^= 1
        let encoder = JSONEncoder()
        var badData = try [
            encoder.encode(wrongFormat),
            encoder.encode(unsupported),
            encoder.encode(ConfigBackupEnvelope(keyID: envelope.keyID, sealed: modified)),
            encoder.encode(ConfigBackupEnvelope(keyID: ConfigBackupArchive.keyID(previousKey), sealed: envelope.sealed)),
            ConfigBackupArchive.seal(current, key: ConfigBackupArchive.makeKey()),
            Data("damaged".utf8), Data(repeating: 0, count: ConfigBackupArchive.maxBytes + 1)
        ]
        for version in [0, ConfigBackupSnapshot.version + 1] {
            var unsupported = current
            unsupported.schemaVersion = version
            badData.append(try ConfigBackupArchive.seal(unsupported, key: currentKey))
        }
        let shortKeys = [16, 24].map { Data(repeating: 1, count: $0) }
        for shortKey in shortKeys {
            // Even an authenticated file must use the required 32-byte history key.
            let id = ConfigBackupArchive.keyID(shortKey)
            let box = try AES.GCM.seal(encoder.encode(current), using: SymmetricKey(data: shortKey),
                                       authenticating: Data("exodia.settings.v1:\(id)".utf8))
            badData.append(try encoder.encode(ConfigBackupEnvelope(keyID: id, sealed: XCTUnwrap(box.combined))))
        }
        for data in badData { try data.write(to: root.appendingPathComponent(UUID().uuidString + ".exodiabackup")) }

        let keys = [currentKey, previousKey, currentKey, Data()] + shortKeys
        let all = try await files.load(keys: keys)
        XCTAssertEqual(all, [current, old])
        let limited = try await files.load(key: previousKey)
        XCTAssertEqual(limited, [old])
        let none = try await files.load(keys: [])
        XCTAssertTrue(none.isEmpty)
        try Data("changed".utf8).write(to: url)
        let afterChange = try await files.load(keys: keys)
        XCTAssertEqual(afterChange, [old])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2 + badData.count)
    }
}
