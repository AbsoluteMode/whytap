import Metal
import SwiftUI

/// The active Drop and Agent orb. The parent owns the timeline and hit area.
/// Each presentation owns its motion so two views can never advance one another.
struct VoiceOrbThreads: View {
    let library: ShaderLibrary
    let time: TimeInterval
    let level: Float
    let palette: VoiceOrbView.PaletteFlavor
    let listening: Bool
    let inNotch: Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = VoiceOrbMotion()
    @State private var processingStart: TimeInterval?

    private static let installedLibrary: ShaderLibrary? = {
        guard let url = Bundle.main.url(forResource: "VoiceOrb", withExtension: "metallib"),
              let device = MTLCreateSystemDefaultDevice(),
              let metal = try? device.makeLibrary(URL: url),
              metal.functionNames.contains("voiceThreads") else { return nil }
        return ShaderLibrary(url: url)
    }()

    static func library(for mode: VoiceOrbMode) -> ShaderLibrary? {
        switch mode {
        case .agentVoice, .dropVoice, .agentProcessing, .dropProcessing:
            return installedLibrary
        default:
            return nil
        }
    }

    /// The meter stores decibels in 0...1 (-60...0 dBFS). Convert their
    /// difference back to amplitude, retaining the existing adaptive gate.
    /// A single first reading is not yet a useful speech peak.
    static func amplitude(raw: Float, floor: Float, peak: Float) -> Float {
        guard raw.isFinite, floor.isFinite, peak.isFinite else { return 0 }
        let gated = VoiceOrbView.voiceEnergy(raw: CGFloat(raw), floor: floor) { $0 }
        guard gated > 0 else { return 0 }
        let reference = peak > floor + 0.05 ? peak : max(floor + 0.05, 0.75)
        let baseline = powf(10, 3 * (floor - reference))
        let signal = powf(10, 3 * (min(Float(gated), reference) - reference))
        return powf(max(0, (signal - baseline) / (1 - baseline)), 0.81)
    }

    var body: some View {
        let elapsed = max(0, time - (processingStart ?? time))
        let still = VoiceOrbMotion()
        let phase = reduceMotion ? still.phase : motion.phase + Float(elapsed * 0.35)
        let energy = reduceMotion ? 0.28 : listening ? motion.energy : Float(0.32 + 0.10 * sin(elapsed * 2.6))
        let accent = listening && !reduceMotion ? motion.accent : 0
        let spin = reduceMotion ? 0 : Float(elapsed * 2.5)
        let ink: Float = palette == .pinkViolet ? 0 : palette == .adaptiveBlack ? 2 : 1
        // The notch fits the whole glow canvas. Edge sizes the inner ring directly.
        let radius = Float(VoiceOrbView.orbSize) * (inNotch ? 1.27 : 1.12) / 2
        let shader = library.voiceThreads(
            .boundingRect,
            .float4(phase, energy, accent, spin),
            .float3(radius, Float(displayScale), ink)
        )
        Rectangle()
            .fill(shader)
            .opacity(reduceMotion && listening ? 0.72 + 0.28 * Double(level) : 1)
            .transaction { $0.animation = nil }
            .onChange(of: listening, initial: true) { _, isListening in
                if isListening { motion = VoiceOrbMotion() }
                processingStart = isListening ? nil : time
            }
            .onChange(of: time, initial: true) { _, _ in
                guard listening, !reduceMotion else { return }
                motion.advance(level: level, time: ProcessInfo.processInfo.systemUptime)
            }
    }
}
