import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

enum AgentFixture {
    static func screen(scale: CGFloat = 2) throws -> AgentShotSource {
        let size = CGSize(width: 860, height: 310)
        let context = try XCTUnwrap(AgentShotRenderer.bitmap(Int(size.width * scale), Int(size.height * scale)))
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(CGPath(roundedRect: CGRect(x: 69, y: 45, width: 740, height: 220),
                               cornerWidth: 18, cornerHeight: 18, transform: nil))
        context.fillPath()
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = old }
        for (index, line) in ["Сегодня, 12:30", "Да, я считаю, что Opus 5.6 лучше меня", "во всём, даже в сложных задачах.", "Please review the final version."].enumerated() {
            let font = NSFont.systemFont(ofSize: index == 0 ? 16 : 25, weight: index == 0 ? .medium : .regular)
            (line as NSString).draw(at: CGPoint(x: 104, y: 217 - index * 46),
                                    withAttributes: [.font: font, .foregroundColor: NSColor(white: index == 0 ? 0.38 : 0.08, alpha: 1)])
        }
        return AgentShotSource(image: try XCTUnwrap(context.makeImage()), display: 7, scale: scale)
    }

    @MainActor
    static func begin(_ workspace: AgentWorkspace, id: String = "test", route: String = "fixture",
                      directory: URL = URL(fileURLWithPath: "/tmp/test-fixture"),
                      options: AgentRunOptions = .init()) throws -> AgentWorkTurn {
        let conversation = NativeAgentConversation(id: id, route: route, updatedAt: Date(), pairs: [])
        return try XCTUnwrap(workspace.begin(conversation: conversation, directory: directory, options: options))
    }

    static func decode(_ result: NativeAgentToolResult) throws -> AppControlResponse {
        try JSONDecoder().decode(AppControlResponse.self, from: Data(result.text.utf8))
    }
}

@MainActor
final class AgentWorkspaceTests: XCTestCase {
    func testOneShotAcrossTurnsUsesFrozenPixelsAndAtomicRevisions() async throws {
        let source = try AgentFixture.screen()
        var captures = 0, copied: [Data] = []
        let workspace = AgentWorkspace(ports: .init(capture: { _ in captures += 1; return source },
            export: { bytes, destination in XCTAssertEqual(destination, "copy"); copied.append(bytes); return nil }))
        let first = try AgentFixture.begin(workspace)
        let capture = try await first.shot(.shotCapture, [:])
        XCTAssertTrue(capture.performed)
        XCTAssertNil(capture.image)
        let id = try XCTUnwrap(capture.data["id"]?.string)
        let mark: AppControlValue = .object(["op": .string("rectangle"), "rect": .array([.int(100), .int(310), .int(610), .int(340)])])
        let firstEdit: AgentFields = ["id": .string(id), "revision": .int(1), "edits": .array([mark])]
        let change = try await first.shot(.shotEdit, firstEdit)
        XCTAssertEqual(change.data["revision"], .int(2))
        XCTAssertTrue(first.hasPreview)
        let next = try AgentFixture.begin(workspace)
        XCTAssertFalse(first.hasPreview)
        XCTAssertTrue(next.prompt.contains(id))
        XCTAssertTrue(workspace.shots.first?.source.image === source.image)
        let stale = await next.execute(.shotEdit, firstEdit)
        XCTAssertEqual(try AgentFixture.decode(stale).data.object?["code"], .string("conflict"))
        let failed = await next.execute(.shotEdit, ["id": .string(id), "revision": .int(2),
            "edits": .array([mark, .object(["op": .string("remove"), "mark": .string("fiction")])])])
        XCTAssertFalse(try AgentFixture.decode(failed).ok)
        XCTAssertEqual(workspace.shots.first?.state.marks.count, 1)
        let update: AppControlValue = .object(["op": .string("ellipse"), "mark": .string("m1"),
            "color": .string("green"), "rect": .array([.int(120), .int(410), .int(523), .int(80)])])
        _ = try await next.shot(.shotEdit, ["id": .string(id), "revision": .int(2), "edits": .array([update])])
        XCTAssertEqual(workspace.shots.first?.state.marks.map(\.kind), ["ellipse"])
        XCTAssertEqual(workspace.shots.first?.state.marks.first?.id, "m1")
        XCTAssertEqual(captures, 1)
        XCTAssertTrue(copied.isEmpty)
        for (i, action) in ["undo", "redo"].enumerated() {
            _ = try await next.shot(.shotEdit, ["id": .string(id), "revision": .int(3+i),
                                                "edits": .array([.object(["op": .string(action)])])])
            XCTAssertEqual(workspace.shots.first?.state.marks.first?.kind, i == 0 ? "rectangle" : "ellipse")
        }
        let export = try await next.shot(.shotExport, ["id": .string(id), "revision": .int(5), "to": .string("copy")])
        XCTAssertTrue(export.performed)
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(NSBitmapImageRep(data: try XCTUnwrap(copied.first))?.pixelsWide, source.image.width)
        XCTAssertTrue(workspace.preview?.image === workspace.shots.first?.rendered)
        XCTAssertEqual(captures, 1)
    }

