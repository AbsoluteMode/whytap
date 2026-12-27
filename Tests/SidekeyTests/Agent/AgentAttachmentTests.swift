import AppKit
import CoreText
import PDFKit
import XCTest
@testable import Sidekey

enum AgentAttachmentFixture {
    static func png() throws -> Data {
        let surface = try XCTUnwrap(AgentShotRenderer.bitmap(20, 10))
        surface.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        surface.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(surface.makeImage()))
            .representation(using: .png, properties: [:]))
    }

    static func text(in directory: URL, contents: String = "fixture-evidence") throws -> AgentAttachment {
        let url = directory.appendingPathComponent("private-fixture-name.txt")
        try Data(contents.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try .load(fileURL: url)
    }

    // Nil denotes a scanned page with no selectable text.
    static func pdf(_ pages: [String?], in directory: URL) throws -> URL {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 320, height: 450)
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        let scan = try XCTUnwrap(NSBitmapImageRep(data: AgentAttachmentFixture.png())?.cgImage)
        for text in pages {
            context.beginPDFPage(nil)
            if let text {
                let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)])
                context.textPosition = CGPoint(x: 5, y: 200)
                CTLineDraw(CTLineCreateWithAttributedString(line), context)
            } else {
                context.draw(scan, in: bounds)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let url = directory.appendingPathComponent("sample.pdf")
        try (bytes as Data).write(to: url)
        return url
    }
}

