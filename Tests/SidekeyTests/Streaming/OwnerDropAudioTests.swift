#if WHYTAP_OWNER_DROP_AUDIO
import XCTest
@testable import Sidekey

final class OwnerDropAudioTests: XCTestCase {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func provision(_ directory: URL, bytes: Int) throws -> URL {
        let remaining = directory.appendingPathComponent("remaining")
        try Data(repeating: 1, count: bytes).write(to: remaining)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: remaining.path)
        return remaining
    }

    private let pcm = Data([12, 0, 4, 0, 1, 0])

    func testOnlyDropSpeechOnElevenLabsIsEligible() {
        for feature in AIFeature.allCases {
            XCTAssertEqual(OwnerDropAudio.accepts(.init(feature: feature, account: .elevenLabs, model: "sample")),
                           feature == .dropFast || feature == .dropSmart)
        }
        for account: ProviderAccount in [.thisMac, .soniox, .openAI, .deepgram, .server(UUID())] {
            XCTAssertFalse(OwnerDropAudio.accepts(.init(feature: .dropFast, account: account, model: "sample")))
        }
    }

    func testPersistentHundredLimitAndExactPairEvenAfterRemovingSample() throws {
        let directory = try folder()
        let budget = try provision(directory, bytes: 100)
        for number in 1...100 {
            let store = OwnerDropSampleStore(directory: directory)
            XCTAssertTrue(store.hasBudget)
            XCTAssertTrue(store.save(pcm: pcm, transcript: "example \(number)", model: "scribe", language: "en"))
        }
        let file = directory.appendingPathComponent("100.plist")
        let data = try Data(contentsOf: file)
        let value = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(Set(value.keys), ["wav", "transcript", "language", "model"])
        XCTAssertEqual(value["transcript"] as? String, "example 100")
        XCTAssertEqual(value["language"] as? String, "en")
        XCTAssertEqual(value["model"] as? String, "scribe")
        let wav = try XCTUnwrap(value["wav"] as? Data)
        XCTAssertEqual(wav.dropFirst(44), pcm)
        XCTAssertEqual(wav.prefix(4), Data("RIFF".utf8))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        XCTAssertEqual(try Data(contentsOf: budget).count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 101)
        try FileManager.default.removeItem(at: file)
        let restarted = OwnerDropSampleStore(directory: directory)
        XCTAssertFalse(restarted.hasBudget)
        XCTAssertFalse(restarted.save(pcm: pcm, transcript: "extra", model: "scribe", language: ""))
    }

    func testInvalidPairsAndUnsafeOrMissingOptInFailClosed() throws {
        let folder = try folder()
        let store = OwnerDropSampleStore(directory: folder)
        XCTAssertFalse(store.hasBudget)
        let marker = try provision(folder, bytes: 101)
        XCTAssertFalse(store.hasBudget)
        _ = try provision(folder, bytes: 100)
        XCTAssertTrue(store.hasBudget)
        XCTAssertFalse(store.save(pcm: Data(), transcript: "test", model: "scribe", language: ""))
        XCTAssertFalse(store.save(pcm: Data([7]), transcript: "test", model: "scribe", language: ""))
        XCTAssertFalse(store.save(pcm: pcm, transcript: "  \n", model: "scribe", language: ""))
        XCTAssertEqual(try Data(contentsOf: marker).count, 100)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertFalse(store.hasBudget)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path)
        XCTAssertFalse(store.hasBudget)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
        let moved = folder.appendingPathComponent("original")
        try FileManager.default.moveItem(at: marker, to: moved)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: moved)
        XCTAssertFalse(store.hasBudget)
        XCTAssertFalse(store.save(pcm: pcm, transcript: "test", model: "scribe", language: ""))
        XCTAssertEqual(try Data(contentsOf: moved).count, 100)
    }

    func testConnectionCloseCannotPassAsConfirmedFinal() async throws {
        for closed in [true, false] {
            let transport = StubWebSocketTransport()
            let adapter = ElevenLabsBYOKAdapter(model: "scribe") { _, _ in transport }
            let upstream = try await adapter.open(language: "en", terms: [])
            let scribe = try XCTUnwrap(upstream as? ElevenLabsBYOKSession)
            var events = upstream.events.makeAsyncIterator()
            transport.deliverText(#"{"message_type":"committed_transcript","text":"test"}"#)
            _ = await events.next()
            XCTAssertFalse(scribe.sampleIsComplete)
            await upstream.endInput()
            if closed {
                transport.deliver(.failure(URLError(.networkConnectionLost)))
            } else {
                transport.deliverText(#"{"message_type":"committed_transcript","text":"done"}"#)
            }
            while let event = await events.next() { if case .done = event { break } }
            XCTAssertEqual(scribe.sampleIsComplete, !closed)
            await upstream.close()
        }
    }
}
#endif
