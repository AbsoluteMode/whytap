import SwiftUI

/// A fixed Continue position lets the reader move at their own pace.
/// Optional setup stays inside the tour.
struct OnboardingTourPage<Demo: View, Secondary: View>: View {
    @ObservedObject var model: OnboardingJourneyModel
    let title: String
    var detail: String?
    var finish = false
    var busy = false
    var usesReturn = true
    @ViewBuilder var demo: Demo
    @ViewBuilder var secondary: Secondary

    var body: some View {
        VStack(spacing: 0) {
            OnboardingWireTitle(title: title, lede: detail)
            demo.frame(maxWidth: .infinity, maxHeight: .infinity)
            OnboardingNavigationButton(title: finish ? "Finish" : "Continue",
                                       symbol: finish ? "checkmark" : "arrow.right",
                                       isDefault: usesReturn && !busy, action: finish ? model.finish : model.next)
                .disabled(busy)
                .accessibilityIdentifier(finish ? "onboarding.finish" : "onboarding.continue")
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) { secondary }
        }
        .padding(.horizontal, 38)
        .padding(.bottom, 32)
    }
}

/// Explain the two features without asking the reader to simulate a call.
// WHY: docs/decisions/2026-12-29-first-task-onboarding.md
struct OnboardingConversationStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    // Either settings object can change independently of the current step.
    @ObservedObject var models: APIAndModelsViewModel
    @ObservedObject var agent: AgentModelSettings
    let step: OnboardingStep

    private var meeting: Bool { step == .meetingSample }

    var body: some View {
        let setup = model.conversationSetup(for: step)
        OnboardingTourPage(model: model, title: meeting ? "Meeting Notes" : "Whytap Agent") {
            VStack(spacing: 14) {
                OnboardingConversationArt(meeting: meeting)
                VStack(spacing: 7) {
                    if meeting {
                        Text("Whytap detects your call. Choose **Take notes** to record.\nRecording stops automatically when you leave.\nYou get a summary with decisions and next steps.")
                    } else {
                        Text("Your LLM can use connected tools for quick tasks.\nWith access to **Jira** and **Git**, it can answer questions\nabout your project during a call.")
                        Text("“Did we merge the fix for APP-142?”")
                            .foregroundStyle(OnboardingTheme.ink)
                            .font(OnboardingTheme.sans(16, weight: .semibold))
                    }
                }
                .frame(width: 412)
                .font(OnboardingTheme.sans(15))
                .foregroundStyle(OnboardingTheme.ink2)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 88)
                if setup == .connectLLM {
                    Button(action: setUp) {
                        HStack(spacing: 5) {
                            Text(meeting ? "Connect an LLM for summaries" : "Connect an LLM to use the agent")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        .font(OnboardingTheme.sans(13, weight: .medium))
                    }
                    .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
                    .accessibilityIdentifier("onboarding.connectModel")
                }
            }
        } secondary: {
            if setup == .setUp {
                OnboardingWireLink(title: "Set up", arrow: "chevron.right", action: setUp)
                    .accessibilityLabel(meeting ? "Set up Meeting Notes" : "Set up the agent")
            }
        }
    }

    private func setUp() {
        model.beginSetup(meeting ? .notes : .call)
    }
}

/// A small line illustration, with no live microphone or connector data.
private struct OnboardingConversationArt: View {
    let meeting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    private var still: Bool { reduceMotion || OnboardingFinaleMotion.settlesAtOnce }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: still)) { timeline in
            let time = still ? 0 : timeline.date.timeIntervalSince(start)
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                if meeting {
                    notes(in: &context, time: time)
                } else {
                    agent(in: &context, time: time)
                }
            }
        }
        .frame(width: 284, height: 94)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func notes(in context: inout GraphicsContext, time: Double) {
        let rose = OnboardingWireframeInk.roseColor
        for side in [-1.0, 1.0] {
            for i in 0...20 {
                let x = 40 + Double(i) * 4.4
                let strength = sin(Double(i) * .pi / 20)
                let signal = sin(Double(i) * 0.94 + time * 2.1 + side)
                let height = 1.5 + strength * (4 + 17 * signal * signal)
                let bar = CGRect(x: x * side - 1.1, y: -height, width: 2.2, height: 2 * height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.1),
                             with: .color(rose.opacity(0.18 + strength * 0.67)))
            }
        }
        var page = Path()
        page.move(to: CGPoint(x: 9, y: -33))
        page.addLine(to: CGPoint(x: -19, y: -33))
        page.addQuadCurve(to: CGPoint(x: -26, y: -26), control: CGPoint(x: -26, y: -33))
        page.addLine(to: CGPoint(x: -26, y: 26))
        page.addQuadCurve(to: CGPoint(x: -19, y: 33), control: CGPoint(x: -26, y: 33))
        page.addLine(to: CGPoint(x: 19, y: 33))
        page.addQuadCurve(to: CGPoint(x: 26, y: 26), control: CGPoint(x: 26, y: 33))
        page.addLine(to: CGPoint(x: 26, y: -16))
        page.closeSubpath()
        context.fill(page, with: .linearGradient(Gradient(colors: [.white.opacity(0.14), rose.opacity(0.05)]),
                                                  startPoint: .init(x: -22, y: -33), endPoint: .init(x: 22, y: 33)))
        page.move(to: CGPoint(x: 9, y: -33))
        page.addLine(to: CGPoint(x: 9, y: -21))
        page.addQuadCurve(to: CGPoint(x: 14, y: -16), control: CGPoint(x: 9, y: -16))
        page.addLine(to: CGPoint(x: 26, y: -16))
        context.stroke(page, with: .color(.white.opacity(0.78)), style: .init(lineWidth: 1.4, lineJoin: .round))
        for (index, width) in [13.0, 30, 30, 20].enumerated() {
            let rect = CGRect(x: -15, y: -17 + Double(index) * 11, width: width, height: 2.4)
            context.fill(Path(roundedRect: rect, cornerRadius: 1.2),
                         with: .color(index == 0 ? rose : .white.opacity(0.7)))
        }
    }

    private func agent(in context: inout GraphicsContext, time: Double) {
        let rose = OnboardingWireframeInk.roseColor
        let light = Color(red: 0.68, green: 0.65, blue: 1)
        let colors = Gradient(colors: [light, rose, .white])
        for i in 0..<22 {
            let tilt = Double(i) * .pi / 22
            var thread = context
            thread.rotate(by: .radians(tilt + time * 0.18))
            let radius = 23 + 6 * cos(tilt * 4 + time * 0.85)
            let ring = Path(ellipseIn: CGRect(x: -37, y: -radius, width: 74, height: radius * 2))
            thread.opacity = 0.66
            thread.stroke(ring, with: .linearGradient(colors, startPoint: .init(x: -37, y: -10),
                                                       endPoint: .init(x: 37, y: 16)), lineWidth: 0.85)
        }
        for side in [-1.0, 1.0] {
            let tint = side < 0 ? light : rose
            let line = CGRect(x: side < 0 ? -87 : 48, y: -0.5, width: 39, height: 1)
            context.fill(Path(line), with: .color(tint.opacity(0.45)))
            let position = 67.5 + 17 * sin(time * 1.2 + side)
            let dot = CGRect(x: position * side - 2, y: -2, width: 4, height: 4)
            context.fill(Path(ellipseIn: dot), with: .color(tint))
            let symbol = Text(Image(systemName: side < 0 ? "checklist" : "chevron.left.forwardslash.chevron.right"))
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(tint)
            context.draw(context.resolve(symbol), at: CGPoint(x: side * 108, y: 0))
        }
    }
}
