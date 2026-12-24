import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// All views stay beyond every display at zero window opacity. Sample the
/// backing store, never the desktop or a window in the working app.
@MainActor
final class EdgeMotionProbeTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var opened = false
        @Published var mode = IslandHoverPanelMode.history
        @Published var compact = false
    }

    private struct Panel: View {
        @ObservedObject var state: Model

        var body: some View {
            ZStack {
                Color.black
                if state.opened {
                    Color.white.frame(width: 240, height: state.compact ? 80 : 122)
                        .modifier(EdgeCommandEntrance(mode: state.mode, side: .right))
                }
            }
        }
    }

    private func host<V: View>(_ view: V, size: CGSize) throws -> NSWindow {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame.offsetBy(dx: -20000, dy: -20000),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        return window
    }

    private func sample(_ window: NSWindow) throws -> NSBitmapImageRep {
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    func testSwitchKeepsSurfaceVisibleAndResizeDoesNotReplayEntrance() async throws {
        let state = Model()
        let window = try host(Panel(state: state), size: CGSize(width: 310, height: 160))
        defer { window.orderOut(nil); window.contentView = nil; window.close() }

        func brightness(_ count: Int) async throws -> [CGFloat] {
            var values: [CGFloat] = []
            for _ in 0..<count {
                let bitmap = try sample(window)
                let c = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
                    .usingColorSpace(.deviceRGB))
                values.append(c.redComponent)
                try await Task.sleep(for: .milliseconds(16))
            }
            return values
        }

        let before = try await brightness(4)
        XCTAssertLessThan(try XCTUnwrap(before.last), 0.1)
        state.opened = true
        let first = try await brightness(24)
        XCTAssertGreaterThan(try XCTUnwrap(first.last), 0.97)
        state.mode = .calendar
        let switched = try await brightness(24)
        XCTAssertGreaterThan(try XCTUnwrap(switched.min()), 0.6)
        state.compact = true
        let resized = try await brightness(12)
        XCTAssertGreaterThan(try XCTUnwrap(resized.min()), 0.97)
        state.mode = .edgeShortcuts
        _ = try await brightness(4)
        state.mode = .brightness
        let interrupted = try await brightness(22)
        XCTAssertGreaterThan(try XCTUnwrap(interrupted.min()), 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(interrupted.last), 0.97)
    }

    /// Test input only. Capture the production view's backing store offscreen,
    /// without recording, microphone access, screenshots or a live cursor.
    func testRenderMeetingOnEdge() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MEETING_RENDER_DIR"] else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let frames = output.appendingPathComponent("frames")
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        let size = CGSize(width: 336, height: 314)
        let model = EdgeFanModel()
        let meeting = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let slots: [HoverTool] = [.dropMode, .clipboard, .notes, .calendar, .meetingRecord]
        var bindings = HotkeyConfiguration.defaults
        bindings.toolShortcuts = [.dropMode: .combo(.optionOne), .clipboard: .combo(.optionTwo)]
        func show(recording: Bool, open: Bool) {
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false)
            model.search = open ? EdgeFanSearch(savedOffset: 0) : nil
            model.layout = EdgeFanLayout(anchor: anchor, slots: slots, recording: recording,
                                         in: CGRect(x: 0, y: 0, width: size.width, height: 900),
                                         bindings: bindings.edgeBindings(), search: model.search)
            model.expanded = open
        }
        show(recording: false, open: false)
        let view = EdgeFanView(model: model, flow: flow, meeting: meeting)
            .background(LinearGradient(colors: [Color(red: 0.28, green: 0.34, blue: 0.47),
                                                 Color(red: 0.095, green: 0.14, blue: 0.22)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
        let window = try host(view, size: size)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }

        func write(_ image: NSBitmapImageRep, to url: URL) throws {
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        }
        func still(_ name: String) async throws {
            _ = try sample(window)
            try await Task.sleep(for: .milliseconds(500))
            try write(sample(window), to: output.appendingPathComponent(name + ".png"))
        }
        try await still("idle")
        show(recording: false, open: true)
        try await still("idle-open")
        show(recording: false, open: false)
        try await Task.sleep(for: .milliseconds(350))
        let samples = [0.11, 0.42, 0.27, 0.79, 0.51, 0.16, 0.37, 0.12, 0.04, 0.19, 0.88, 0.66,
                       0.22, 0.32, 0.12, 0.18, 0.35, 0.82, 0.39, 0.12, 0.09, 0.06, 0.2, 0.1]
        for level in samples.prefix(8) {
            meeting.updateMeetingRecordingState(audioLevel: level, duration: 754, paused: false)
        }
        show(recording: true, open: false)
        try await still("recording")
        show(recording: true, open: true)
        try await still("recording-open")
        meeting.updateMeetingRecordingState(audioLevel: 0, duration: 754, paused: true)
        try await still("paused-open")
        show(recording: true, open: false)
        try await still("paused")
        meeting.clearMeetingRecordingState()
        show(recording: false, open: false)
        try await Task.sleep(for: .milliseconds(450))

        let start = ContinuousClock.now
        var pictures: [NSBitmapImageRep] = []
        for tick in 0..<180 {
            try await Task.sleep(until: start.advanced(by: .seconds(Double(tick) / 30)), clock: .continuous)
            if tick == 16 { show(recording: true, open: false) }
            if tick == 66 { show(recording: true, open: true) }
            if tick == 113 { model.hovered = .tool(.meetingRecord) }
            if tick == 138 { model.hovered = nil }
            if tick == 148 { show(recording: true, open: false) }
            if tick >= 16 && tick % 2 == 0 {
                meeting.updateMeetingRecordingState(audioLevel: samples[(tick / 2) % samples.count],
                                                     duration: 754 + Double(tick - 16) / 30, paused: false)
            }
            pictures.append(try sample(window))
        }
        for (index, image) in pictures.enumerated() {
            try write(image, to: frames.appendingPathComponent(String(format: "%03d.png", index)))
        }
    }

    func testRenderFanMotion() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MOTION_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("fan")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let area = CGRect(x: 0, y: 0, width: 398, height: 434)
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        let model = EdgeFanModel()
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        var keys = HotkeyConfiguration.defaults
        keys.toolShortcuts = [.clipboard: .combo(.optionTwo), .notes: .combo(.optionThree)]
        model.layout = EdgeFanLayout(anchor: anchor, slots: [.dropMode, .clipboard, .notes, .calendar, .meetingRecord],
                                     in: area, mode: .smart, bindings: keys.edgeBindings())
        model.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, dropMode: .smart)
        let view = ZStack {
            LinearGradient(colors: [Color(white: 0.93), Color(white: 0.58)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            EdgeFanView(model: model, flow: flow, meeting: state)
        }
        let window = try host(view, size: area.size)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        _ = try sample(window)
        try await Task.sleep(for: .milliseconds(150))

        // Save images in short batches after sampling so PNG encoding does
        // not block the main thread midway through a reveal or a press.
        var index = 0
        func draw(_ count: Int) async throws {
            let start = ContinuousClock.now
            var images: [NSBitmapImageRep] = []
            for tick in 0..<count {
                try await Task.sleep(until: start.advanced(by: .seconds(Double(tick) / 60)), clock: .continuous)
                images.append(try sample(window))
            }
            for image in images {
                let url = folder.appendingPathComponent(String(format: "%03d.png", index))
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
                index += 1
            }
        }
        try await draw(8)
        model.expanded = true
        try await draw(27)
        model.hovered = .tool(.clipboard)
        try await draw(24)
        model.hovered = .tool(.notes)
        try await draw(24)
        model.hovered = .add
        try await draw(27)
        model.pressed = .add
        try await draw(10)
        model.pressed = nil
        model.hovered = nil
        model.expanded = false
        model.status.drawerOpen = true
        try await draw(30)
        XCTAssertEqual(index, 150)
    }
}
