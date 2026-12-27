import Metal
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class VoiceOrbThreadsTests: XCTestCase {
    func testLiveVoiceAndWorkHaveIndependentMotion() {
        let quiet = LiveAgentOrb(raw: 0, working: false)
        XCTAssertEqual(quiet.amplitude, 0)
        XCTAssertEqual(quiet.energy(voice: 0, elapsed: 1), 0)
        let work = LiveAgentOrb(raw: 0, working: true)
        let pulse = work.energy(voice: 0, elapsed: 0)
        XCTAssertGreaterThan(pulse, 0)
        XCTAssertGreaterThan(work.energy(voice: 0, elapsed: 0.45), pulse)
        let review = LiveAgentOrb(raw: 0, working: true, reviewing: true)
        XCTAssertGreaterThan(review.energy(voice: 0, elapsed: 0), pulse)
        XCTAssertGreaterThan(review.energy(voice: 0.45, elapsed: 0), review.energy(voice: 0, elapsed: 0))
        XCTAssertEqual(review.energy(voice: 1, elapsed: 0.3), 1)
        let soft = LiveAgentOrb(raw: AudioMeter.normalize(dB: -38), working: true)
        let strong = LiveAgentOrb(raw: AudioMeter.normalize(dB: -20), working: true)
        XCTAssertGreaterThan(soft.amplitude, 0.15)
        XCTAssertGreaterThan(strong.amplitude, soft.amplitude)
        XCTAssertGreaterThan(soft.energy(voice: soft.amplitude, elapsed: 0), pulse)
        XCTAssertEqual(strong.energy(voice: 1, elapsed: 0.5), 1)
        XCTAssertEqual(soft.amplitude, LiveAgentOrb(raw: AudioMeter.normalize(dB: -38), working: false).amplitude)
    }

    func testMeterRestoresRelativeAmplitudeAndRejectsRoomTone() {
        let amplitude = VoiceOrbThreads.amplitude(raw:floor:peak:)
        XCTAssertEqual(amplitude(0.06, 0.06, 0.8), 0)
        XCTAssertEqual(amplitude(.nan, 0, 0.8), 0)
        XCTAssertEqual(amplitude(0.79, 0.79, 0.79), 0)
        XCTAssertEqual(amplitude(0.93, 0.1, 0.8), 1)
        let soft = amplitude(AudioMeter.normalize(dB: -22), 0, 0.8)
        let loud = amplitude(AudioMeter.normalize(dB: -12), 0, 0.8)
        XCTAssertEqual(soft, 0.39, accuracy: 0.02)
        XCTAssertEqual(loud, 1, accuracy: 0.001)
        XCTAssertGreaterThan(amplitude(0.6, 0, 0), 0)
    }

    func testTextIdleAndGoogleKeepTheirRenderers() {
        for mode: VoiceOrbMode in [.idle, .agentTextInputActive, .googleTextInputActive, .googleVoice] {
            XCTAssertNil(VoiceOrbThreads.library(for: mode))
        }
    }

    func testPackagedShaderDrawsBothPalettesWithClearCorners() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/bin/bash")
        build.arguments = [root.appendingPathComponent("scripts/build-orb-shader.sh").path, folder.path]
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0)
        let url = folder.appendingPathComponent("VoiceOrb.metallib")
        if !FileManager.default.fileExists(atPath: url.path) { throw XCTSkip("No Metal compiler") }
        let library = try device.makeLibrary(URL: url)
        XCTAssertTrue(library.functionNames.contains("voiceThreads"))

        for palette: VoiceOrbView.PaletteFlavor in [.pinkViolet, .adaptiveWhite, .adaptiveBlack] {
            let view = VoiceOrbThreads(
                library: ShaderLibrary(url: url), time: 0, level: 0.5,
                palette: palette, listening: false, inNotch: true
            )
            .frame(width: 57, height: 57)
            .scaleEffect(34.0 / 57.0)
            .frame(width: 34, height: 34)
            .environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let center = try XCTUnwrap(bitmap.colorAt(x: 34, y: 34)?.usingColorSpace(.sRGB))
            XCTAssertEqual(center.redComponent, palette == .adaptiveBlack ? 1 : 0, accuracy: 0.02)
            XCTAssertGreaterThan(center.alphaComponent, 0.99)
            var colored = 0
            var lit = 0
            for y in 0..<68 {
                for x in 0..<68 {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    if x == 0 || y == 0 || x == 67 || y == 67 {
                        XCTAssertLessThan(color.alphaComponent, 0.01)
                    }
                    guard color.alphaComponent > 0.75 else { continue }
                    if abs(color.redComponent - center.redComponent) > 0.4 { lit += 1 }
                    if color.blueComponent - color.greenComponent > 0.2 { colored += 1 }
                }
            }
            XCTAssertGreaterThan(lit, 60)
            if palette == .pinkViolet { XCTAssertGreaterThan(colored, 40) }
            else { XCTAssertEqual(colored, 0) }
        }
    }
}
