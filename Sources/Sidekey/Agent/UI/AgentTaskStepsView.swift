import SwiftUI

/// The running request's plan under its title. Once every step is done it
/// folds into one line, so the answer keeps the room; an unfinished plan
/// stays open and shows where the work stopped.
// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
@MainActor
struct AgentTaskStepsView: View {
    let steps: [AgentTaskStep]
    let isCompleted: Bool

    static func foldedText(_ steps: [AgentTaskStep], isCompleted: Bool) -> String? {
        guard isCompleted, !steps.isEmpty, steps.allSatisfy({ $0.state == .done }) else { return nil }
        return "\(steps.count) of \(steps.count) steps done"
    }

    static func accessibilityLabel(_ step: AgentTaskStep, number: Int, of count: Int, isCompleted: Bool) -> String {
        let state = switch step.state {
        case .done: "done"
        case .active: "in progress"
        case .failed: "didn’t work"
        case .pending: isCompleted ? "not done" : "next"
        }
        return "Step \(number) of \(count), \(state): \(step.title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let folded = Self.foldedText(steps, isCompleted: isCompleted) {
                row(.done, text: folded).accessibilityElement(children: .combine)
            } else {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    row(step.state, text: step.title)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.accessibilityLabel(step, number: index + 1, of: steps.count,
                                                                    isCompleted: isCompleted))
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.thickMaterial))
    }

    private func row(_ state: AgentTaskStep.State, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: Self.symbol(state))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Self.color(state))
                .frame(width: 13)
                .accessibilityHidden(true)
            // The Agent's words are plain text, never links or markup.
            Text(verbatim: text)
                .font(.system(size: 12, weight: state == .active ? .semibold : .regular))
                .foregroundStyle(state == .active || state == .failed ? .primary : .secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func symbol(_ state: AgentTaskStep.State) -> String {
        switch state {
        case .pending: "circle"
        case .active: "circle.inset.filled"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    private static func color(_ state: AgentTaskStep.State) -> Color {
        switch state {
        case .pending: .secondary
        case .active: .accentColor
        case .done: .green
        case .failed: .orange
        }
    }
}
