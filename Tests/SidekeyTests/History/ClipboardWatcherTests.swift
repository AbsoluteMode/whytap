import AppKit
import XCTest
@testable import Sidekey

/// Tests for `ClipboardWatcher`'s classification logic. The poller itself
/// (NSPasteboard.changeCount) is exercised only at the unit-of-classify
/// level — full integration with the system pasteboard is verified
/// manually because XCTest cannot deterministically race against the OS
/// pasteboard.
@MainActor
final class ClipboardWatcherTests: XCTestCase {
    private func makeStore() throws -> SQLiteHistoryStore {
        try SQLiteHistoryStore(path: ":memory:")
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidekey-watcher-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - classify

    func testClassifyPlainTextReturnsTextKind() {
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "hello world",
            tiffData: nil,
            pngData: nil,
            fileURLs: []
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .text(let s) = kind else {
            XCTFail("expected text, got \(String(describing: kind))")
            return
        }
        XCTAssertEqual(s, "hello world")
    }

    func testClassifyEmptyTextReturnsNil() {
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "",
            tiffData: nil,
            pngData: nil,
            fileURLs: []
        )
        XCTAssertNil(ClipboardWatcher.classify(snapshot))
    }

    func testClassifyWhitespaceTextReturnsNil() {
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "   \n\t  ",
            tiffData: nil,
            pngData: nil,
            fileURLs: []
        )
        XCTAssertNil(ClipboardWatcher.classify(snapshot))
    }

    func testClassifyPNGDataReturnsImageKind() {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: nil,
            tiffData: nil,
            pngData: pngBytes,
            fileURLs: []
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .image(let bytes, let ext) = kind else {
            XCTFail("expected image, got \(String(describing: kind))")
            return
        }
        XCTAssertEqual(bytes, pngBytes)
        XCTAssertEqual(ext, "png")
    }

    func testClassifyTIFFOnlyConvertsToTIFFKind() {
        let tiffBytes = Data([0x4D, 0x4D, 0x00, 0x2A])  // TIFF big-endian magic
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: nil,
            tiffData: tiffBytes,
            pngData: nil,
            fileURLs: []
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .image(_, let ext) = kind else {
            XCTFail("expected image, got \(String(describing: kind))")
            return
        }
        // Watcher prefers PNG bytes when both are available, falls back to
        // TIFF otherwise.
        XCTAssertEqual(ext, "tiff")
    }

    func testClassifyFileURLsReturnsFileURLsKind() {
        let urls = [URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.txt")]
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: nil,
            tiffData: nil,
            pngData: nil,
            fileURLs: urls
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .fileURLs(let returned) = kind else {
            XCTFail("expected fileURLs, got \(String(describing: kind))")
            return
        }
        XCTAssertEqual(returned, urls)
    }

    /// Priority is image > fileURLs > text — when multiple types are
    /// present on a single pasteboard event (Finder copy of an image
    /// produces both image and fileURL, plus a filename string), pick
    /// the richest content.
    func testClassifyPriorityImageOverFileURLsOverText() {
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let urls = [URL(fileURLWithPath: "/tmp/a.png")]
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "a.png",
            tiffData: nil,
            pngData: imageBytes,
            fileURLs: urls
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .image = kind else {
            XCTFail("expected image to win priority, got \(String(describing: kind))")
            return
        }
    }

    func testClassifyFileURLsBeatsText() {
        let urls = [URL(fileURLWithPath: "/tmp/a.txt")]
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "/tmp/a.txt",
            tiffData: nil,
            pngData: nil,
            fileURLs: urls
        )
        let kind = ClipboardWatcher.classify(snapshot)
        guard case .fileURLs = kind else {
            XCTFail("expected fileURLs, got \(String(describing: kind))")
            return
        }
    }

    // MARK: - Suppression

    func testPollSkipsCaptureWhenSuppressionFlagIsSet() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()
        suppression.setSuppressed(true)

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 1_000) },
            pasteboard: input
        )
        watcher.handleChange(
            snapshot: .init(text: "should be ignored", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 1
        )
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertTrue(entries.isEmpty, "suppression flag must block capture")
    }

    /// A Drop restore finishing (its own hold raised and released) while
    /// another owner still holds suppression must not let the watcher record
    /// that owner's writes; once the last hold is released, a real copy is
    /// recorded again.
    func testAnotherOwnerReleasingItsHoldDoesNotLiftSuppression() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let suppression = ClipboardSuppression()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 1_000) },
            pasteboard: input
        )
        suppression.setSuppressed(true)      // selection fallback's Cmd+C dance
        suppression.setSuppressed(true)      // a Drop restore starts...
        suppression.setSuppressed(false)     // ...and finishes
        watcher.handleChange(
            snapshot: .init(text: "synthetic copy", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 1
        )
        await watcher.waitForPendingWrites()
        XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty,
                      "the dance's own write stays out of history while its hold is held")
        suppression.setSuppressed(false)     // the dance releases its hold
        suppression.setSuppressed(false)     // an extra release is ignored
        XCTAssertFalse(suppression.isSuppressed)
        watcher.handleChange(
            snapshot: .init(text: "user copy", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 2
        )
        await watcher.waitForPendingWrites()
        XCTAssertEqual(try store.latestClipboardEntries(limit: 10).count, 1)
        suppression.setSuppressed(true)
        XCTAssertTrue(suppression.isSuppressed, "a release without a hold never goes negative")
    }

    /// Race protection: even after the suppression flag is cleared, any
    /// pasteboard `changeCount` <= the recorded "skip-through" threshold
    /// MUST be skipped. This guards the window between the drop
    /// pipeline's `setSuppressed(false)` and the next 500 ms poll. The
    /// poll might see one or more changeCount bumps caused by drop
    /// itself (write + restore) that landed entirely between two poll
    /// ticks; without the threshold those bumps would be classified as
    /// fresh user copies and inserted as Sidekey artifacts.
    func testHandleChangeSkipsWhenChangeCountAtOrBelowSuppressionThreshold() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()
        // Drop pipeline completed: flag cleared, but it raised the
        // skip-through threshold to changeCount 5 (write at 4, restore
        // at 5). The watcher had `lastSeen = 2` from its last
        // observation before the drop started.
        suppression.setSuppressed(false)
        suppression.suppressThrough(changeCount: 5)

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 1_000) },
            pasteboard: input
        )
        // The first poll after drop sees changeCount = 5 (the restored
        // snapshot bumped it twice from baseline). Must NOT insert.
        watcher.handleChange(
            snapshot: .init(text: "user-original-clipboard", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 5
        )
        await watcher.waitForPendingWrites()

        XCTAssertTrue(
            try store.latestClipboardEntries(limit: 10).isEmpty,
            "changeCount <= suppressThrough threshold must not produce a clipboard entry"
        )
    }

    /// Once the user does a genuine copy AFTER the threshold, the
    /// watcher must resume capture. Threshold = 5 → user copy bumps
    /// changeCount to 6 → must classify and insert.
    func testHandleChangeCapturesWhenChangeCountExceedsSuppressionThreshold() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()
        suppression.setSuppressed(false)
        suppression.suppressThrough(changeCount: 5)

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 1_000) },
            pasteboard: input
        )
        watcher.handleChange(
            snapshot: .init(text: "real user copy", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 6
        )
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1, "post-threshold copies must be recorded")
        guard case .text(let s) = entries.first?.payload else {
            XCTFail("expected text payload")
            return
        }
        XCTAssertEqual(s, "real user copy")
    }

    /// The threshold must be monotonic — calling `suppressThrough` with a
    /// lower value than already recorded must NOT rewind the threshold.
    /// Otherwise a second drop completing before its restore could lower
    /// the threshold under a previous drop's restored changeCount.
    func testSuppressionThresholdIsMonotonic() {
        let suppression = ClipboardSuppression()
        suppression.suppressThrough(changeCount: 10)
        suppression.suppressThrough(changeCount: 5)
        XCTAssertEqual(
            suppression.skipThroughChangeCount,
            10,
            "threshold must never rewind"
        )
        suppression.suppressThrough(changeCount: 15)
        XCTAssertEqual(
            suppression.skipThroughChangeCount,
            15,
            "threshold must advance when given a higher value"
        )
    }

    /// While the suppression flag is set, the watcher must skip
    /// regardless of the threshold. Flag wins — threshold is a
    /// secondary guard for the post-flag-clearing race window.
    func testFlagOverridesThresholdWhenBothPresent() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()
        suppression.setSuppressed(true)
        // threshold left at default (-1) — flag must still suppress.
        XCTAssertEqual(suppression.skipThroughChangeCount, -1)

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 1_000) },
            pasteboard: input
        )
        watcher.handleChange(
            snapshot: .init(text: "ignored", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 9_999
        )
        await watcher.waitForPendingWrites()
        XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)
    }

    // MARK: - Insert flow

    func testHandleChangeInsertsTextEntry() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 2_000) },
            pasteboard: input
        )
        watcher.handleChange(
            snapshot: .init(text: "captured", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 1
        )
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1)
        guard case .text(let s) = entries.first?.payload else {
            XCTFail("expected text")
            return
        }
        XCTAssertEqual(s, "captured")
    }

    func testHandleChangeDeduplicatesSameChangeCount() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 3_000) },
            pasteboard: input
        )
        let snapshot = ClipboardWatcher.PasteboardSnapshotInput(
            text: "once",
            tiffData: nil,
            pngData: nil,
            fileURLs: []
        )
        watcher.handleChange(snapshot: snapshot, changeCount: 7)
        watcher.handleChange(snapshot: snapshot, changeCount: 7)
        watcher.handleChange(snapshot: snapshot, changeCount: 7)
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1, "same changeCount must not produce duplicates")
    }

    func testHandleChangeInsertsImageEntry() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 4_000) },
            pasteboard: input
        )
        let pngBytes = try Self.makeWidePNG()
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: pngBytes, fileURLs: []),
            changeCount: 1
        )

        await watcher.waitForPendingWrites()
        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1)
        guard case .image(let payload) = entries.first?.payload else {
            XCTFail("expected image")
            return
        }
        XCTAssertEqual(payload.fileExtension, "png")
        try Self.checkWideThumbnail(payload.thumbnailData, original: pngBytes)
        XCTAssertEqual(try Data(contentsOf: payload.sidecarURL(in: assetsDir)), pngBytes)
    }

    func testThumbnailDecodeFailureKeepsOnlyTheSidecar() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(store: store, assetsDirectory: assetsDir, suppression: ClipboardSuppression(), pasteboard: input)
        let invalid = Data(repeating: 0x41, count: 8192)
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: invalid, fileURLs: []),
            changeCount: 123_456
        )
        await watcher.waitForPendingWrites()

        guard case .image(let image) = try store.latestClipboardEntries(limit: 1).first?.payload else {
            return XCTFail("Expected the original to remain available")
        }
        XCTAssertTrue(image.thumbnailData.isEmpty)
        XCTAssertEqual(try Data(contentsOf: image.sidecarURL(in: assetsDir)), invalid)
    }

    func testThumbnailPreservesAspectRatioOffMain() async throws {
        let original = try Self.makeWidePNG()
        let thumbnail = await Task.detached {
            XCTAssertFalse(Thread.isMainThread)
            return ClipboardWatcher.makeThumbnail(from: original)
        }.value
        try Self.checkWideThumbnail(XCTUnwrap(thumbnail), original: original)
    }

    func testStopDrainsMixedCopiesInOrderAndPrunesEvictedImage() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store, assetsDirectory: assetsDir, suppression: ClipboardSuppression(),
            clock: { Date(timeIntervalSince1970: 4_000) }, maxEntries: 2, pasteboard: input
        )
        let file = assetsDir.appendingPathComponent("file.txt")
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: try Self.makeWidePNG(), fileURLs: []),
            changeCount: 123_456
        )
        watcher.handleChange(
            snapshot: .init(text: "next", tiffData: nil, pngData: nil, fileURLs: []), changeCount: 123_457
        )
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: nil, fileURLs: [file]), changeCount: 123_458
        )
        watcher.stop()

        let rows = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(rows.map(\.payload), [.fileURLs([file]), .text("next")])
        XCTAssertEqual(rows.map(\.id), [3, 2])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: assetsDir.path), [])
    }

    func testHandleChangeInsertsFileURLsEntry() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date(timeIntervalSince1970: 5_000) },
            pasteboard: input
        )
        let urls = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b.txt")]
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: nil, fileURLs: urls),
            changeCount: 1
        )
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1)
        guard case .fileURLs(let returned) = entries.first?.payload else {
            XCTFail("expected fileURLs")
            return
        }
        XCTAssertEqual(returned, urls)
    }

    func testHandleChangeEnforcesCapAfterInsert() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let store = try makeStore()
        let suppression = ClipboardSuppression()

        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: suppression,
            clock: { Date() },
            maxEntries: 2,
            pasteboard: input
        )
        watcher.handleChange(snapshot: .init(text: "a", tiffData: nil, pngData: nil, fileURLs: []), changeCount: 1)
        watcher.handleChange(snapshot: .init(text: "b", tiffData: nil, pngData: nil, fileURLs: []), changeCount: 2)
        watcher.handleChange(snapshot: .init(text: "c", tiffData: nil, pngData: nil, fileURLs: []), changeCount: 3)
        await watcher.waitForPendingWrites()

        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 2, "max=2 cap must evict oldest")
        // newest = "c" first
        let texts = entries.compactMap { entry -> String? in
            if case .text(let s) = entry.payload { return s }
            return nil
        }
        XCTAssertEqual(texts, ["c", "b"])
    }

    // MARK: - Exclusion markers

    private static let markerSets: [Set<ClipboardWatcher.ExclusionMarker>] = [
        [.concealed], [.transient], [.concealed, .transient], [.autoGenerated],
        [.remoteClipboard],
    ]

    private static func payloads(at dir: URL) -> [ClipboardWatcher.PasteboardSnapshotInput] {
        [
            .init(text: "secret-text", tiffData: nil, pngData: nil, fileURLs: []),
            .init(text: nil, tiffData: nil, pngData: makeSimplePNG(), fileURLs: []),
            .init(text: nil, tiffData: Data([0x4D, 0x4D, 0x00, 0x2A]), pngData: nil, fileURLs: []),
            .init(text: "secret.key", tiffData: nil, pngData: nil, fileURLs: [dir.appendingPathComponent("secret.key")]),
        ]
    }

    private static func marked(
        _ snapshot: ClipboardWatcher.PasteboardSnapshotInput,
        _ markers: Set<ClipboardWatcher.ExclusionMarker>
    ) -> ClipboardWatcher.PasteboardSnapshotInput {
        var copy = snapshot
        copy.exclusionMarkers = markers
        return copy
    }

    func testClassifyNeverReturnsAMarkedPayload() {
        for markers in Self.markerSets {
            for payload in Self.payloads(at: URL(fileURLWithPath: "/tmp")) {
                XCTAssertNotNil(ClipboardWatcher.classify(payload))
                XCTAssertNil(ClipboardWatcher.classify(Self.marked(payload, markers)), "\(markers)")
            }
        }
    }

    /// Concealed, transient, both and auto-generated changes write no row
    /// and no image sidecar, whatever their payload.
    func testHandleChangeStoresNothingForMarkedChanges() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: ClipboardSuppression(),
            clock: { Date(timeIntervalSince1970: 6_000) },
            pasteboard: input
        )
        var changeCount = 100
        for markers in Self.markerSets {
            for payload in Self.payloads(at: assetsDir) {
                changeCount += 1
                watcher.handleChange(snapshot: Self.marked(payload, markers), changeCount: changeCount)
            }
        }
        await watcher.waitForPendingWrites()

        XCTAssertTrue(try store.latestClipboardEntries(limit: 100).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: assetsDir.path), [])
    }

    /// A skipped change still counts as seen: replaying it does not record
    /// its payload, while the next ordinary copy is recorded.
    func testMarkedChangeAdvancesLastSeenChangeCount() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: ClipboardSuppression(),
            clock: { Date(timeIntervalSince1970: 7_000) },
            pasteboard: input
        )
        let secret = ClipboardWatcher.PasteboardSnapshotInput(text: "secret", tiffData: nil, pngData: nil, fileURLs: [])

        watcher.handleChange(snapshot: Self.marked(secret, [.concealed]), changeCount: 41)
        watcher.handleChange(snapshot: secret, changeCount: 41)
        await watcher.waitForPendingWrites()
        XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

        watcher.handleChange(
            snapshot: .init(text: "ordinary", tiffData: nil, pngData: nil, fileURLs: []),
            changeCount: 42
        )
        await watcher.waitForPendingWrites()
        let entries = try store.latestClipboardEntries(limit: 10)
        XCTAssertEqual(entries.count, 1)
        guard case .text(let s) = entries.first?.payload else {
            XCTFail("expected text")
            return
        }
        XCTAssertEqual(s, "ordinary")
    }

    // MARK: - readSnapshot on isolated pasteboards

    private func withBoard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try body(board)
    }

    func testReadSnapshotSkipsPromisedTIFFWhenPNGIsAlreadyPresent() {
        withBoard { board in
            let source = LazySource()
            let item = NSPasteboardItem()
            let png = Self.makeSimplePNG()
            item.setData(png, forType: .png)
            item.setDataProvider(source, forTypes: [.tiff])
            board.clearContents()
            board.writeObjects([item])
            let snapshot = ClipboardWatcher.readSnapshot(from: board)
            XCTAssertEqual(snapshot.pngData, png)
            XCTAssertNil(snapshot.tiffData)
            XCTAssertFalse(source.requestedTypes.contains(.tiff))
        }
    }

    func testReadSnapshotReportsMarkersWithoutReadingThePayload() {
        for markers in Self.markerSets {
            withBoard { board in
                board.clearContents()
                let item = NSPasteboardItem()
                item.setString("secret", forType: .string)
                item.setData(Self.makeSimplePNG(), forType: .png)
                for marker in markers {
                    item.setData(Data(), forType: marker.pasteboardType)
                }
                board.writeObjects([item])

                XCTAssertEqual(
                    ClipboardWatcher.readSnapshot(from: board),
                    .init(text: nil, tiffData: nil, pngData: nil, fileURLs: [], exclusionMarkers: markers)
                )
            }
        }
    }

    /// One marked item excludes the whole change, even when it is not the
    /// first item.
    func testReadSnapshotHonoursAMarkerOnALaterItem() {
        withBoard { board in
            board.clearContents()
            let plain = NSPasteboardItem()
            plain.setString("visible", forType: .string)
            let concealed = NSPasteboardItem()
            concealed.setString("secret", forType: .string)
            concealed.setData(Data(), forType: ClipboardWatcher.ExclusionMarker.concealed.pasteboardType)
            board.writeObjects([plain, concealed])

            let snapshot = ClipboardWatcher.readSnapshot(from: board)
            XCTAssertEqual(snapshot.exclusionMarkers, [.concealed])
            XCTAssertNil(snapshot.text)
        }
    }

    func testUnmarkedTextImageAndFileCopiesAreRecordedFromThePasteboard() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let watcher = ClipboardWatcher(
            store: store,
            assetsDirectory: assetsDir,
            suppression: ClipboardSuppression(),
            clock: { Date(timeIntervalSince1970: 8_000) },
            pasteboard: input
        )
        let fileURL = assetsDir.appendingPathComponent("report.pdf")
        let writes: [(NSPasteboard) -> Void] = [
            { $0.setString("plain text", forType: .string) },
            { $0.setData(Self.makeSimplePNG(), forType: .png) },
            { $0.writeObjects([fileURL as NSURL]) },
        ]
        var changeCount = 200
        for write in writes {
            withBoard { board in
                board.clearContents()
                write(board)
                let snapshot = ClipboardWatcher.readSnapshot(from: board)
                XCTAssertTrue(snapshot.exclusionMarkers.isEmpty)
                changeCount += 1
                watcher.handleChange(snapshot: snapshot, changeCount: changeCount)
            }
        }
        await watcher.waitForPendingWrites()

        let payloads = try store.latestClipboardEntries(limit: 10).map(\.payload)
        XCTAssertEqual(payloads.count, 3)
        guard case .fileURLs(let urls) = payloads[0],
              case .image(let image) = payloads[1],
              case .text(let text) = payloads[2] else {
            XCTFail("expected fileURLs, image and text, newest first: \(payloads)")
            return
        }
        XCTAssertEqual(urls, [fileURL])
        XCTAssertEqual(image.fileExtension, "png")
        XCTAssertEqual(text, "plain text")
    }

    // MARK: - Copies from another Mac (Universal Clipboard)

    /// Hands out pasteboard data only when asked, like a copy that still
    /// lives on another Mac, and remembers whether anyone asked.
    private final class LazySource: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [NSPasteboard.PasteboardType] = []

        var requestedTypes: [NSPasteboard.PasteboardType] {
            lock.lock()
            defer { lock.unlock() }
            return asked
        }

        func pasteboard(
            _ pasteboard: NSPasteboard?,
            item: NSPasteboardItem,
            provideDataForType type: NSPasteboard.PasteboardType
        ) {
            lock.lock()
            asked.append(type)
            lock.unlock()
            item.setData(Data("from the other Mac".utf8), forType: type)
        }
    }

    private static func writeRemoteCopy(to board: NSPasteboard, source: LazySource) {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(source, forTypes: [.string, .png, .tiff])
        item.setData(Data(), forType: ClipboardWatcher.ExclusionMarker.remoteClipboard.pasteboardType)
        board.writeObjects([item])
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes.
    private func spin(until condition: () -> Bool, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func texts(in store: SQLiteHistoryStore) throws -> [String] {
        try store.latestClipboardEntries(limit: 10).compactMap { entry in
            if case .text(let s) = entry.payload { return s }
            return nil
        }
    }

    /// A copy made on another Mac is announced with its types only; asking
    /// for its content starts the transfer. The watcher must not ask.
    func testReadSnapshotDoesNotRequestTheContentOfACopyFromAnotherMac() {
        withBoard { board in
            let source = LazySource()
            Self.writeRemoteCopy(to: board, source: source)

            XCTAssertEqual(
                ClipboardWatcher.readSnapshot(from: board),
                .init(text: nil, tiffData: nil, pngData: nil, fileURLs: [], exclusionMarkers: [.remoteClipboard])
            )
            XCTAssertEqual(source.requestedTypes, [])

            // The source does answer when asked, as a paste would ask it.
            XCTAssertEqual(board.string(forType: .string), "from the other Mac")
            XCTAssertEqual(source.requestedTypes, [.string])
        }
    }

    /// The whole path: a copy arrives from the other Mac, nothing is
    /// fetched or stored, and the next copy made on this Mac is recorded.
    func testPollLeavesACopyFromAnotherMacAloneAndRecordsTheNextLocalCopy() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        try withBoard { board in
            board.clearContents()
            let watcher = ClipboardWatcher(
                store: store,
                assetsDirectory: assetsDir,
                suppression: ClipboardSuppression(),
                pasteboard: board
            )
            let source = LazySource()
            Self.writeRemoteCopy(to: board, source: source)

            watcher.poll()
            spin(until: { !watcher.isReadingPasteboard })
            XCTAssertFalse(watcher.isReadingPasteboard)
            XCTAssertEqual(source.requestedTypes, [])
            XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

            // Polling again must not retry the same remote copy.
            watcher.poll()
            XCTAssertFalse(watcher.isReadingPasteboard)

            board.clearContents()
            board.setString("copied here", forType: .string)
            watcher.poll()
            spin(until: { (try? self.texts(in: store)) == ["copied here"] })
            XCTAssertEqual(try texts(in: store), ["copied here"])
        }
    }

    /// A source that answers slowly (or never) must not hold the main
    /// thread: `poll` returns at once, does not start a second read, and
    /// records the copy when the answer arrives.
    func testPollDoesNotBlockTheMainThreadOnASlowSource() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        try withBoard { board in
            board.clearContents()
            let release = DispatchSemaphore(value: 0)
            let reads = ReadLog()
            let watcher = ClipboardWatcher(
                store: store,
                assetsDirectory: assetsDir,
                suppression: ClipboardSuppression(),
                pasteboard: board,
                readSnapshot: { pb in
                    reads.note(onMainThread: Thread.isMainThread)
                    release.wait()
                    return ClipboardWatcher.readSnapshot(from: pb)
                }
            )
            board.clearContents()
            board.setString("slow copy", forType: .string)

            let started = Date()
            watcher.poll()
            watcher.poll()
            watcher.poll()
            XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "poll waited for the source")
            XCTAssertTrue(watcher.isReadingPasteboard)
            XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

            release.signal()
            spin(until: { (try? self.texts(in: store)) == ["slow copy"] })
            XCTAssertEqual(try texts(in: store), ["slow copy"])
            XCTAssertEqual(reads.mainThreadFlags, [false], "one read, off the main thread")
            XCTAssertFalse(watcher.isReadingPasteboard)
        }
    }

    func testBusyWriterDefersReadingTheNextCopyWithoutBlockingPoll() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let release = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let watcher = ClipboardWatcher(
            store: store, assetsDirectory: assetsDir, suppression: ClipboardSuppression(),
            pasteboard: board,
            thumbnail: { bytes in
                XCTAssertFalse(Thread.isMainThread)
                started.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
                return ClipboardWatcher.makeThumbnail(from: bytes)
            }
        )
        board.clearContents()
        watcher.handleChange(
            snapshot: .init(text: nil, tiffData: nil, pngData: Self.makeSimplePNG(), fileURLs: []),
            changeCount: board.changeCount
        )
        XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
        board.clearContents()
        board.setString("new copy", forType: .string)
        watcher.poll()
        XCTAssertFalse(watcher.isReadingPasteboard)
        release.signal()
        await watcher.waitForPendingWrites()

        watcher.poll()
        await waitForRead(watcher)
        await watcher.waitForPendingWrites()
        XCTAssertEqual(try texts(in: store), ["new copy"])
        XCTAssertEqual(try store.latestClipboardEntries(limit: 10).count, 2)
    }

    func testStopDropsAnOutstandingReadWithoutWaitingForTheOwner() async throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let release = DispatchSemaphore(value: 0)
        let watcher = ClipboardWatcher(
            store: store, assetsDirectory: assetsDir, suppression: ClipboardSuppression(),
            pasteboard: board,
            readSnapshot: { _ in
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
                return .init(text: "stale copy", tiffData: nil, pngData: nil, fileURLs: [])
            }
        )
        board.clearContents()
        watcher.poll()
        XCTAssertTrue(watcher.isReadingPasteboard)
        await watcher.waitForPendingWrites()
        watcher.stop()
        release.signal()
        await waitForRead(watcher)
        await watcher.waitForPendingWrites()
        XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)
    }

    private func waitForRead(_ watcher: ClipboardWatcher) async {
        let deadline = Date().addingTimeInterval(3)
        while watcher.isReadingPasteboard && Date() < deadline { await Task.yield() }
        XCTAssertFalse(watcher.isReadingPasteboard)
    }

    /// The clipboard changed while the first copy was being read: that
    /// read is dropped whole and the next poll records the newer copy.
    func testPollDropsAReadThatTheNextCopyOvertook() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        try withBoard { board in
            board.clearContents()
            let reads = ReadLog()
            let watcher = ClipboardWatcher(
                store: store,
                assetsDirectory: assetsDir,
                suppression: ClipboardSuppression(),
                pasteboard: board,
                readSnapshot: { pb in
                    let snapshot = ClipboardWatcher.readSnapshot(from: pb)
                    if reads.noteAndCount() == 1 {
                        pb.clearContents()
                        pb.setString("second", forType: .string)
                    }
                    return snapshot
                }
            )
            board.clearContents()
            board.setString("first", forType: .string)

            watcher.poll()
            spin(until: { !watcher.isReadingPasteboard })
            XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

            watcher.poll()
            spin(until: { (try? self.texts(in: store)) == ["second"] })
            XCTAssertEqual(try texts(in: store), ["second"])
        }
    }

    /// An empty clipboard answer (the source gave nothing) is not an error
    /// and does not stop later copies from being recorded.
    func testPollSurvivesAnEmptyAnswerFromTheSource() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        try withBoard { board in
            board.clearContents()
            let watcher = ClipboardWatcher(
                store: store,
                assetsDirectory: assetsDir,
                suppression: ClipboardSuppression(),
                pasteboard: board
            )
            board.clearContents()
            board.setString("   ", forType: .string)
            watcher.poll()
            spin(until: { !watcher.isReadingPasteboard })
            XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

            board.clearContents()
            board.setString("real", forType: .string)
            watcher.poll()
            spin(until: { (try? self.texts(in: store)) == ["real"] })
            XCTAssertEqual(try texts(in: store), ["real"])
        }
    }

    /// Whytap's own clipboard writes are skipped on the tick that sees
    /// them, without reading the content: releasing the hold a moment
    /// later must not let that write into history.
    func testPollSkipsWhytapsOwnWritesAtOnceWithoutReadingThem() throws {
        let assetsDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assetsDir) }
        let store = try makeStore()
        try withBoard { board in
            board.clearContents()
            let suppression = ClipboardSuppression()
            let reads = ReadLog()
            let watcher = ClipboardWatcher(
                store: store,
                assetsDirectory: assetsDir,
                suppression: suppression,
                pasteboard: board,
                readSnapshot: { pb in
                    reads.note(onMainThread: Thread.isMainThread)
                    return ClipboardWatcher.readSnapshot(from: pb)
                }
            )

            // Held flag: a dictation being pasted.
            suppression.setSuppressed(true)
            board.clearContents()
            board.setString("dictation", forType: .string)
            watcher.poll()
            suppression.setSuppressed(false)
            XCTAssertFalse(watcher.isReadingPasteboard)
            watcher.poll()
            spin(until: { false }, timeout: 0.1)

            // Covered generation: the restore after the paste.
            board.clearContents()
            board.setString("restored", forType: .string)
            suppression.suppressThrough(changeCount: board.changeCount)
            watcher.poll()
            spin(until: { false }, timeout: 0.1)

            XCTAssertEqual(reads.mainThreadFlags, [])
            XCTAssertTrue(try store.latestClipboardEntries(limit: 10).isEmpty)

            // The user's next copy is recorded as usual.
            board.clearContents()
            board.setString("mine", forType: .string)
            watcher.poll()
            spin(until: { (try? self.texts(in: store)) == ["mine"] })
            XCTAssertEqual(try texts(in: store), ["mine"])
        }
    }

    private final class ReadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var flags: [Bool] = []

        var mainThreadFlags: [Bool] {
            lock.lock()
            defer { lock.unlock() }
            return flags
        }

        func note(onMainThread: Bool) {
            lock.lock()
            flags.append(onMainThread)
            lock.unlock()
        }

        func noteAndCount() -> Int {
            lock.lock()
            defer { lock.unlock() }
            flags.append(false)
            return flags.count
        }
    }

    // MARK: - Helpers

    private static func makeWidePNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 860, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for x in 0..<860 {
            context.setFillColor(red: CGFloat(x % 13) / 12, green: CGFloat(x % 17) / 16, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 240))
        }
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private static func checkWideThumbnail(_ data: Data, original: Data) throws {
        XCTAssertTrue(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertLessThan(data.count, original.count / 2)
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(image.pixelsWide, 128)
        XCTAssertEqual(Double(image.pixelsHigh), 128 * 240 / 860.0, accuracy: 1)
    }

    /// Generates a 1×1 PNG using NSImage / NSBitmapImageRep so the
    /// thumbnail generator and CGImageSource have something legal to
    /// parse. Pure-Swift Data-of-bytes won't pass NSImage(data:) when
    /// the thumbnailer tries to render.
    static func makeSimplePNG() -> Data {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        image.lockFocus()
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        image.unlockFocus()
        guard
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else {
            return Data()
        }
        return png
    }
}

