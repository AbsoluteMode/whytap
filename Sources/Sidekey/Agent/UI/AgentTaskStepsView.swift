import SwiftUI

/// Keep the Agent's actual step titles visible when work completes.
// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
@MainActor
struct AgentTaskStepsView: View {
    let steps: [AgentTaskStep]
    let isCompleted: Bool

    var maximumHeight: CGFloat = 220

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
        ViewThatFits(in: .vertical) {
            rows
            ScrollViewReader { proxy in
                ScrollView { rows }
                    .frame(height: maximumHeight)
                    .onChange(of: steps.firstIndex { $0.state == .active }, initial: true) { _, index in
                        if let index { proxy.scrollTo(index, anchor: .center) }
                    }
            }
        }
        .frame(maxHeight: maximumHeight, alignment: .top)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                row(step.state, text: step.title)
                    .id(index)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.accessibilityLabel(step, number: index + 1, of: steps.count,
                                                                isCompleted: isCompleted))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .font(.system(size: 12))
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
