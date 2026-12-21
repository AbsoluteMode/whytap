import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Sidekey

@MainActor
final class MeetingDownloadTests: XCTestCase {
    private let sample = """
    <!-- protocol:v1 -->
    # Открытие выставки
    Открываем зал 12 июня. К этому дню нужно напечатать афиши и проверить свет у входа.

    ## Задачи
    - Передать макет афиши в типографию — Анна — 7 июня
      - Попросить цветопробу на матовой бумаге
    - Проверить освещение во дворе — Илья — 10 июня

    ## Решения
    - Оставляем вход со двора на время ремонта вестибюля.
    - В первый день пускаем посетителей без билетов.

    ## Открытые вопросы
    - Кто встретит фотографа в день открытия?
    """

    func testFilesMatchPreviewAndOmitTranscriptAndPrivateMarkers() throws {
        let task = try XCTUnwrap(MeetingProtocolParser.parse(sample)?.tasks.first)
        let updated = MeetingTask(id: task.id, task: "Согласовать тираж", assignee: nil, deadline: "9 июня", comment: nil)
        let source = try XCTUnwrap(MeetingProtocolParser.replacing(task, with: updated, in: sample))
        let download = try XCTUnwrap(MeetingDownload(source + "\n## Transcript\nPrivate text"))
        XCTAssertEqual(download.fileName(.html), "Открытие выставки.html")
        XCTAssertEqual(download.fileName(.markdown), "Открытие выставки.md")
        XCTAssertTrue(download.markdown.contains("Илья · 10 июня"))
        XCTAssertFalse(download.markdown.contains("Assignee:"))
        XCTAssertEqual(MeetingDownload.Format.markdown.type.preferredFilenameExtension, "md")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for format in MeetingDownload.Format.allCases {
            let url = folder.appendingPathComponent(download.fileName(format))
            try MeetingDownloadFile(download, format: format).bytes.write(to: url)
            let saved = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(saved, download.contents(format))
            XCTAssertTrue(saved.contains("Согласовать тираж"))
            XCTAssertTrue(saved.contains("9 июня"))
            for hidden in ["Private text", task.id, "protocol:v1", "task:", task.task] {
                XCTAssertFalse(saved.contains(hidden))
            }
        }
        XCTAssertNil(MeetingDownload("\n  "))
        XCTAssertNil(MeetingDownload("## Transcript\nJust a transcript"))
        XCTAssertNil(MeetingDownload("## Transcript\r\nJust a transcript"))
    }

    func testFreeformEditsDoNotDisappearWhenTypedListsCannotRepresentThem() throws {
        let source = sample + "\nКомментарий от руки\n## Контакты\n- Директор зала"
        let download = try XCTUnwrap(MeetingDownload(source))
        for text in [download.html, download.markdown] {
            for part in ["Комментарий от руки", "Директор зала", "Проверить освещение"] {
                XCTAssertTrue(text.contains(part))
            }
            XCTAssertFalse(text.contains("protocol:v1"))
        }
    }

    func testHoverBridgePinAndDismiss() async throws {
        let menu = MeetingDownloadMenu()
        menu.hover(button: true, inside: true, source: sample)
        menu.hover(button: true, inside: false, source: sample)
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertNil(menu.download)
        menu.hover(button: true, inside: true, source: sample)
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(menu.presentation, .hovering)
        menu.hover(button: true, inside: false, source: sample)
        menu.hover(button: false, inside: true, source: sample)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(menu.presentation, .hovering)
        menu.hover(button: false, inside: false, source: sample)
        menu.toggle(sample)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(menu.presentation, .pinned)
        menu.toggle(sample)
        XCTAssertNil(menu.download)
        menu.hover(button: true, inside: true, source: sample)
        menu.dismiss()
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertNil(menu.download, "A pending hover must not reopen an old meeting")
        menu.toggle("# Other note")
        XCTAssertFalse(try XCTUnwrap(menu.download).html.contains("выставки"))
        menu.dismiss()
        XCTAssertEqual(menu.presentation, .closed)
    }

