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

    func testAgentTextDriftIsSlowBoundedAndSeamless() {
        let samples = (0...720).map { VoiceOrbThreads.textDrift(at: Double($0) / 24) }
        XCTAssertEqual(samples[0], 0)
        XCTAssertEqual(samples[720], samples[0], accuracy: 0.00001)
        XCTAssertGreaterThan(samples.max()!, 0.4)
        XCTAssertLessThan(samples.min()!, -0.4)
        XCTAssertTrue(samples.allSatisfy { abs($0) <= 0.46 })
        XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { abs($0 - $1) < 0.012 })
    }

    func testOnlyAgentTextDriftsAndVoiceAndProcessingResumeAtFullRate() {
        for google in [false, true] {
            let text: VoiceOrbMode = google ? .googleTextInputActive : .agentTextInputActive
            let voice: VoiceOrbMode = google ? .googleVoice : .agentVoice
            for library: ShaderLibrary? in [.default, nil] {
                for phase: AgentPhase in [.voiceRecording, .textInputActive, .voiceRecording,
                                          .transcribing, .textInputActive, .executing] {
                    let mode = IslandState.from(phase: .idle, agentPhase: phase)
                        .orbMode(phase: .idle, agentPhase: phase, activeSourceIsGoogle: google)
                    let result = VoiceOrbView.composition(for: mode, inEdge: true, library: library)
                    let expected: TimeInterval? = phase == .textInputActive ? (google ? nil : 1.0 / 24) : 1.0 / 60
                    XCTAssertEqual(result.frameInterval(for: mode, reduceMotion: false), expected)
                    XCTAssertNil(result.frameInterval(for: mode, reduceMotion: true))
                    if phase == .textInputActive {
                        XCTAssertEqual(mode, text)
                        XCTAssertFalse(mode.isVoiceDriven)
                        XCTAssertEqual(result, .edgeText(library))
                        XCTAssertEqual(VoiceOrbView.paletteFlavor(for: mode, isDarkBackground: true),
                                       google ? .google : .pinkViolet)
                    } else {
                        XCTAssertEqual(mode, phase == .voiceRecording ? voice : .agentProcessing)
                        XCTAssertEqual(result, library.map(VoiceOrbView.Composition.threads) ?? .gradientRing)
                    }
                }
            }
        }
    }

    func testIdleAndNonEdgeRenderersAreUnchanged() {
        for (mode, edge) in [(VoiceOrbMode.idle, true), (.idle, false),
                             (.agentTextInputActive, false), (.googleTextInputActive, false)] {
            let result = VoiceOrbView.composition(for: mode, inEdge: edge, library: {
                XCTFail("Idle and non-Edge text must not load Metal")
                return nil
            }())
            XCTAssertEqual(result, mode == .idle ? .ring : .gradientRing)
            XCTAssertEqual(result.frameInterval(for: mode, reduceMotion: false), mode == .idle ? nil : 1.0 / 60)
        }
        for mode: VoiceOrbMode in [.agentVoice, .agentProcessing, .dropVoice, .dropProcessing] {
            XCTAssertEqual(VoiceOrbView.composition(for: mode, library: .default), .threads(.default))
            XCTAssertEqual(VoiceOrbView.composition(for: mode, library: nil), .activeOrb)
        }
        XCTAssertEqual(VoiceOrbView.composition(for: .googleVoice, library: .default), .activeOrb)
    }

    func testEdgeTextSnapshotsWithoutMetalHaveBothPalettesAndScales() throws {
        let frames = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/VoiceOrbFrames")
        for palette in ["agent", "google"] {
            for scale in [1, 2] {
                let suffix = scale == 1 ? "" : "@2x"
                let path = frames.appendingPathComponent("edge-text-\(palette)\(suffix).png")
                let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: path)))
                XCTAssertEqual(image.pixelsWide, 68 * scale)
                XCTAssertEqual(image.pixelsHigh, 68 * scale)
                XCTAssertEqual(image.colorAt(x: 0, y: 0)?.alphaComponent, 0)
                XCTAssertEqual(image.colorAt(x: 34 * scale, y: 34 * scale)?.alphaComponent, 1)
                var hasGreen = false
                var hasBlue = false
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.75 else { continue }
                        hasGreen = hasGreen || color.greenComponent > max(color.blueComponent, color.redComponent) + 0.1
                        hasBlue = hasBlue || color.blueComponent > color.greenComponent + 0.2
                    }
                }
                XCTAssertEqual(hasGreen, palette == "google")
                XCTAssertTrue(hasBlue)
            }
        }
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

        let shader = ShaderLibrary(url: url)
        // Compare to the selected still directly. The animated renderer's
        // initial frame can vary with the host's Reduce Motion setting.
        for palette: VoiceOrbView.PaletteFlavor in [.pinkViolet, .google] {
            let fixed = VoiceOrbThreads.textFrame(library: shader, palette: palette)
            let initial = Rectangle().fill(shader.voiceThreads(
                .boundingRect, .float4(0.21 * Float.pi, 0.32, 0, 0),
                .float3(14, 2, palette == .google ? 3 : 0)
            ))
            func pixels(_ view: some View) throws -> Data {
                let renderer = ImageRenderer(content: view.frame(width: 57, height: 57)
                    .environment(\.displayScale, 2))
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            }
            XCTAssertEqual(try pixels(fixed), try pixels(initial))
            if palette == .pinkViolet {
                let drift = VoiceOrbThreads.textDrift(at: 2)
                let moved = VoiceOrbThreads.textFrame(library: shader, palette: palette, drift: drift)
                XCTAssertNotEqual(try pixels(moved), try pixels(fixed))
            }
        }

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
