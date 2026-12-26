import Metal
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class VoiceOrbThreadsTests: XCTestCase {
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

    func testEdgeNeverUsesTheLegacyOrb() {
        let phases: [(AppPhase, AgentPhase, Bool, VoiceOrbMode)] = [
            (.recording, .idle, false, .dropVoice),
            (.transcribing, .idle, false, .dropProcessing),
            (.verifying, .idle, false, .dropProcessing),
            (.inserting, .idle, false, .dropProcessing),
            (.finishing, .idle, false, .dropProcessing),
            (.idle, .voiceRecording, false, .agentVoice),
            (.idle, .transcribing, false, .agentProcessing),
            (.idle, .executing, false, .agentProcessing),
            (.idle, .voiceRecording, true, .googleVoice),
            (.idle, .transcribing, true, .agentProcessing)
        ]
        for (phase, agent, google, expected) in phases {
            let mode = IslandState.from(phase: phase, agentPhase: agent)
                .orbMode(phase: phase, agentPhase: agent, activeSourceIsGoogle: google)
            XCTAssertEqual(mode, expected)
            XCTAssertEqual(VoiceOrbView.composition(for: mode, inEdge: true, library: .default), .threads(.default))
            XCTAssertEqual(VoiceOrbView.composition(for: mode, inEdge: true, library: nil), .gradientRing)
        }
    }

    func testIdleTextAndNonEdgeRenderersAreUnchanged() {
        for edge in [true, false] {
            for mode: VoiceOrbMode in [.idle, .agentTextInputActive, .googleTextInputActive] {
                let result = VoiceOrbView.composition(for: mode, inEdge: edge, library: {
                    XCTFail("Idle and text must not load Metal")
                    return nil
                }())
                XCTAssertEqual(result, mode == .idle ? .ring : .gradientRing)
            }
        }
        for mode: VoiceOrbMode in [.agentVoice, .agentProcessing, .dropVoice, .dropProcessing] {
            XCTAssertEqual(VoiceOrbView.composition(for: mode, library: .default), .threads(.default))
            XCTAssertEqual(VoiceOrbView.composition(for: mode, library: nil), .activeOrb)
        }
        XCTAssertEqual(VoiceOrbView.composition(for: .googleVoice, library: .default), .activeOrb)
    }

    func testPackagedShaderDrawsAllPalettesWithClearCorners() throws {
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

        for palette: VoiceOrbView.PaletteFlavor in [.pinkViolet, .adaptiveWhite, .adaptiveBlack, .google] {
            let view = VoiceOrbThreads(
                library: ShaderLibrary(url: url), time: 0, level: 0.5,
                palette: palette, listening: false, inNotch: palette != .google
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
            var blue = 0
            var red = 0
            var green = 0
            var lit = 0
            for y in 0..<68 {
                for x in 0..<68 {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    if x == 0 || y == 0 || x == 67 || y == 67 {
                        XCTAssertLessThan(color.alphaComponent, 0.01)
                    }
                    guard color.alphaComponent > 0.75 else { continue }
                    if abs(color.redComponent - center.redComponent) > 0.4 { lit += 1 }
                    if color.blueComponent - color.greenComponent > 0.2 { blue += 1 }
                    if color.redComponent - color.greenComponent > 0.2 { red += 1 }
                    if color.greenComponent - max(color.redComponent, color.blueComponent) > 0.1 { green += 1 }
                }
            }
            XCTAssertGreaterThan(lit, 60)
            switch palette {
            case .google:
                XCTAssertGreaterThan(blue, 5)
                XCTAssertGreaterThan(red, 5)
                XCTAssertGreaterThan(green, 5)
            case .pinkViolet: XCTAssertGreaterThan(blue, 40)
            case .adaptiveWhite, .adaptiveBlack: XCTAssertEqual(blue, 0)
            }
        }
    }
}