    func testReaderAndDownloadOffscreen() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_MINUTES_SHOTS"] else {
            throw XCTSkip("Set WHYTAP_MINUTES_SHOTS to save the reader and preview.")
        }
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = MeetingDetailModel()
        let id = UUID()
        model.load(id: id, noteMarkdown: sample, noteBlocks: [], transcriptBlocks: [], hasTranscript: false, version: 1)
        let planner = PlannerStore(url: scratch.appendingPathComponent("planner.json"))
        try MeetingTaskTodo(meetingID: id, task: XCTUnwrap(model.noteProtocol?.tasks.last)).add(to: planner)
        model.todoStore = planner
        model.onSaveTask = { _, _, _ in nil }
        let download = try XCTUnwrap(MeetingDownload(sample))
        for format in MeetingDownload.Format.allCases {
            try MeetingDownloadFile(download, format: format).bytes
                .write(to: folder.appendingPathComponent("sample." + (format == .html ? "html" : "md")))
        }
        for dark in [false, true] {
            let width: CGFloat = dark ? 460 : 720
            let root = MeetingDetailContentView(model: model).background(MacSettingsTheme.bgContent)
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 660)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.close() }
            XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
            }
            func click(_ x: CGFloat, _ top: CGFloat) async throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type,
                        location: NSPoint(x: x, y: host.bounds.height - top), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                    try await settle()
                }
            }
            func web(in view: NSView) -> WKWebView? {
                if let web = view as? WKWebView { return web }
                return view.subviews.compactMap { web(in: $0) }.first
            }
            func capture(_ state: String) throws {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: folder.appendingPathComponent("\(state)-\(dark ? "dark" : "light").png"))
            }
            try await settle()
            try capture("reader")
            let edge = min(width - 30, width / 2 + MeetingProtocolView.columnWidth / 2)
            try await click(edge - 48, 25)
            let preview = try XCTUnwrap(web(in: host))
            // The navigation title is available before the page is painted.
            // Check the high-contrast ink in the document, below the toolbar.
            var painted = false
            for _ in 0..<50 {
                try await settle()
                guard !preview.isLoading, !preview.bounds.isEmpty else { continue }
                let rect = preview.convert(preview.bounds, to: host).insetBy(dx: 10, dy: 10)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: bitmap)
                var ink = 0
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 6) {
                    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 6) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if dark ? color.redComponent > 0.62 : color.redComponent < 0.42 { ink += 1 }
                    }
                }
                if ink > 70 { painted = true; break }
            }
            XCTAssertTrue(painted, "HTML must be visible in the preview")
            XCTAssertFalse(preview.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            XCTAssertFalse(preview.configuration.websiteDataStore.isPersistent)
            XCTAssertEqual(preview.title, "Открытие выставки")
            try capture("download")
            try await click(edge - 260, 68)
            XCTAssertNil(web(in: host))
            try capture("markdown")
            try await click(edge - 348, 68)
            XCTAssertNotNil(web(in: host), "HTML must reopen from Markdown")
            try await click(edge - 46, 26)
            XCTAssertNil(web(in: host))
            try capture("dismissed")
            try await click(edge - 48, 25)
            XCTAssertNotNil(web(in: host))
            model.activeTab = .transcribe
            try await settle()
            XCTAssertNil(web(in: host))
            model.activeTab = .note
            try await settle()
            XCTAssertNil(web(in: host))
            if dark {
                let long = sample
                    .replacingOccurrences(of: "Открытие выставки", with: "Выставка книжной графики и встреча с художниками в июне")
                    .replacingOccurrences(of: "Анна — 7 июня", with: "Анна Александровна Ковалевская — 7 июня до 14:30")
                model.load(id: UUID(), noteMarkdown: long, noteBlocks: [], transcriptBlocks: [], hasTranscript: false, version: 1)
                try await settle()
                try capture("long")
            }
        }
    }
}
