#if WHYTAP_OWNER_CASE_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerCaseLogTests: XCTestCase {
    private func fixture() throws -> URL {
        // The writer refuses the /tmp symlink, including in ancestor directories.
        let directory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func attemptWrite(_ log: OwnerCaseLog) {
        log.append(.start(build: 123))
        log.flush()
    }

    func testAppendsOrderedEventsWithUTCMillisecondsToPrivateFile() throws {
        let directory = try fixture()
        let file = directory.appendingPathComponent("events.jsonl")
        let log = OwnerCaseLog(directory: directory)
        XCTAssertTrue(log.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        log.append(.start(build: 123))
        log.append(.start(build: 124))
        log.flush()

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let data = try Data(contentsOf: file)
        XCTAssertEqual(data.last, 0x0A)
        struct Row: Decodable {
            let build: Int
            let event: String
            let at: String
        }
        let rows = try data.dropLast().split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { try JSONDecoder().decode(Row.self, from: $0) }
        XCTAssertEqual(rows.map(\.build), [123, 124])
        for row in rows {
            XCTAssertEqual(row.event, "start")
            XCTAssertNotNil(row.at.range(of: #"\.\d{3}Z$"#, options: .regularExpression))
            _ = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(row.at)
        }
    }

    func testRechecksDirectoryOptInAndRefusesLinkedDirectory() throws {
        let root = try fixture()
        let directory = root.appendingPathComponent("case-protect", isDirectory: true)
        let file = directory.appendingPathComponent("events.jsonl")
        let fm = FileManager.default
        let log = OwnerCaseLog(directory: directory)
        XCTAssertFalse(log.isEnabled)
        attemptWrite(log)
        XCTAssertFalse(fm.fileExists(atPath: directory.path))

        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(log.isEnabled)
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: directory)
        let linked = OwnerCaseLog(directory: alias)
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
        let log = OwnerCaseLog(directory: directory)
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
