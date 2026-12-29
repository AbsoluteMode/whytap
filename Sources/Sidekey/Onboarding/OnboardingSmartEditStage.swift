import SwiftUI

/// A local example that also works before a language model is connected.
@MainActor
struct OnboardingSmartEditStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replaying = false

    private let rose = OnboardingWireframeInk.roseColor

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 348
            VStack(spacing: 0) {
                OnboardingWireTitle(title: "Smart & Edit.",
                                    lede: "To edit by voice, repeat Drop in the same field within 10 seconds.")
                examples(rowHeight: compact ? 78 : 88)
                    .padding(.top, compact ? 10 : 20)
                actions
                    .padding(.top, compact ? 8 : 11)
                Text(model.smartModelReady ? "Model connected." : "Optional. Fast works without a language model.")
                    .font(OnboardingTheme.sans(12))
                    .foregroundColor(OnboardingTheme.muted)
                    .padding(.top, compact ? 5 : 10)
            }
            .frame(maxWidth: .infinity)
        }
        .task(id: replaying) {
            guard replaying else { return }
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 150 : 880))
                replaying = false
            } catch { return }
        }
    }

    private func examples(rowHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let filler = Text("Um,").strikethrough(true, color: rose)
        let day = replaying ? Text("Wednesday").strikethrough() : Text("Friday").underline()
        return VStack(spacing: 0) {
            sample(symbol: "sparkles", title: "Smart · Clean up speech",
                   input: Text("\(filler) let’s meet on Wednesday at three"),
                   output: Text("Let’s meet on Wednesday at three."))
                .frame(height: rowHeight)
            Color.white.opacity(0.09).frame(height: 1)
            sample(symbol: "pencil", title: "Edit · Revise by voice",
                   input: Text("“Move it to Friday.”"),
                   output: Text("Let’s meet on \(day.foregroundColor(rose)) at three."))
                .frame(height: rowHeight)
                .overlay(alignment: .topTrailing) {
                    replay.padding(.top, 5).padding(.trailing, 11)
                }
        }
        .frame(width: 376)
        .background(shape.fill(OnboardingTheme.surface2))
        .overlay(shape.strokeBorder(Color.white.opacity(0.12)))
    }

    private func sample(symbol: String, title: String, input: Text, output: Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundColor(rose)
                    .accessibilityHidden(true)
                Text(title)
                    .font(OnboardingTheme.sans(11.5, weight: .medium))
                    .foregroundColor(OnboardingTheme.ink2)
            }
            input
                .font(OnboardingTheme.sans(13))
                .foregroundColor(OnboardingTheme.ink2.opacity(0.84))
            output
                .font(OnboardingTheme.sans(15))
                .foregroundColor(OnboardingTheme.ink)
                .contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: replaying)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .accessibilityElement(children: .combine)
    }

    private var replay: some View {
        Button { replaying = true } label: {
            HStack(spacing: 6) {
                Image(systemName: replaying ? "waveform" : "arrow.counterclockwise")
                Text(replaying ? "Editing…" : "Replay")
            }
            .font(OnboardingTheme.sans(11.5))
            .foregroundColor(OnboardingTheme.ink2)
        }
        .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
        .background(Capsule().fill(Color.white.opacity(0.05)))
        .accessibilityLabel(replaying ? "Editing example" : "Replay voice edit")
        .disabled(replaying)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if model.smartModelReady {
                OnboardingWirePill("Continue", isDefault: true, action: model.next)
            } else {
                OnboardingWirePill("Add a model", isDefault: true, action: model.addLanguageModel)
                Button("Not now", action: model.skip)
                    .font(OnboardingTheme.sans(12.5, weight: .medium))
                    .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
            }
        }
    }
}