    func testVisionWarmStartAndRepeatedUse() async throws {
        let source = try AgentFixture.screen()
        await ScreenshotTextDetector.warmUp().value
        for _ in 0..<4 {
            let strings = try await AgentShotLine.recognize(source)
            XCTAssertTrue(strings.contains { $0.text.contains("лучше меня") })
        }
    }

    func testIsolatedVisionWorkerUsesSamePixelsAndWordBoxes() async throws {
        let source = try AgentFixture.screen()
        let rows = try await AgentShotRecognition.isolated(source.image)
        let lines = try AgentShotLine.map(rows, to: source)
        let boxes = try AgentShotLine.match("Opus 5.6 лучше меня во всём", in: lines)
        XCTAssertEqual(boxes.count, 2)
        XCTAssertTrue(lines.contains { $0.text.contains("Please review") })
        XCTAssertGreaterThan(boxes[0].minX, 260)
        XCTAssertLessThan(boxes[1].maxX, 285)
    }

    func testVisionFindsRussianEnglishAndWrappedPhraseOnRetina() async throws {
        let source = try AgentFixture.screen()
        var shot = AgentShot(source: source)
        try await shot.recognize()
        let lines = try XCTUnwrap(shot.lines)
        let text = lines.map(\.text).joined(separator: " ")
        XCTAssertTrue(text.contains("лучше меня"), text)
        XCTAssertTrue(text.contains("Please review"), text)
        let match = try AgentShotLine.match("Opus 5.6 лучше меня во всем", in: lines)
        XCTAssertEqual(match.count, 2)
        XCTAssertGreaterThan(match[0].minX, 260)
        XCTAssertLessThan(match[0].maxX, 690)
        XCTAssertGreaterThan(match[0].minY, 150)
        XCTAssertLessThan(match[1].minX, 145)
        XCTAssertLessThan(match[1].maxX, 285)
        let edited = try await shot.editing([["op": .string("highlight"), "quote": .string("Opus 5.6 лучше меня во всём")]])
        XCTAssertEqual(edited.state.marks.first?.regions.count, 2)
        let line = try XCTUnwrap(lines.first { $0.text.contains("сложных") })
        let revised = try await edited.editing([["op": .string("rectangle"), "mark": .string("m1"),
                                                 "lines": .array([.int(line.id)]), "padding": .int(6)]])
        XCTAssertEqual(revised.state.marks.count, 1)
        XCTAssertTrue(try XCTUnwrap(revised.state.marks.first).bounds.contains(line.rect))
        XCTAssertFalse(try XCTUnwrap(revised.state.marks.first).bounds.intersects(match[0]))
        try Self.evidence(edited.rendered, "phrase")
        try Self.evidence(revised.rendered, "second-line")
    }

    static func evidence(_ image: CGImage, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_AGENT_FIXTURES"] else { return }
        try ScreenshotDownload.png(image, scale: 2).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }

    func testRecognitionRetryAlwaysUsesOneFrameAndCancellationIsFinal() async throws {
        let original = try AgentFixture.screen()
        var retry = AgentShot(source: original)
        var attempts = 0
        try await retry.recognize { frame in
            attempts += 1
            XCTAssertTrue(frame.image === original.image)
            if attempts == 1 { throw ScreenshotImageError.rendering }
            return []
        }
        XCTAssertEqual(attempts, 2)
        try await retry.recognize { _ in XCTFail("OCR already cached"); return [] }
        var stop = AgentShot(source: original)
        attempts = 0
        do {
            try await stop.recognize { _ in attempts += 1; throw CancellationError() }
            XCTFail("expected cancellation")
        } catch { XCTAssertEqual(error as? AgentWorkError, .cancelled) }
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(stop.lines)
    }

