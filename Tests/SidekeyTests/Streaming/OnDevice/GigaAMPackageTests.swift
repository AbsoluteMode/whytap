import XCTest
@testable import Sidekey

final class GigaAMPackageTests: XCTestCase {
    func testPinnedExportIncludesEveryModelAndItsLicenseWithoutAListingRequest() async throws {
        let downloader = OnDeviceModelDownloader(model: .gigaAMV4)
        XCTAssertEqual(downloader.remotePath, "smkrv/gigaam-v4-e2e-rnnt-coreml")
        XCTAssertEqual(downloader.revision, "bf15fb5fa968c9ebcb02f443707ae8e4209868b6")
        XCTAssertEqual(downloader.model.directoryName, "gigaam-v4-e2e-rnnt-coreml")
        let files = try await downloader.listFiles()
        var expected = ["tokens.json", "LICENSE", "model_info.json", "convert_info.json"]
        for model in ["Encoder", "DecoderStep", "JointStep"] {
            let package = "GigaAMv4\(model).mlpackage/"
            expected += ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
                         "Data/com.apple.CoreML/weights/weight.bin"].map { package + $0 }
        }
        XCTAssertEqual(files.map(\.path).sorted(), expected.sorted())
        XCTAssertEqual(files.reduce(0) { $0 + $1.size }, 483_144_294)
        for file in files {
            let digest = try XCTUnwrap(file.sha256)
            XCTAssertEqual(digest.count, 64)
            XCTAssertTrue(digest.allSatisfy(\.isHexDigit))
        }
    }

    func testInterruptedDownloadDoesNotPassTheSynchronousReadinessCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(GigaAMPackage.filesExist(at: root))
        // Sparse placeholders exercise metadata without allocating the weights.
        for file in GigaAMPackage.files {
            let url = root.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.size))
            try handle.close()
        }
        XCTAssertTrue(GigaAMPackage.filesExist(at: root))
        try Data([0]).write(to: root.appendingPathComponent("tokens.json"))
        XCTAssertFalse(GigaAMPackage.filesExist(at: root))
    }

    func testRejectsAFileWithTheRightSizeAndWrongContents() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = OnDeviceModelDownloader.RemoteFile(
            path: "tokens.json", size: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        try Data("abc".utf8).write(to: url)
        XCTAssertNoThrow(try file.verify(at: url))
        try Data("abd".utf8).write(to: url)
        XCTAssertThrowsError(try file.verify(at: url)) { error in
            XCTAssertEqual(error as? OnDeviceModelDownloadError, .invalidDigest)
        }
    }
}