final class AgentAttachmentTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ data: Data, name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testTextIsSnapshotOfLocalDataIncludingUnicodeAndCode() throws {
        for name in ["readme.md", "numbers.csv", "fixture.json", "Source.swift", "no-extension"] {
            let value = "Сводка\t35\nprint(42)\n"
            let url = try write(Data(value.utf8), name: name)
            let item = try AgentAttachment.load(fileURL: url)
            try Data("replaced".utf8).write(to: url)
            XCTAssertEqual(item.text, value)
            XCTAssertEqual(item.name, name)
            XCTAssertNil(item.imageData)
        }
        let utf16 = try write(XCTUnwrap("Текст".data(using: .utf16)), name: "wide.txt")
        XCTAssertEqual(try AgentAttachment.load(fileURL: utf16).text, "Текст")
        let rich = try write(Data(#"{\rtf1\ansi A \b bold\b0  word.}"#.utf8), name: "text.rtf")
        XCTAssertTrue(try XCTUnwrap(AgentAttachment.load(fileURL: rich).text).contains("bold"))
    }

    func testInvalidAndNonLocalInputsAreRejectedWithoutNamesOrPaths() throws {
        let name = "unreadable-private-fixture"
        let link = directory.appendingPathComponent(name + ".lnk")
        let body = try write(Data("synthetic".utf8), name: "other.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: body)
        let sparse = try write(Data(), name: name + ".png")
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(AgentAttachment.byteLimit + 1))
        try handle.close()
        let urls = try [
            XCTUnwrap(URL(string: "https://example.invalid/" + name)), directory!, link, sparse,
            write(Data([0, 2, 4, 12]), name: name + ".bin"), write(Data(), name: name),
            write(Data("broken".utf8), name: name + ".pdf"),
            write(Data("broken".utf8), name: name + ".jpeg"),
            write(Data(#"{\rtf1\object value}"#.utf8), name: name + ".rtf")
        ]
        for url in urls {
            XCTAssertThrowsError(try AgentAttachment.load(fileURL: url)) { error in
                XCTAssertTrue(error is AgentAttachment.Failure)
                XCTAssertFalse(error.localizedDescription.contains(name))
                XCTAssertFalse(error.localizedDescription.contains(self.directory.path))
            }
        }
        XCTAssertThrowsError(try AgentAttachment.load(imageData: Data("text".utf8)))
    }

    func testImagePreviewIsTheEncodedSnapshotAndRequiresNoReopen() throws {
        let data = try AgentAttachmentFixture.png()
        let url = try write(data, name: "photo.png")
        let file = try AgentAttachment.load(fileURL: url)
        try FileManager.default.removeItem(at: url)
        let paste = try AgentAttachment.load(imageData: data)
        XCTAssertNotEqual(file.id, paste.id)
        XCTAssertEqual(file.imageData, paste.imageData)
        let preview = try XCTUnwrap(file.imageData)
        XCTAssertEqual(file.images, [preview])
        let image = try XCTUnwrap(NSBitmapImageRep(data: preview))
        XCTAssertEqual(image.pixelsWide, 20)
        XCTAssertEqual(image.pixelsHigh, 10)
        let pixel = try XCTUnwrap(image.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(pixel.redComponent, 0.9)
        XCTAssertLessThan(pixel.blueComponent, 0.1)
    }

    private func pdf(_ pages: [String?]) throws -> URL {
        try AgentAttachmentFixture.pdf(pages, in: directory)
    }

    func testTextPDFUsesTextAndLocalPreviewWhileScansAreNeverOmitted() throws {
        let text = try AgentAttachment.load(fileURL: pdf(["alpha", "omega"]))
        XCTAssertNotNil(text.imageData)
        XCTAssertTrue(text.images.isEmpty)
        XCTAssertTrue(try XCTUnwrap(text.text).contains("alpha"))
        XCTAssertTrue(try XCTUnwrap(text.text).contains("omega"))
        let mixed = try AgentAttachment.load(fileURL: pdf(["before", nil, "after"]))
        XCTAssertEqual(mixed.images.count, 1)
        XCTAssertTrue(try XCTUnwrap(mixed.text).contains("before"))
        XCTAssertTrue(try XCTUnwrap(mixed.text).contains("Page 2 is image 1"))
        XCTAssertTrue(try XCTUnwrap(mixed.text).contains("after"))
        let scan = try AgentAttachment.load(fileURL: pdf([nil, nil, nil]))
        XCTAssertEqual(scan.images.count, 3)
        XCTAssertEqual(scan.imageData, scan.images.first)
        XCTAssertNoThrow(try AgentAttachment.validate([scan]))
        let preview = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(scan.imageData)))
        XCTAssertEqual(preview.pixelsHigh, 1920)
        for x in [20, preview.pixelsWide - 20] {
            for y in [20, preview.pixelsHigh - 20] {
                let pixel = try XCTUnwrap(preview.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                XCTAssertGreaterThan(pixel.redComponent, 0.9)
                XCTAssertLessThan(pixel.blueComponent, 0.1)
            }
        }
    }

    func testPDFIncludesVisibleFieldsAndMarkupButLinksKeepTextRoute() async throws {
        let document = try XCTUnwrap(PDFDocument(url: pdf(["ordinary"])))
        let page = try XCTUnwrap(document.page(at: 0))
        let link = PDFAnnotation(bounds: CGRect(x: 5, y: 200, width: 100, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.invalid/")
        page.addAnnotation(link)
        let linked = try write(XCTUnwrap(document.dataRepresentation()), name: "linked.pdf")
        let text = try AgentAttachment.load(fileURL: linked)
        XCTAssertTrue(text.images.isEmpty)
        XCTAssertTrue(try XCTUnwrap(text.text).contains("ordinary"))

        let field = PDFAnnotation(bounds: CGRect(x: 20, y: 330, width: 200, height: 60), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "Fixture"
        field.widgetStringValue = "VISIBLE VALUE"
        field.font = NSFont.systemFont(ofSize: 22)
        field.fontColor = .black
        page.addAnnotation(field)
        let mark = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 80, height: 80), forType: .square, withProperties: nil)
        mark.interiorColor = .red
        page.addAnnotation(mark)
        let file = try write(XCTUnwrap(document.dataRepresentation()), name: "annotated.pdf")
        let attachment = try await Task.detached { try AgentAttachment.load(fileURL: file) }.value
        XCTAssertEqual(attachment.images.count, 1)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(attachment.images.first)))
        let scale = CGFloat(bitmap.pixelsHigh) / 450
        func pixel(_ x: Int, _ y: Int) -> NSColor? {
            bitmap.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.deviceRGB)
        }
        let square = try XCTUnwrap(pixel(90, 360))
        XCTAssertGreaterThan(square.redComponent, 0.9)
        XCTAssertLessThan(square.blueComponent, 0.1)
        let ink = (65..<112).contains { y in
            (25..<212).contains { x in (pixel(x, y)?.redComponent ?? 1) < 0.6 }
        }
        XCTAssertTrue(ink, "The visible form value was omitted")
    }

    func testOversizedDocumentOrCombinationFailsAsAWhole() throws {
        XCTAssertNoThrow(try AgentAttachment.load(fileURL: pdf(Array(repeating: "sample", count: 101))))
        XCTAssertThrowsError(try AgentAttachment.load(fileURL: pdf(Array(repeating: nil, count: 32)))) {
            XCTAssertEqual($0 as? AgentAttachment.Failure, .context)
        }
        let value = String(repeating: "x", count: NativeAgentModel.maximumTextBudget / 2)
        let item = try AgentAttachmentFixture.text(in: directory, contents: value)
        XCTAssertThrowsError(try AgentAttachment.validate([item, item]))
    }
}
