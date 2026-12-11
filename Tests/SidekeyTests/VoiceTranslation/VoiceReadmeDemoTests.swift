import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Draws the README's Voice translation demo from the real island views,
/// offscreen. Runs only with WHYTAP_VOICE_DEMO_DIR set; frames are written
/// there as `frame-NN-<ms>.png` (4x, 1040 x 585) for `img2webp`. The scene
/// is 260 x 146 points so the island reads at twice its share of the frame.
@MainActor
final class VoiceReadmeDemoTests: XCTestCase {
    typealias Activity = VoiceIslandIndicator.Activity

    enum Scene {
        case tool(on: Bool)
        case voice(Activity, levels: [Double])
        case meeting(Activity, levels: [Double])
    }

    struct Frame: View {
        let scene: Scene
        let caption: String
        let detail: String

        var body: some View {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.11),
                                        Color(red: 0.12, green: 0.13, blue: 0.19)],
                               startPoint: .top, endPoint: .bottom)
                VStack(spacing: 9) {
                    island
                    if case .tool(let on) = scene { drawer(on: on) }
                    Spacer(minLength: 0)
                    VStack(spacing: 3) {
                        Text(caption)
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(detail)
                            .font(.system(size: 6.5))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 232)
                    .padding(.bottom, 12)
                }
            }
            .frame(width: 260, height: 146.25)
            .environment(\.colorScheme, .dark)
        }

        private var island: some View {
            HStack(spacing: 0) {
                Spacer().frame(width: IslandFrameLayout.leftSideWidth)
                Spacer().frame(width: 64)
                rightSide.frame(width: IslandFrameLayout.rightSideWidth, height: 34)
            }
            .frame(height: 34)
            .padding(.horizontal, 6)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12).fill(.black))
        }

        @ViewBuilder
        private var rightSide: some View {
            switch scene {
            case .tool:
                EmptyView()
            case .voice(let activity, let levels):
                IslandVoiceTranslationSlotView(snapshot: IslandVoiceSnapshot(
                    indicator: VoiceIslandIndicator(activity: activity, targetCode: "EN"), levels: levels))
            case .meeting(let activity, let levels):
                IslandMeetingRecordingSlotView(snapshot: IslandMeetingRecordingSnapshot(
                    duration: 1_472, levels: levels, isPaused: false, voice: activity), onStop: {})
            }
        }

        private func drawer(on: Bool) -> some View {
            HStack(spacing: 6) {
                tile("Record", "record.circle")
                tile("Voice", "person.wave.2", active: on)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.88)))
        }

        private func tile(_ title: String, _ symbol: String, active: Bool = false) -> some View {
            IslandHoverPanelControl(title: title, systemImage: symbol, pdfResource: nil, label: nil,
                                    circleSize: 30, accessibilityLabel: title,
                                    activeColor: active ? IslandVoiceStyle.accent : nil, action: {})
        }
    }

    private func render(_ view: some View, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 146.25)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1_040, pixelsHigh: 585,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }

    func testRenderTheReadmeDemo() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_VOICE_DEMO_DIR"] else {
            throw XCTSkip("Set WHYTAP_VOICE_DEMO_DIR to draw the README demo.")
        }
        let folder = URL(fileURLWithPath: output)
        var index = 0
        func frame(_ scene: Scene, _ caption: String, _ detail: String, ms: Int, count: Int = 1,
                   pause: Duration = .milliseconds(90)) async throws {
            for _ in 0..<count {
                let name = String(format: "frame-%02d-%d.png", index, ms)
                try render(Frame(scene: scene, caption: caption, detail: detail), to: folder.appendingPathComponent(name))
                index += 1
                // The waves follow the clock: the next frame is a moment later.
                try await Task.sleep(for: pause)
            }
        }
        func speech(_ step: Int) -> [Double] {
            (0..<12).map { 0.15 + 0.75 * abs(sin(Double($0 + step) * 0.85)) * (0.6 + 0.4 * cos(Double(step) * 0.5)) }
        }

        try await frame(.tool(on: false), "Add Voice to the island's Hover",
                        "Pick Whytap Microphone in Zoom, Meet, Teams or Telegram once.", ms: 1_400)
        try await frame(.tool(on: true), "Click Voice during a call",
                        "It turns itself off when the call ends.", ms: 1_400)
        try await frame(.voice(.connecting, levels: []), "Voice connects when you speak",
                        "A speech detector on your Mac opens the connection.", ms: 110, count: 5)
        for step in 0..<8 {
            try await frame(.voice(.listening, levels: speech(step)), "You: «Привет! Давай обсудим план на неделю.»",
                            "The island follows your voice.", ms: 130)
        }
        try await frame(.voice(.translating, levels: []), "The call hears: “Hi! Let's discuss the plan for the week.”",
                        "Gemini 4 Live Translate with your Google key; your own voice stays quiet underneath.",
                        ms: 110, count: 12)
        try await frame(.voice(.released, levels: []), "Quiet for 30 seconds: the connection rests",
                        "You pay for the time you talk, not the whole call.", ms: 160, count: 8, pause: .milliseconds(160))
        for step in 0..<10 {
            try await frame(.meeting(step < 5 ? .listening : .translating, levels: speech(step)),
                            "With Meeting Notes, the recording's bars take Voice's colors",
                            "They flow while the call hears the translation.", ms: 120)
        }
    }
}
