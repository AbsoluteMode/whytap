import Metal
import SwiftUI

/// The active voice and processing orb. The parent owns the timeline and hit area.
/// Each presentation owns its motion so two views can never advance one another.
struct VoiceOrbThreads: View {
    let library: ShaderLibrary
    let time: TimeInterval
    let level: Float
    let palette: VoiceOrbView.PaletteFlavor
    let listening: Bool
    let inNotch: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = VoiceOrbMotion()
    @State private var processingStart: TimeInterval?

    static let installedLibrary: ShaderLibrary? = {
        guard let url = Bundle.main.url(forResource: "VoiceOrb", withExtension: "metallib"),
              let device = MTLCreateSystemDefaultDevice(),
              let metal = try? device.makeLibrary(URL: url),
              metal.functionNames.contains("voiceThreads") else { return nil }
        return ShaderLibrary(url: url)
    }()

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
        Frame(library: library, palette: palette, inNotch: inNotch,
              phase: phase, energy: energy, accent: accent, spin: spin)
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

    /// Only the folds travel. Vary their speed gently without stopping at a
    /// turning point. The shader repeats every 2π, so wrap before converting to Float.
    static func textDrift(at time: TimeInterval) -> Double {
        let cycle = time.truncatingRemainder(dividingBy: 30) * 2 * .pi / 30
        return cycle + 0.10 * sin(2 * cycle)
    }

    static func textFrame(library: ShaderLibrary, palette: VoiceOrbView.PaletteFlavor,
                          drift: Double = 0) -> some View {
        Frame(library: library, palette: palette, inNotch: false,
              phase: VoiceOrbMotion().phase + Float(drift), energy: 0.32, accent: 0, spin: 0)
    }

    /// Transparent exports of textFrame at the final Edge scale, before
    /// the halo mask and button background. Loaded only on the non-Metal path.
    struct TextSnapshot: View {
        let palette: VoiceOrbView.PaletteFlavor
        @Environment(\.displayScale) private var scale

        private static let images: [String: NSImage] = {
            var result: [String: NSImage] = [:]
            for name in ["edge-text-agent", "edge-text-google"] {
                for key in [name, name + "@2x"] {
                    if let url = Bundle.main.url(forResource: key, withExtension: "png", subdirectory: "VoiceOrbFrames") {
                        result[key] = NSImage(contentsOf: url)
                    }
                }
            }
            return result
        }()

        var body: some View {
            let name = palette == .google ? "edge-text-google" : "edge-text-agent"
            let key = scale > 1 ? name + "@2x" : name
            if let image = Self.images[key] ?? Self.images[name] ?? Self.images[name + "@2x"] {
                Image(nsImage: image).resizable().interpolation(.none)
                    .frame(width: 2 * VoiceOrbView.orbSize, height: 2 * VoiceOrbView.orbSize)
            }
        }
    }

    private struct Frame: View {
        let library: ShaderLibrary
        let palette: VoiceOrbView.PaletteFlavor
        let inNotch: Bool
        let phase, energy, accent, spin: Float
        @Environment(\.displayScale) private var displayScale

        var body: some View {
            let ink: Float = switch palette {
            case .pinkViolet: 0
            case .adaptiveWhite: 1
            case .adaptiveBlack: 2
            case .google: 3
            }
            // The notch fits the whole glow canvas. Edge sizes the inner ring directly.
            let radius = Float(VoiceOrbView.orbSize) * (inNotch ? 1.27 : 1.12) / 2
            let shader = library.voiceThreads(
                .boundingRect,
                .float4(phase, energy, accent, spin),
                .float3(radius, Float(displayScale), ink)
            )
            Rectangle().fill(shader)
        }
    }
}
