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

    func testOnlyActiveOrbsUnfoldFromLight() {
        var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        XCTAssertFalse(status.unfoldsOrb)
        status.voice = .idle
        XCTAssertFalse(status.unfoldsOrb)
        for mode: VoiceOrbMode in [.dropVoice, .dropProcessing, .agentVoice, .agentProcessing,
                                   .agentTextInputActive, .googleVoice, .googleTextInputActive] {
            status.voice = mode
            XCTAssertTrue(status.unfoldsOrb, "\(mode)")
            XCTAssertTrue(status.showsFullRing, "\(mode)")
        }
    }

    func testOrbStrandsUnfoldFromLightBeforeTheHoverRingWouldAppear() throws {
        for horizontal in [false, true] {
            // Solid ink makes the transform and visibility measurable without a Metal device.
            func frame(_ t: CGFloat, orb: Bool) throws -> NSBitmapImageRep {
                let view = Circle().fill(Color.blue)
                    .frame(width: 48, height: 48)
                    .modifier(EdgeLightReveal(horizontal: horizontal, state: .idle,
                                              highlighted: false, pressed: false, opaque: true,
                                              progress: t, orb: orb ? t : 0, returning: false))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            }
            func pixel(_ image: NSBitmapImageRep, depth: Int, length: Int = 0) throws -> NSColor {
                try XCTUnwrap(image.colorAt(x: 48 + (horizontal ? length : depth),
                                            y: 48 + (horizontal ? depth : length))?.usingColorSpace(.sRGB))
            }
            let start = try frame(0, orb: true)
            XCTAssertGreaterThan(try pixel(start, depth: 0).redComponent, 0.85)
            XCTAssertLessThan(try pixel(start, depth: 8).alphaComponent, 0.05)
            let opening = try frame(0.25, orb: true)
            XCTAssertGreaterThan(try pixel(opening, depth: 10).blueComponent, 0.8)
            let middle = try frame(0.5, orb: true)
            XCTAssertLessThan(try pixel(middle, depth: 0).redComponent, 0.1)
            XCTAssertGreaterThan(try pixel(middle, depth: 20).blueComponent, 0.9)
            XCTAssertLessThan(try pixel(middle, depth: 34).alphaComponent, 0.05)
            XCTAssertGreaterThan(try pixel(middle, depth: 0, length: 34).alphaComponent, 0.95)
            XCTAssertGreaterThan(try pixel(frame(1, orb: true), depth: 44).blueComponent, 0.9)
            let hover = try frame(0.5, orb: false)
            XCTAssertLessThan(try pixel(hover, depth: 0).blueComponent, 0.3)
            XCTAssertGreaterThan(try pixel(hover, depth: 19).redComponent, 0.8)
        }
    }

    /// Letting the key go turns the ring into the light at the same place on
    /// the edge. During a meeting it lands in its own half.
    // WHY: .project-docs/decisions/2026-12-30-edge-light-priorities.md
    func testReleaseFoldsTheRingIntoTheAgentLight() async throws {
        let folder = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MOTION_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("release")
        }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let area = CGRect(x: 0, y: 0, width: 220, height: 126)
        for recording in [false, true] {
            let model = EdgeFanModel(), state = AppState()
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                            agentProviderBrand: { nil })
            model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: .left, fraction: 0.5), slots: [], in: area)
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false, voice: .agentVoice)
            let window = try host(EdgeFanView(model: model, flow: flow, meeting: state).background(.black), size: area.size)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            _ = try sample(window)
            try await Task.sleep(for: .milliseconds(200))
            let light = model.layout.rect(.orb, open: false)
            // The part of the strip above, or below, its middle.
            func ink(_ image: NSBitmapImageRep, along: CGFloat, across: CGFloat = 0) throws -> NSColor {
                let scale = CGFloat(image.pixelsWide) / area.width
                return try XCTUnwrap(image.colorAt(x: Int((light.midX + across) * scale),
                                                   y: Int((area.maxY - light.midY + along) * scale))?.usingColorSpace(.sRGB))
            }
            var frames = [try sample(window)]
            model.status.voice = nil
            model.status.agentWorking = true
            let start = ContinuousClock.now
            for tick in 1...36 {
                try await Task.sleep(until: start.advanced(by: .seconds(Double(tick) / 60)), clock: .continuous)
                frames.append(try sample(window))
            }
            let last = try XCTUnwrap(frames.last)
            for across: CGFloat in [6, 12, 24, 36, 48] {
                let beside = try ink(last, along: 0, across: across)
                XCTAssertLessThan(max(beside.redComponent, beside.greenComponent, beside.blueComponent), 0.05,
                                  "Nothing of the ring stays beside the light")
            }
            let top = try ink(last, along: -8), bottom = try ink(last, along: 8)
            XCTAssertGreaterThan(bottom.blueComponent, 0.75)
            XCTAssertLessThan(bottom.greenComponent, 0.7, "The resting white must not come back")
            if recording {
                XCTAssertLessThan(top.blueComponent, 0.45)
            } else {
                XCTAssertGreaterThan(top.blueComponent, 0.75)
            }
            if let folder {
                for (index, image) in frames.enumerated() {
                    let name = String(format: "%@-%02d.png", recording ? "meeting" : "plain", index)
                    try XCTUnwrap(image.representation(using: .png, properties: [:]))
                        .write(to: folder.appendingPathComponent(name))
                }
            }
        }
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

    private struct MeetingControls: View {
        @ObservedObject var model: EdgeFanModel
        let flow: IslandAgentFlowStore
        let meeting: AppState
        let control: EdgeMeetingControlState
        let area: CGRect

        var body: some View {
            let anchor = model.layout.anchor
            let frame = anchor.fanFrame(in: area, size: model.layout.size)
            let bounds = model.layout.menuBounds.offsetBy(dx: frame.minX, dy: frame.minY)
            let layout = EdgePopupLayout(anchor: anchor, expanded: model.expanded,
                                         expandedBounds: model.expanded ? bounds : nil)
            let placement = EdgeReadoutPlacement(EdgeFeedback(elapsed: model.status.recording ? control.elapsed : nil),
                                                 layout: layout, area: area)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.28, green: 0.34, blue: 0.47),
                                        Color(red: 0.095, green: 0.14, blue: 0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                EdgeFanView(model: model, flow: flow, meeting: meeting)
                    .position(x: frame.midX, y: area.height - frame.midY)
                if let rect = placement.meeting {
                    EdgeRecordingReadout(state: control, meter: meeting.meetingMeter)
                        .position(x: rect.midX, y: area.height - rect.midY)
                }
            }
        }
    }

    /// Test input only. Capture the production views' backing store offscreen,
    /// without recording, microphone access, screenshots or a live cursor.
    func testRenderMeetingOnEdge() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MEETING_RENDER_DIR"] else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let frames = output.appendingPathComponent("frames")
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        let size = CGSize(width: 440, height: 424)
        let area = CGRect(origin: .zero, size: size)
        let model = EdgeFanModel()
        let meeting = AppState()
        let control = EdgeMeetingControlState()
        control.enabled = true
        control.elapsed = "00:51"
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let slots: [HoverTool] = [.dropMode, .clipboard, .notes, .calendar, .meetingRecord]
        var bindings = HotkeyConfiguration.defaults
        bindings.toolShortcuts = [.dropMode: .combo(.optionOne), .clipboard: .combo(.optionTwo)]
        func show(recording: Bool, open: Bool, side: IslandPosition = .right) {
            let anchor = EdgeAnchor(side: side, fraction: 0.5)
            control.side = anchor.side
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false,
                                         recordingPaused: control.paused)
            model.search = open ? EdgeFanSearch(savedOffset: 0) : nil
            model.layout = EdgeFanLayout(anchor: anchor, slots: slots, recording: recording, in: area,
                                         bindings: bindings.edgeBindings(), search: model.search)
            model.expanded = open
        }
        show(recording: false, open: false)
        let view = MeetingControls(model: model, flow: flow, meeting: meeting, control: control, area: area)
        let window = try host(view, size: size)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }

        func write(_ image: NSBitmapImageRep, to url: URL) throws {
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        }
        func still(_ name: String) async throws {
            _ = try sample(window)
            try await Task.sleep(for: .milliseconds(450))
            try write(sample(window), to: output.appendingPathComponent(name + ".png"))
        }
        try await still("idle")
        show(recording: false, open: true)
        try await still("idle-open")
        let samples = [0.59, 0.34, 0.14, 0.60, 0.39, 0.23, 0.59, 0.95, 0.41, 0.26, 0.88, 0.66,
                       0.22, 0.32, 0.12, 0.18, 0.35, 0.82, 0.39, 0.12, 0.09, 0.06, 0.2, 0.1]
        for level in samples.prefix(10) {
            meeting.updateMeetingRecordingState(audioLevel: level, duration: 51, paused: false)
        }
        show(recording: true, open: false)
        try await still("recording")
        show(recording: true, open: true)
        try await still("recording-open")
        show(recording: true, open: true, side: .left)
        try await still("left-open")
        show(recording: true, open: false, side: .left)
        try await still("left")
        show(recording: true, open: false, side: .top)
        try await still("top")
        show(recording: true, open: false, side: .bottom)
        try await still("bottom")
        meeting.updateMeetingRecordingState(audioLevel: 0, duration: 51, paused: true)
        control.paused = true
        show(recording: true, open: false)
        try await still("paused")
        control.paused = false
        meeting.clearMeetingRecordingState()
        show(recording: false, open: false)
        try await Task.sleep(for: .milliseconds(450))

        let start = ContinuousClock.now
        var pictures: [NSBitmapImageRep] = []
        for tick in 0..<180 {
            try await Task.sleep(until: start.advanced(by: .seconds(Double(tick) / 30)), clock: .continuous)
            if tick == 16 { show(recording: true, open: false) }
            if tick == 44 { control.hovered = true }
            if tick == 61 { control.hovered = false }
            if tick == 67 { show(recording: true, open: true) }
            if tick == 116 { show(recording: true, open: false) }
            if tick == 134 { control.hovered = true }
            if tick == 151 { control.pressed = true }
            if tick == 157 {
                control.pressed = false
                control.hovered = false
                meeting.clearMeetingRecordingState()
                show(recording: false, open: false)
            }
            if tick >= 16 && tick < 157 {
                let elapsed = 51 + Double(tick - 16) / 30
                meeting.updateMeetingRecordingState(audioLevel: samples[tick % samples.count], duration: elapsed, paused: false)
                control.elapsed = IslandMeetingRecordingSlot.formattedElapsed(elapsed)
            }
            await Task.yield()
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

    @MainActor
    private final class MeetingScene: ObservableObject {
        let area = CGRect(x: 0, y: 0, width: 468, height: 384)
        let anchor = EdgeAnchor(side: .right, fraction: 0.48)
        let fan = EdgeFanModel()
        let control = EdgeMeetingControlState()
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        @Published var prompt: Date?
        var reconnect = false
        var choice: MeetingNudgeAction?
        var ribbon: EdgeMeetingRibbon { reconnect ? .reconnect(29) : .detected }
        var card: CGRect {
            EdgePopupLayout(anchor: anchor).place(ribbon.size, in: area, kind: .request)
        }

        func update(recording: Bool = false, paused: Bool = false, asking: Bool = false, gap: Bool = false) {
            reconnect = gap
            prompt = asking ? .now.addingTimeInterval(20) : nil
            fan.layout = EdgeFanLayout(anchor: anchor, slots: [.clipboard, .calendar, .notes, .meetingRecord],
                                       recording: recording, in: area)
            fan.status = EdgeFanStatus(permitsHover: !asking, recording: recording, dimmed: false,
                                       hasRequest: asking, recordingPaused: paused)
            control.side = anchor.side
            control.enabled = recording
            control.paused = paused
            control.elapsed = paused ? "00:02" : "00:00"
            if recording {
                state.updateMeetingRecordingState(audioLevel: 0.1, duration: paused ? 2 : 0, paused: paused)
            } else {
                state.clearMeetingRecordingState()
            }
        }
    }

    private struct MeetingSample: View {
        @ObservedObject var scene: MeetingScene
        var body: some View {
            ZStack(alignment: .topLeading) {
                MeetingControls(model: scene.fan, flow: scene.flow, meeting: scene.state,
                                control: scene.control, area: scene.area)
                if let deadline = scene.prompt {
                    EdgeMeetingPrompt(side: scene.anchor.side, deadline: deadline,
                                      ribbon: scene.ribbon, reduced: false) { action in
                        scene.choice = action
                        scene.update(recording: action == .takeNotes || action == .reconnect)
                    }
                    .position(x: scene.card.midX, y: scene.area.height - scene.card.midY)
                }
            }
        }
    }

    /// Drive the same views and button events as a detection, without the
    /// microphone, recorder, desktop or an application activation.
    func testRenderMeetingSequence() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MOTION_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = MeetingScene()
        scene.update()
        let window = try host(MeetingSample(scene: scene), size: scene.area.size)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        _ = try sample(window)
        try await Task.sleep(for: .milliseconds(260))

        func click(_ type: NSEvent.EventType, at x: CGFloat) throws {
            let point = CGPoint(x: scene.card.minX + x, y: scene.card.minY + 26)
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }

        for start in [0, 157, 303] {
            var images: [NSBitmapImageRep] = []
            let clock = ContinuousClock.now
            let end = start == 0 ? 157 : start == 157 ? 303 : 456
            for tick in start..<end {
                try await Task.sleep(until: clock.advanced(by: .seconds(Double(tick - start) / 60)), clock: .continuous)
                switch tick {
                case 16: scene.update(asking: true)
                case 107: try click(.leftMouseDown, at: 188)
                case 115: try click(.leftMouseUp, at: 188)
                case 157:
                    XCTAssertEqual(scene.choice, .takeNotes)
                    scene.fan.expanded = true
                case 183:
                    scene.control.elapsed = "00:01"
                    scene.state.updateMeetingRecordingState(audioLevel: 0.32, duration: 1, paused: false)
                case 205: scene.control.hovered = true
                case 235: scene.control.hovered = false
                case 243: scene.state.updateMeetingRecordingState(audioLevel: 0.23, duration: 2, paused: false)
                case 249: scene.fan.expanded = false
                case 270: scene.update(recording: true, paused: true)
                case 304: scene.update()
                case 320: scene.update(asking: true, gap: true)
                case 403: try click(.leftMouseDown, at: 302)
                case 411: try click(.leftMouseUp, at: 302)
                default: break
                }
                images.append(try sample(window))
            }
            for (index, image) in images.enumerated() {
                let url = folder.appendingPathComponent(String(format: "%03d.png", start + index))
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
            }
        }
        XCTAssertEqual(scene.choice, .reconnect)
    }

    func testPreparedReadoutStaysHiddenAndReducedMotionShowsOnlyTheFinalFrame() async throws {
        let panel = EdgeFeedbackPanel(protected: true)
        defer { panel.dismiss(animated: false); panel.close() }
        panel.prepareModeReadout(from: .right)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.current, EdgeFeedback())
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: try XCTUnwrap(EdgeFeedback(mode: .smart).size))

        func pixels() throws -> Data {
            try XCTUnwrap(sample(panel).representation(using: .png, properties: [:]))
        }

        panel.present(.init(mode: .smart), at: target, from: .right, reduced: true)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        let smart = try pixels()
        try await Task.sleep(for: .milliseconds(175))
        XCTAssertEqual(try pixels(), smart)
        panel.present(.init(mode: .fast), at: target, from: .right, reduced: true)
        let fast = try pixels()
        XCTAssertNotEqual(fast, smart)
        try await Task.sleep(for: .milliseconds(175))
        XCTAssertEqual(try pixels(), fast)
    }

    func testRenderModeSwitchSequence() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_MOTION_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("mode")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: try XCTUnwrap(EdgeFeedback(mode: .smart).size))
        let panel = EdgeFeedbackPanel(protected: true)
        defer { panel.dismiss(animated: false); panel.close() }
        panel.prepareModeReadout(from: .right)
        panel.present(.init(mode: .smart), at: target, from: .right, reduced: false)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        var frames: [NSBitmapImageRep] = []
        let clock = ContinuousClock.now
        for tick in 0..<146 {
            try await Task.sleep(until: clock.advanced(by: .seconds(Double(tick) / 60)), clock: .continuous)
            if tick == 44 || tick == 88 {
                panel.present(.init(mode: tick == 44 ? .fast : .smart), at: target, from: .right, reduced: false)
            } else if tick == 132 { panel.dismiss(animated: true) }
            frames.append(try sample(panel))
        }
        for (index, image) in frames.enumerated() {
            let url = folder.appendingPathComponent(String(format: "%03d.png", index))
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
