#if WHYTAP_OWNER_SWITCH_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerSwitchLogTests: XCTestCase {
    private struct Event: Encodable, Sendable {
        let sequence: Int
        let at = Date(timeIntervalSince1970: 0)
    }

    private func fixture() throws -> URL {
        // Avoid the /tmp symlink. The writer rejects symlinks in every path component.
        let directory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testAppendsOrderedISO8601RowsToPrivateFileAndSkipsEncodingFailures() throws {
        let directory = try fixture()
        let file = directory.appendingPathComponent("events.jsonl")
        let log = OwnerSwitchLog(directory: directory)
        XCTAssertTrue(log.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        log.append(Event(sequence: 1))
        log.append(Double.nan)
        log.append(Event(sequence: 2))
        log.flush()

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let data = try Data(contentsOf: file)
        XCTAssertEqual(data.last, 0x0A)
        struct Row: Decodable {
            let sequence: Int
            let at: String
        }
        let rows = try data.dropLast().split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { try JSONDecoder().decode(Row.self, from: $0) }
        XCTAssertEqual(rows.map(\.sequence), [1, 2])
        XCTAssertEqual(rows.map(\.at), Array(repeating: "1970-01-01T00:00:00Z", count: 2))
    }

    private func attemptWrite(_ log: OwnerSwitchLog) {
        log.append(Event(sequence: 1))
        log.flush()
    }

    func testRechecksExistingPrivateDirectoryAndRejectsDirectorySymlinks() throws {
        let root = try fixture()
        let directory = root.appendingPathComponent("journal", isDirectory: true)
        let file = directory.appendingPathComponent("events.jsonl")
        let fm = FileManager.default
        let log = OwnerSwitchLog(directory: directory)
        XCTAssertFalse(log.isEnabled)
        attemptWrite(log)
        XCTAssertFalse(fm.fileExists(atPath: directory.path))

        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(log.isEnabled)
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: directory)
        let linked = OwnerSwitchLog(directory: alias)
        XCTAssertFalse(linked.isEnabled)
        attemptWrite(linked)
        XCTAssertFalse(fm.fileExists(atPath: file.path))

        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: directory.path)
        attemptWrite(log)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertFalse(log.isEnabled)
    }

    func testRejectsSymlinksHardLinksAndSharedFilesWithoutModifyingTarget() throws {
        let directory = try fixture()
        let file = directory.appendingPathComponent("events.jsonl")
        let target = directory.appendingPathComponent("target")
        let fm = FileManager.default
        let log = OwnerSwitchLog(directory: directory)
        let original = Data("original".utf8)
        try original.write(to: target)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        attemptWrite(log)
        XCTAssertEqual(try Data(contentsOf: target), original)

        try fm.removeItem(at: file)
        try fm.linkItem(at: target, to: file)
        attemptWrite(log)
        XCTAssertEqual(try Data(contentsOf: target), original)

        try fm.removeItem(at: target)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        attemptWrite(log)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
#endif
