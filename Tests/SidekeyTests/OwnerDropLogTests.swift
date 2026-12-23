#if WHYTAP_OWNER_DROP_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerDropLogTests: XCTestCase {
    private struct Row: Decodable {
        let schemaVersion: Int
        let id: UUID
        let at, app, trigger, before, after: String
        let delta: Delta
        struct Delta: Decodable {
            let startUTF16: Int
            let removed, inserted: String
        }
    }

    private func fixture() throws -> URL {
        let directory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testOrderedVerbatimRowsAndExactReplacementOnCharacterBoundaries() throws {
        let directory = try fixture()
        let log = OwnerDropLog(directory: directory)
        let prefix = " \n\"👩🏿‍💻\t"
        let samples = [
            (prefix, "✋🏿", "✋🏻", "!\r\n"),
            (prefix, "e\u{301}", "é", " end"),
            (prefix, "", "", ""),
            ("", "word", "", " !"),
            ("", "", "new", ""),
            ("a", "b.c", "x.y", "d"),
        ]
        let ids = samples.map { _ in UUID() }
        for (id, (start, removed, inserted, end)) in zip(ids, samples) {
            log.submit(id: id, bundleID: "test.editor", before: start + removed + end,
                       after: start + inserted + end, trigger: "send", at: Date(timeIntervalSince1970: 0))
        }
        log.flush()

        let file = directory.appendingPathComponent("pairs.jsonl")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let data = try Data(contentsOf: file)
        XCTAssertEqual(data.last, 0x0A)
        let rows = try data.split(separator: 0x0A).map { try JSONDecoder().decode(Row.self, from: $0) }
        XCTAssertEqual(rows.map(\.id), ids)
        for (row, (start, removed, inserted, end)) in zip(rows, samples) {
            XCTAssertEqual(row.schemaVersion, 1)
            XCTAssertEqual(row.at, "1970-01-01T00:00:00Z")
            XCTAssertEqual(row.app, "test.editor")
            XCTAssertEqual(row.trigger, "send")
            XCTAssertEqual(Data(row.before.utf8), Data((start + removed + end).utf8))
            XCTAssertEqual(Data(row.after.utf8), Data((start + inserted + end).utf8))
            XCTAssertEqual(row.delta.startUTF16, start.utf16.count)
            XCTAssertEqual(Data(row.delta.removed.utf8), Data(removed.utf8))
            XCTAssertEqual(Data(row.delta.inserted.utf8), Data(inserted.utf8))
        }
    }

    private func attemptWrite(to directory: URL) {
        let log = OwnerDropLog(directory: directory)
        log.submit(id: UUID(), bundleID: "test.editor", before: "a", after: "b", trigger: "send", at: Date())
        log.flush()
    }

    func testRequiresExistingPrivateDirectoryAndRejectsDirectorySymlink() throws {
        let directory = try fixture()
        let child = directory.appendingPathComponent("child")
        let fm = FileManager.default
        attemptWrite(to: child)
        XCTAssertFalse(fm.fileExists(atPath: child.path))
        try fm.createSymbolicLink(at: child, withDestinationURL: directory)
        attemptWrite(to: child)
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("pairs.jsonl").path))
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: directory.path)
        attemptWrite(to: directory)
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("pairs.jsonl").path))
    }

    func testRejectsLinkedAndSharedFilesWithoutChangingTheirContents() throws {
        let directory = try fixture()
        let fm = FileManager.default
        let target = directory.appendingPathComponent("target")
        let file = directory.appendingPathComponent("pairs.jsonl")
        let original = Data("original".utf8)
        try original.write(to: target)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        attemptWrite(to: directory)
        try fm.removeItem(at: file)
        try fm.linkItem(at: target, to: file)
        attemptWrite(to: directory)
        XCTAssertEqual(try Data(contentsOf: target), original)
        try fm.removeItem(at: target)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        attemptWrite(to: directory)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
#endif
