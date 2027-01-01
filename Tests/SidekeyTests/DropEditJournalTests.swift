import Darwin
import Foundation
import XCTest
@testable import Sidekey

final class DropEditJournalTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        XCTAssertNil(DropEditJournal.owner)
        // Foundation can return /var even after resolvingSymlinksInPath().
        // Resolve the trusted test root before creating a link-free fixture.
        let resolved = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func journal(_ directory: URL, day: Int) -> DropEditJournal {
        DropEditJournal(directory: directory, now: { Date(timeIntervalSince1970: Double(day) * 86_400) })
    }

    func testTypedEventsRetainOnlyMetadataAndShareTheSanitizedTurnID() throws {
        let root = try temporaryDirectory()
        let store = journal(root, day: 10)
        let trace = DropEditDiagnostics(turnID: "private\ntext", journal: store)
        var event = DropEditDiagnostics.Decision(mode: .smart, correctionOnly: false,
                                                 previousCount: 4, speechCount: 3)
        event.phase = .preview
        event.status = .waiting
        event.elapsedMS = 251
        trace.decision(event)
        event.status = .rejected
        event.rejection = .unexpectedAddition
        trace.decision(event)
        trace.live(.retry)
        event.phase = .final
        event.status = .accepted
        event.rejection = nil
        event.retry = true
        event.repairedEnvelope = true
        trace.decision(event)
        trace.delivery(.confirmed, action: .edit, newDraft: false, cached: false)
        store.flush()

        let file = root.appending(path: "edit-10.log")
        let rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows.allSatisfy { $0.contains("turn_id=\(trace.turnID.uuidString)") && !$0.contains("private") })
        XCTAssertTrue(rows.first?.contains("status=waiting") == true)
        XCTAssertTrue(rows.first?.contains("elapsed_ms=251") == true)
        XCTAssertTrue(rows.contains { $0.contains("reason=unexpectedAddition") })
        XCTAssertTrue(rows.contains { $0.contains("phase=final") && $0.contains("retry=1 repaired_envelope=1") })
        XCTAssertTrue(rows.last?.contains("outcome=confirmed") == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    func testPruningKeepsThreeUTCDaysAndNeverWritesThroughLinksOrPastTheLimit() throws {
        let root = try temporaryDirectory()
        let manager = FileManager.default
        let other = root.appending(path: "other.log")
        try Data("unchanged".utf8).write(to: other)
        for day in [10, 11, 12, 13] {
            let store = journal(root, day: day)
            DropEditDiagnostics(journal: store).live(.confirmed)
            store.flush()
        }
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path).sorted(),
                       ["edit-11.log", "edit-12.log", "edit-13.log", "other.log"])
        let file = root.appending(path: "edit-13.log")
        try Data(count: DropEditJournal.dailyLimit).write(to: file)
        let store = journal(root, day: 13)
        DropEditDiagnostics(journal: store).live(.confirmed)
        store.flush()
        XCTAssertEqual(try Data(contentsOf: file).count, DropEditJournal.dailyLimit)
        try manager.removeItem(at: file)
        try manager.createSymbolicLink(at: file, withDestinationURL: other)
        DropEditDiagnostics(journal: store).live(.confirmed)
        store.flush()
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "unchanged")
    }
}