extension ClipboardWatcherTests {
    func test4KImageAndNewerCopyKeepOrderAndOnlyTheSidecarContainsTheOriginal() async throws {
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let assets = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assets) }
        let store = try makeStore()
        let watcher = ClipboardWatcher(store: store, assetsDirectory: assets, suppression: ClipboardSuppression(),
                                       clock: { Date(timeIntervalSince1970: 1) }, pasteboard: input)
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3840, pixelsHigh: 2160, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 3840 * 4, bitsPerPixel: 32
        ))
        memset(try XCTUnwrap(image.bitmapData), 0x77, image.bytesPerRow * image.pixelsHigh)
        let data = try XCTUnwrap(image.representation(using: .tiff, properties: [:]))
        let generation = input.changeCount + 1
        watcher.handleChange(snapshot: .init(text: nil, tiffData: data, pngData: nil, fileURLs: []), changeCount: generation)
        watcher.handleChange(snapshot: .init(text: "next", tiffData: nil, pngData: nil, fileURLs: []), changeCount: generation + 1)
        await watcher.waitForPendingWrites()
        let entries = try store.latestClipboardEntries(limit: 2)
        XCTAssertEqual(entries.first?.payload, .text("next"))
        guard case .image(let payload) = entries.last?.payload else { return XCTFail("expected image") }
        XCTAssertLessThan(payload.thumbnailData.count, 128 * 1024)
        let thumbnail = try XCTUnwrap(NSBitmapImageRep(data: payload.thumbnailData))
        XCTAssertEqual(thumbnail.pixelsWide, 128)
        XCTAssertEqual(thumbnail.pixelsHigh, 72)
        XCTAssertEqual(try Data(contentsOf: payload.sidecarURL(in: assets)), data)
    }

    func testBadImageNeverFallsBackToEmbeddingItsOriginalBytes() async throws {
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        let assets = makeTempDir()
        defer { try? FileManager.default.removeItem(at: assets) }
        let store = try makeStore()
        let watcher = ClipboardWatcher(store: store, assetsDirectory: assets,
                                       suppression: ClipboardSuppression(), pasteboard: input,
                                       thumbnail: { _ in nil })
        let data = try Self.makeWidePNG()
        watcher.handleChange(snapshot: .init(text: nil, tiffData: nil, pngData: data, fileURLs: []),
                             changeCount: input.changeCount + 1)
        await watcher.waitForPendingWrites()
        guard case .image(let payload) = try store.latestClipboardEntries(limit: 1).first?.payload
        else { return XCTFail("expected image with original sidecar") }
        XCTAssertTrue(payload.thumbnailData.isEmpty)
        XCTAssertEqual(try Data(contentsOf: payload.sidecarURL(in: assets)), data)
    }

    func testPNGDoesNotMaterializeAnUnneededTIFF() {
        withBoard { board in
            let provider = LazySource()
            let item = NSPasteboardItem()
            let png = Self.makeSimplePNG()
            item.setString("fallback", forType: .string)
            item.setData(png, forType: .png)
            item.setDataProvider(provider, forTypes: [.tiff])
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            let snapshot = ClipboardWatcher.readSnapshot(from: board)
            XCTAssertEqual(snapshot.text, "fallback")
            XCTAssertEqual(ClipboardWatcher.classify(snapshot), .image(png, "png"))
            XCTAssertNil(snapshot.tiffData)
            XCTAssertFalse(provider.requestedTypes.contains(.tiff))
        }
    }
}