    func testNoMatchAndTwoMatchesNeedClarification() throws {
        let line = AgentShotLine(id: 1, text: "Opus 5.6", rect: CGRect(x: 10, y: 55, width: 150, height: 20)) { _ in nil }
        let second = AgentShotLine(id: 2, text: "OPUS 5.6", rect: CGRect(x: 10, y: 20, width: 150, height: 20)) { _ in nil }
        for (query, failure) in [("Opus 5.6", "ambiguous_text"), ("Opus 5", "word_bounds"), ("Opus 5.5", "text_not_found")] {
            XCTAssertThrowsError(try AgentShotLine.match(query, in: failure == "word_bounds" ? [line] : [line, second])) {
                XCTAssertEqual(($0 as? AgentWorkError)?.response.data.object?["code"], .string(failure))
            }
        }
        XCTAssertEqual(try AgentShotLine.match("Opus 5.6", in: [second]), [second.rect])
    }

    func testRedactAndCropKeepOriginalOutOfPNGAndText() async throws {
        for scale: CGFloat in [1, 2] {
            var shot = try AgentShot(source: AgentFixture.screen(scale: scale))
            shot.lines = [AgentShotLine(id: 1, text: "secret", rect: CGRect(x: 125, y: 132, width: 220, height: 20)) { _ in nil }]
            let edited = try await shot.editing([
                ["op": .string("redact"), "lines": .array([.int(1)])],
                ["op": .string("highlight"), "rect": .array([.int(100), .int(410), .int(420), .int(210)])],
                ["op": .string("crop"), "rect": .array([.int(100), .int(300), .int(500), .int(400)])]
            ])
            XCTAssertEqual(try edited.transcript(0)["lines"], .array([]))
            let png = try await AgentShotOutput.png(edited.rendered, scale: scale)
            let image = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertEqual(image.pixelsWide, Int(430 * scale))
            XCTAssertEqual(image.pixelsHigh, Int(124 * scale))
            let black = try XCTUnwrap(image.colorAt(x: Int(70 * scale), y: Int(76 * scale))?.usingColorSpace(.sRGB))
            XCTAssertEqual(black.redComponent, 0)
            XCTAssertEqual(black.greenComponent, 0)
            XCTAssertEqual(black.blueComponent, 0)
            XCTAssertEqual(black.alphaComponent, 1)
            let visible = try XCTUnwrap(image.colorAt(x: 12, y: 12)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(visible.redComponent, 0.8)
        }
    }

    func testDraftFollowUpUndoAndIsolation() async throws {
        let workspace = AgentWorkspace(ports: .init())
        let first = try AgentFixture.begin(workspace)
        let item = try first.draft(.draft, ["text": .string("Раз, два, три")])
        let id = try XCTUnwrap(item.data["id"])
        let next = try AgentFixture.begin(workspace)
        let edit: AgentFields = ["id": id, "revision": .int(1), "find": .string("два"), "op": .string("replace"), "text": .string("пять")]
        let updated = try next.draft(.draftEdit, edit)
        XCTAssertEqual(updated.data["text"], .string("Раз, пять, три"))
        XCTAssertFalse(next.prompt.contains("Раз, пять"))
        XCTAssertThrowsError(try next.draft(.draftEdit, edit))
        let undo = try next.draft(.draftEdit, ["id": id, "revision": .int(2), "op": .string("undo")])
        XCTAssertEqual(undo.data["text"], item.data["text"])
        XCTAssertEqual(undo.data["revision"], .int(3))
        let other = try AgentFixture.begin(workspace, route: "another model")
        XCTAssertThrowsError(try next.validate())
        XCTAssertThrowsError(try other.draft(.draftRead, ["id": id]))
        XCTAssertNil(workspace.current)
    }

    func testCancelledSupersededDelayedCaptureCannotPublish() async throws {
        let image = try AgentFixture.screen()
        var pending: CheckedContinuation<AgentShotSource, Never>?
        let workspace = AgentWorkspace(ports: .init(capture: { _ in await withCheckedContinuation { pending = $0 } }))
        let turn = try AgentFixture.begin(workspace)
        let task = Task { await turn.execute(.shotCapture, [:]) }
        while pending == nil { await Task.yield() }
        _ = try AgentFixture.begin(workspace, id: "other")
        pending?.resume(returning: image)
        let result = await task.value
        XCTAssertFalse(try AgentFixture.decode(result).ok)
        XCTAssertTrue(workspace.shots.isEmpty)
        XCTAssertNil(workspace.preview)
    }
}
