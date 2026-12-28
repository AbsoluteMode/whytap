import XCTest
@testable import Sidekey

/// The real model, opt-in: downloads Parakeet (about 630 MB) or GigaAM
/// (WHYTAP_GIGAAM_E2E=1, about 483 MB) into the folder
/// named by `WHYTAP_ON_DEVICE_E2E` and transcribes every `.wav` found there
/// (16 kHz mono PCM16). Skipped in an ordinary run, which loads no model and
/// touches no network.
final class OnDeviceSpeechEndToEndTests: XCTestCase {
    func test_download_load_and_transcribe_with_the_real_model() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_ON_DEVICE_E2E"], !path.isEmpty else {
            throw XCTSkip("Set WHYTAP_ON_DEVICE_E2E to a folder with .wav files to run the real model")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let model: OnDeviceSpeechModel = ProcessInfo.processInfo.environment["WHYTAP_GIGAAM_E2E"] == "1"
            ? .gigaAMV4 : .parakeetUltra
        let store = OnDeviceSpeechModelStore(
            model: model,
            rootDirectory: folder.appendingPathComponent("models", isDirectory: true),
            history: UserDefaultsPreparationHistory(defaults: prefs) { model }
        )

        let downloadStarted = Date()
        try await store.download(progress: nil)
        print("E2E download \(String(format: "%.1f", Date().timeIntervalSince(downloadStarted))) s")
        let prepared = await store.prepare()
        XCTAssertTrue(prepared)
        let status = await store.status()
        XCTAssertEqual(status, .ready)
        print("E2E download+prepare \(String(format: "%.1f", Date().timeIntervalSince(downloadStarted))) s")

        let transcriber = OnDeviceBatchTranscriber(readiness: .ready, decoder: OnDeviceSpeechDecoder(store: store))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty, "no .wav files in \(path)")
        for file in files {
            let language = file.deletingPathExtension().lastPathComponent.hasPrefix("en") ? "en" : "ru"
            let started = Date()
            let text = try await transcriber.transcribe(audio: Data(contentsOf: file), language: language)
            print("E2E \(file.lastPathComponent) \(Int(Date().timeIntervalSince(started) * 1000)) ms chars=\(text.count)")
            XCTAssertFalse(text.isEmpty, file.lastPathComponent)
        }

        if model == .gigaAMV4 {
            let silence = try await transcriber.transcribe(audio: Data(count: 32_000), language: "ru")
            XCTAssertTrue(silence.isEmpty)
        }
        try await store.delete()
        let after = await store.status()
        XCTAssertEqual(after, .notDownloaded)
    }
}
