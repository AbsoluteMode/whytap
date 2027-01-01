import XCTest
@testable import Sidekey

@MainActor
final class NotifyArchiveTests: XCTestCase {
    private func event(_ index: Int, body: String = "") throws -> LocalNotificationEvent {
        let script = NotifyScript(id: "large", name: "Example", command: ["/bin/echo"])
        return try .make(NotifyPayload(title: "Test", body: body, id: "\(index)"), script: script,
                         now: Date(timeIntervalSinceReferenceDate: Double(index)))
    }

    func testLegacyHistoryAboveEightMiBLoadsAndStillAcceptsEventsAfterRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let body = String(repeating: "文", count: 8_000)
        let other = String(repeating: "Я", count: 8_000)
        let initial = try (0..<344).map { try event($0, body: body) }
        let head = try (344..<354).map { try event($0, body: other) }
        XCTAssertLessThan(try JSONEncoder().encode(initial).count, 8 * 1024 * 1024)
        let old = try JSONEncoder().encode(head + initial)
        XCTAssertGreaterThan(old.count, 8 * 1024 * 1024)
        try old.write(to: file)
        let hub = LocalNotificationHub(directory: root)
        let probe = Task { @MainActor in
            var previous = DispatchTime.now().uptimeNanoseconds
            var worst: UInt64 = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                let now = DispatchTime.now().uptimeNanoseconds
                worst = max(worst, now - previous)
                previous = now
            }
            return Double(worst) / 1e6
        }
        defer { probe.cancel() }
        await Task.yield()
        await hub.load()
        XCTAssertNil(hub.current)
        XCTAssertEqual(hub.history.count, 354)
        XCTAssertEqual(try Data(contentsOf: file), old, "Reading a large archive must not rewrite it")
        let duplicate = await hub.receive(initial[343])
        XCTAssertFalse(duplicate)
        let fresh = try event(354)
        let accepted = await hub.receive(fresh)
        XCTAssertTrue(accepted)
        XCTAssertEqual(hub.current, fresh)
        hub.setSuspended(true)
        await hub.markRead()
        let restored = LocalNotificationHub(directory: root)
        await restored.load()
        probe.cancel()
        let delay = await probe.value
        print("Notify \(old.count)-byte archive, maximum main queue probe interval \(delay) ms")
        XCTAssertLessThan(delay, 500)
        XCTAssertNil(restored.current)
        XCTAssertEqual(restored.unreadCount, 0)
        XCTAssertEqual(restored.history.map(\.id), ([fresh] + head + initial).map(\.id))
        XCTAssertEqual(restored.history.last?.body, body)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testFullArchiveRetainsNewestFiveHundredWholeUnicodeEvents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let body = String(repeating: "🟠", count: 8_000)
        let initial = try (0..<500).map { try event($0, body: body) }
        try JSONEncoder().encode(initial).write(to: file)
        let hub = LocalNotificationHub(directory: root)
        hub.setSuspended(true)
        let accepted = await hub.receive(try event(500, body: body))
        XCTAssertTrue(accepted)
        let restored = LocalNotificationHub(directory: root)
        await restored.load()
        XCTAssertEqual(restored.history.count, 500)
        XCTAssertEqual(restored.history.first?.body, body)
        XCTAssertEqual(restored.history.first?.id, "large:500")
        XCTAssertEqual(restored.history.last, initial[498])
    }

    func testByteLimitIsInclusiveAndFailedWritesDoNotChangeTheSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        let row = try event(0, body: "文🟠\\\"")
        let length = try JSONEncoder().encode([row]).count
        let archive = NotifyArchive(url: file, maxBytes: length)
        let inserted = try await archive.insert(row)
        XCTAssertEqual(inserted?.1, [row])
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(bytes.count, length)
        let restored = try await NotifyArchive(url: file, maxBytes: length).load()
        XCTAssertEqual(restored.1, [row])
        do {
            _ = try await NotifyArchive(url: file, maxBytes: length - 1).load()
            XCTFail("Must reject a file one byte over the cap")
        } catch NotifyError.historyUnavailable {}
        do {
            _ = try await archive.insert(try event(1))
            XCTFail("An over-budget write must fail")
        } catch NotifyError.historyUnavailable {}
        let visible = try await archive.load()
        XCTAssertEqual(visible.1, [row])
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testCorruptionAfterLoadAndInvalidFilesArePreserved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        let hub = LocalNotificationHub(directory: root)
        hub.setSuspended(true)
        await hub.receive(try event(0))
        for broken in [Data("broken".utf8), try JSONEncoder().encode((0...500).map { try event($0) })] {
            try broken.write(to: file, options: .atomic)
            let accepted = await hub.receive(try event(1))
            XCTAssertFalse(accepted)
            await hub.markRead()
            await hub.clear()
            XCTAssertNotNil(hub.error)
            XCTAssertEqual(try Data(contentsOf: file), broken)
        }
        let other = root.appendingPathComponent("other.json")
        try FileManager.default.moveItem(at: file, to: other)
        try Data("[]".utf8).write(to: other, options: .atomic)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        let accepted = await hub.receive(try event(1))
        XCTAssertFalse(accepted)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), other.path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: other, to: file)
        let retry = await hub.receive(try event(1))
        XCTAssertTrue(retry)
        XCTAssertNil(hub.error)
    }
}
