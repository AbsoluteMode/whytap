import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class AgentComposerAttachmentTests: XCTestCase {
    private let area = CGRect(x: -1440, y: 80, width: 1440, height: 900)

    private func composer(submit: @escaping (String, [AgentAttachment]) -> Void = { _, _ in
        XCTFail("Attachments must wait for explicit submission")
    }) -> IslandAgentComposerPanel {
        let panel = IslandAgentComposerPanel()
        panel.layoutForTesting(width: 248, height: 36)
        panel.setUpAttachments(at: panel.frame, ring: CGRect(x: 260, y: 0, width: 48, height: 48),
                               visibleArea: CGRect(x: 0, y: 0, width: 800, height: 600), submitFiles: submit)
        XCTAssertTrue(panel.makeFirstResponder(panel.composerTextViewForTesting))
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
        return panel
    }

    private func settle(_ draft: AgentComposerAttachments) async throws {
        for _ in 0..<300 {
            if !draft.items.contains(where: { if case .pending = $0.state { return true }; return false }) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Attachment load did not settle")
    }

    private func png() throws -> Data {
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18, pixelsHigh: 12,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.setColor(NSColor(deviceRed: 0.2, green: 0.45, blue: 0.78, alpha: 1), atX: 4, y: 4)
        return try XCTUnwrap(image.representation(using: .png, properties: [:]))
    }

    func testPastePreservesTextSelectionAndOnlyReturnSubmits() async throws {
        var sent: [(String, [AgentAttachment])] = []
        let panel = composer { sent.append(($0, $1)) }
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Where is this?", forType: .string)
        XCTAssertTrue(text.readSelection(from: pasteboard))
        XCTAssertEqual(text.string, "Where is this?")
        XCTAssertTrue(panel.attachments.items.isEmpty)
        text.setSelectedRange(NSRange(location: 3, length: 2))
        pasteboard.clearContents()
        pasteboard.setData(try png(), forType: .png)
        XCTAssertTrue(text.readSelection(from: pasteboard))
        XCTAssertEqual(panel.attachments.items.count, 1)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(text.string, "Where is this?")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 3, length: 2))
        try await settle(panel.attachments)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(panel.firstResponder === text)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.0, "Where is this?")
        XCTAssertNotNil(sent.first?.1.first?.imageData)
        XCTAssertTrue(panel.attachments.items.isEmpty)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testFileDropCancelThenDropKeepsFocusAndRemovesOnlyChosenFile() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try "Example".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let drag = FakeDrag(files: [], at: NSPoint(x: 26, y: 17))
        drag.draggingPasteboard.setString(url.absoluteString, forType: .fileURL)
        let target = try XCTUnwrap(panel.contentView as? AgentComposerDropTarget)
        XCTAssertLessThanOrEqual(panel.level.rawValue, Int(CGWindowLevelForKey(.draggingWindow)))
        XCTAssertEqual(target.draggingEntered(drag), .copy)
        target.draggingExited(drag)
        XCTAssertEqual(target.layer?.borderWidth, 0)
        XCTAssertTrue(panel.attachments.items.isEmpty)
        text.string = "Summarize"
        text.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertEqual(text.dragOperation(for: drag, type: .fileURL), .copy)
        XCTAssertTrue(text.performDragOperation(drag))
        panel.attachments.add([.image(try png())])
        try await settle(panel.attachments)
        let files = try XCTUnwrap(panel.attachments.submission)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.first?.name, url.lastPathComponent)
        XCTAssertEqual(files.first?.text, "Example")
        XCTAssertNotNil(files.last?.imageData)
        let strip = panel.attachmentStripForTesting
        let scroll = try XCTUnwrap(strip.contentView as? NSScrollView)
        let tile = try XCTUnwrap(scroll.documentView?.subviews.first as? AgentAttachmentTile)
        XCTAssertFalse(tile.showsRemove)
        tile.pointer(CGPoint(x: 17, y: 24))
        XCTAssertTrue(tile.showsRemove)
        XCTAssertNil(tile.hitTest(CGPoint(x: 17, y: 24)))
        XCTAssertTrue(tile.hitTest(CGPoint(x: 54, y: 23)) === tile)
        tile.pointer(nil)
        XCTAssertFalse(tile.showsRemove)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertTrue(tile.showsRemove)
        text.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(panel.attachments.submission, Array(files.suffix(1)))
        XCTAssertEqual(text.string, "Summarize")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 0))
        XCTAssertTrue(panel.firstResponder === text)
        let remaining = try XCTUnwrap(scroll.documentView?.subviews.first as? AgentAttachmentTile)
        XCTAssertEqual(remaining.accessibilityLabel(), "Remove Image")
        XCTAssertTrue(remaining.isAccessibilityElement())
        XCTAssertTrue(remaining.accessibilityPerformPress())
        XCTAssertTrue(panel.attachments.items.isEmpty)
        XCTAssertTrue(panel.firstResponder === text)
        XCTAssertFalse(panel.isVisible || strip.isVisible)
    }

    func testCancelledAndFailedAttachmentsCannotReachNewDraft() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        panel.attachments.add([.image(try png()), .image(try png())])
        panel.hide()
        XCTAssertTrue(panel.attachments.items.isEmpty)
        XCTAssertFalse(panel.acceptsAttachments)
        var counts: [Int] = []
        panel.setUpAttachments(at: panel.frame, ring: .zero, visibleArea: area) { prompt, files in
            XCTAssertTrue(prompt.isEmpty)
            counts.append(files.count)
        }
        panel.attachments.add([.image(Data([1, 2])), .image(try png())])
        try await settle(panel.attachments)
        XCTAssertNil(panel.attachments.submission)
        XCTAssertEqual(panel.attachments.items.count, 2)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(counts, [])
        let first = try XCTUnwrap(panel.attachments.items.first)
        guard case .failed = first.state else { return XCTFail("Unreadable file had no error") }
        panel.attachments.remove(first.id)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(counts, [1])
    }

    func testAttachFileMenuCancelChoiceAndReopenAsGoogle() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = try XCTUnwrap(panel.composerTextViewForTesting as? IslandAgentComposerTextView)
        text.string = "Read this"
        text.setSelectedRange(NSRange(location: 4, length: 0))
        let original = NSMenu()
        original.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try "Example file".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        var selected: [URL] = []
        text.chooseFile = { [weak panel] in panel?.finishFileChoice(selected) }
        let menu = try XCTUnwrap(text.menuIncludingAttachments(original))
        XCTAssertEqual(menu.items.first?.title, "Attach File…")
        XCTAssertEqual(menu.items.last?.title, "Paste")
        XCTAssertEqual(original.items.count, 1)
        XCTAssertTrue(text.validateMenuItem(menu.items[0]))
        menu.performActionForItem(at: 0)
        XCTAssertTrue(panel.attachments.items.isEmpty)
        XCTAssertTrue(panel.firstResponder === text)
        selected = [url]
        menu.performActionForItem(at: 0)
        try await settle(panel.attachments)
        XCTAssertEqual(panel.attachments.submission?.first?.text, "Example file")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 0))
        XCTAssertEqual(text.string, "Read this")
        panel.hide()
        panel.setUpAttachments(at: panel.frame, ring: .zero, visibleArea: area, submitFiles: nil)
        XCTAssertTrue(text.menuIncludingAttachments(original) === original)
        XCTAssertFalse(text.registeredDraggedTypes.contains(.fileURL))
        XCTAssertTrue(panel.contentView?.registeredDraggedTypes.isEmpty == true)
        XCTAssertTrue(panel.attachments.items.isEmpty)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testCopiedFileWinsOverFallbackTextAndImageOnlyOnce() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try "Copy".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("Example.txt", forType: .string)
        item.setData(try png(), forType: .png)
        item.setString(url.absoluteString, forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertTrue(text.readSelection(from: pasteboard))
        try await settle(panel.attachments)
        XCTAssertEqual(panel.attachments.submission?.count, 1)
        XCTAssertEqual(panel.attachments.submission?.first?.text, "Copy")
        XCTAssertEqual(text.string, "")
    }

    func testOverflowAndKeyboardTraversalDoNotMoveOrReplaceTheLine() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        text.string = "Compare all"
        text.setSelectedRange(NSRange(location: 7, length: 0))
        let field = panel.frame
        panel.attachments.add(Array(repeating: .image(try png()), count: 6))
        try await settle(panel.attachments)
        let strip = panel.attachmentStripForTesting
        let scroll = try XCTUnwrap(strip.contentView as? NSScrollView)
        let row = try XCTUnwrap(scroll.documentView)
        XCTAssertEqual(row.subviews.count, 6)
        XCTAssertLessThanOrEqual(strip.frame.width, field.width)
        XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(scroll.documentVisibleRect.minX, 0)
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(panel.attachments.items.count, 6)
        text.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(panel.attachments.items.count, 5)
        XCTAssertTrue(panel.firstResponder === text)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(panel.frame, field)
        text.insertText("!", replacementRange: text.selectedRange())
        XCTAssertEqual(text.string, "Compare! all")
    }

    func testGoogleKeepsPlainEditorAndNoFileDestination() {
        let panel = IslandAgentComposerPanel()
        defer { panel.close() }
        panel.layoutForTesting(width: 248, height: 36)
        panel.setUpAttachments(at: panel.frame, ring: .zero, visibleArea: area, submitFiles: nil)
        XCTAssertFalse(panel.acceptsAttachments)
        XCTAssertTrue(panel.contentView?.registeredDraggedTypes.isEmpty == true)
        XCTAssertEqual(panel.level, .screenSaver)
    }

    func testFailedFileScrollsIntoViewAndCannotBeSkippedByReturn() async throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        panel.attachments.add([.unreadable] + Array(repeating: .image(try png()), count: 6))
        try await settle(panel.attachments)
        let scroll = try XCTUnwrap(panel.attachmentStripForTesting.contentView as? NSScrollView)
        let row = try XCTUnwrap(scroll.documentView)
        let first = try XCTUnwrap(row.subviews.first as? AgentAttachmentTile)
        XCTAssertTrue(first.hasError)
        XCTAssertTrue(scroll.documentVisibleRect.contains(first.frame))
        row.scrollToVisible(try XCTUnwrap(row.subviews.last).frame)
        XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(scroll.documentVisibleRect.contains(first.frame))
        XCTAssertEqual(panel.attachments.items.count, 7)
        first.performClick(nil)
        XCTAssertEqual(panel.attachments.submission?.count, 6)
        XCTAssertTrue(panel.firstResponder === text)
    }

    func testMarkedTextAndInsertionSurviveAddingAndRemovingPreview() throws {
        let panel = composer()
        defer { panel.close() }
        let text = panel.composerTextViewForTesting
        text.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = text.markedRange()
        let selected = text.selectedRange()
        XCTAssertTrue(text.hasMarkedText())
        panel.attachments.add([.image(try png())])
        XCTAssertEqual(text.markedRange(), marked)
        panel.attachments.remove(try XCTUnwrap(panel.attachments.items.first).id)
        XCTAssertEqual(text.markedRange(), marked)
        XCTAssertEqual(text.selectedRange(), selected)
        XCTAssertTrue(text.hasMarkedText())
        text.unmarkText()
        XCTAssertEqual(text.string, "abc")
    }

    func testOutsideClickAndDragAreDifferentGestures() {
        typealias Policy = IslandAgentComposerOutsideClickPolicy
        XCTAssertEqual(Policy.outsidePress(buttonDown: true, dragCountChanged: false), .wait)
        XCTAssertEqual(Policy.outsidePress(buttonDown: false, dragCountChanged: false), .dismiss)
        XCTAssertEqual(Policy.outsidePress(buttonDown: true, dragCountChanged: true), .drag)
        XCTAssertEqual(Policy.outsidePress(buttonDown: false, dragCountChanged: true), .drag)
    }

    func testPreviewStaysAboveFieldAndOffRingAtEveryEdge() {
        for side in [IslandPosition.left, .right, .bottom, .top] {
            for step in 0...100 {
                let fraction = CGFloat(step) / 100
                let layout = EdgeAnchor(side: side, fraction: fraction).inputLayout(in: area)
                let field = AgentAttachmentStrip.adjustedField(layout.composer, in: area)
                XCTAssertEqual(field.minX, layout.composer.minX)
                XCTAssertEqual(field.maxY, min(area.maxY - 54, layout.composer.maxY))
                for width: CGFloat in [66, 135, 204, 220, 550] {
                    let strip = AgentAttachmentStrip.placement(width: width, field: field,
                                                               ring: layout.ring, in: area)
                    XCTAssertEqual(strip.minY, field.maxY + 6)
                    XCTAssertTrue(area.contains(strip))
                    XCTAssertFalse(layout.ring.intersects(strip))
                    XCTAssertGreaterThanOrEqual(strip.width, 66)
                }
            }
        }
    }
}
