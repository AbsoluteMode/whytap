import XCTest
@testable import Sidekey

@MainActor
final class GigaAMSelectionTests: XCTestCase {
    private actor Package: OnDeviceSpeechModelManaging {
        var state: OnDeviceSpeechModelStatus
        let loads: Bool
        var preparations = 0
        init(_ state: OnDeviceSpeechModelStatus, loads: Bool = true) {
            self.state = state
            self.loads = loads
        }
        func status() -> OnDeviceSpeechModelStatus { state }
        func download(progress: (@Sendable (Double) -> Void)?) async throws { state = .preparing }
        func prepare() -> Bool {
            preparations += 1
            state = loads ? .ready : .loadFailed
            return loads
        }
        func delete() { state = .notDownloaded }
    }

    func testDownloadDoesNotSwitchAndUsePersistsOnlyThePreparedChoice() async {
        let ru = Package(.notDownloaded)
        let en = Package(.ready)
        let other = OnDeviceSpeechModelController(store: ru, speechModel: .gigaAMV4)
        var saved = [OnDeviceSpeechModel]()
        let active = OnDeviceSpeechModelController(
            store: en, speechModel: .parakeetUltra, alternative: other, saveSelection: { saved.append($0) })
        await active.refresh()
        let downloaded = await other.download()
        XCTAssertTrue(downloaded)
        XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(active.speechModel, .parakeetUltra)
        let switched = await active.activateAlternative()
        XCTAssertTrue(switched)
        XCTAssertEqual(active.speechModel, .gigaAMV4)
        XCTAssertEqual(other.speechModel, .parakeetUltra)
        XCTAssertEqual(saved, [.gigaAMV4])
        let restored = await active.activateAlternative()
        XCTAssertTrue(restored)
        XCTAssertEqual(saved, [.gigaAMV4, .parakeetUltra])
        let removed = await other.remove()
        XCTAssertTrue(removed)
        await active.refresh()
        XCTAssertEqual(active.status, .ready)
        XCTAssertFalse(active.canActivateAlternative)
    }

    func testOpeningSettingsDoesNotWarmInactiveModelAndFailedLoadKeepsPreviousChoice() async {
        let ru = Package(.preparing, loads: false)
        let other = OnDeviceSpeechModelController(store: ru, speechModel: .gigaAMV4)
        let active = OnDeviceSpeechModelController(
            store: Package(.ready), speechModel: .parakeetUltra, alternative: other,
            saveSelection: { _ in XCTFail("failed preparation cannot change selection") })
        await active.refresh()
        await other.inspect()
        let count = await ru.preparations
        XCTAssertEqual(count, 0)
        let changed = await active.activateAlternative()
        XCTAssertFalse(changed)
        XCTAssertEqual(active.status, .ready)
        XCTAssertEqual(active.speechModel, .parakeetUltra)
        XCTAssertEqual(other.status, .loadFailed)
    }

    func testLocalRoutesFollowTheSelectionWithoutChangingProviders() {
        let ru = FeatureRoute(account: .thisMac, model: OnDeviceSpeechModel.gigaAMV4.rawValue)
        let en = FeatureRoute(account: .thisMac, model: OnDeviceSpeechModel.parakeetUltra.rawValue)
        XCTAssertEqual(en.localSpeechRoute(using: .gigaAMV4), ru)
        XCTAssertEqual(ru.localSpeechRoute(using: .parakeetUltra), en)
        XCTAssertNil(FeatureRoute(account: .soniox, model: ru.model).localSpeechRoute(using: .gigaAMV4))
    }

    func testDeletionIsConfinedToTheSelectedLanguage() async throws {
        typealias Store = OnDeviceSpeechModelStore
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for model in [OnDeviceSpeechModel.gigaAMV4, .parakeetUltra] {
            let store = Store(model: model, rootDirectory: root, history: OnDeviceModelPreparationTests.MemoryHistory())
            for item in OnDeviceSpeechModel.allCases {
                try fm.createDirectory(at: Store.modelDirectory(item, root: root), withIntermediateDirectories: true)
            }
            try await store.delete()
            for item in OnDeviceSpeechModel.allCases {
                let exists = fm.fileExists(atPath: Store.modelDirectory(item, root: root).path)
                XCTAssertEqual(exists, (item == .gigaAMV4) != (model == .gigaAMV4))
            }
            XCTAssertEqual(store.snapshot.model, model)
        }
    }

    func testLongTakesUsePausesAndLeaveNoTinyFinalWindow() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("GigaAM needs macOS 15") }
        var samples = [Float](repeating: 0.5, count: 480_001)
        samples.replaceSubrange(447_680..<448_000, with: repeatElement(Float.zero, count: 320))
        let cut = GigaAMRecognizer.endOfWindow(in: samples, startingAt: 0)
        XCTAssertEqual(cut, 448_000)
        XCTAssertEqual(GigaAMRecognizer.endOfWindow(in: samples, startingAt: cut), samples.count)
        samples.append(contentsOf: repeatElement(0, count: 960_000))
        var start = 0
        while start < samples.count {
            let end = GigaAMRecognizer.endOfWindow(in: samples, startingAt: start)
            XCTAssertTrue((16_000...480_000).contains(end - start))
            guard end > start else { break }
            start = end
        }
        XCTAssertEqual(start, samples.count)
    }
}
