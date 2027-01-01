import SwiftUI

/// The miniature Mac mirrors the *current* Edge placement. The controller
/// also lights the real Edge while the window is key. The field is an
/// ordinary To Do entry, not a task silently inserted by the example.
struct OnboardingToolsStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject var placement: EdgeFanPreferences
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var editing: Bool
    @State private var hover = false

    private var valid: Bool {
        !model.taskDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let hint = OnboardingFinishStage.guidance(for: placement.position)
            .replacingOccurrences(of: "\n", with: " ")
        OnboardingTourPage(model: model, title: "Your tools live in Edge.", detail: hint, finish: true,
                           usesReturn: !editing && !valid) {
            VStack(spacing: 8) {
                OnboardingEdgeDisplay(anchor: placement.edge,
                    still: reduceMotion || OnboardingFinaleMotion.settlesAtOnce)
                    .scaleEffect(0.88)
                    .frame(height: 132)
                HStack(spacing: 10) {
                    if let saved = model.savedTask {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(OnboardingWireframeInk.greenColor)
                            .accessibilityLabel(model.wasNewTask ? "Added to To Do" : "Already in To Do")
                        Text(saved)
                            .lineLimit(1)
                            .help(saved)
                            .accessibilityLabel((model.wasNewTask ? "Added to To Do. " : "Already in To Do. ") + saved)
                        Spacer(minLength: 4)
                        Text(model.wasNewTask ? "Added to To Do" : "Already in To Do")
                            .font(OnboardingTheme.sans(12.5, weight: .medium))
                            .foregroundStyle(OnboardingTheme.ink2)
                            .fixedSize()
                            .padding(.trailing, 10)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "checklist").foregroundStyle(OnboardingWireframeInk.roseColor)
                        TextField("Add a task to To Do", text: $model.taskDraft,
                                  prompt: Text("Add a task to To Do").foregroundColor(OnboardingTheme.muted))
                            .textFieldStyle(.plain)
                            .focused($editing)
                            .accessibilityIdentifier("onboarding.todo")
                            .onSubmit(save)
                        Button("Add", action: save)
                            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .capsule))
                            .font(OnboardingTheme.sans(13, weight: .semibold))
                            .disabled(!valid)
                    }
                }
                .font(OnboardingTheme.sans(14.5))
                .foregroundStyle(OnboardingTheme.ink)
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .frame(height: 48)
                .background(hover && model.savedTask == nil ? OnboardingTheme.surface2 : OnboardingTheme.surface,
                            in: Capsule(style: .circular))
                .overlay(Capsule(style: .circular).strokeBorder(editing ? OnboardingWireframeInk.roseColor
                                                                      : OnboardingTheme.borderStrong, lineWidth: 1.25))
                .contentShape(Capsule(style: .circular))
                .onHover { hover = $0 }
                .onTapGesture { if model.savedTask == nil { editing = true } }
                if let error = model.taskError {
                    Text(error).font(OnboardingTheme.sans(12)).foregroundStyle(OnboardingTheme.orange)
                }
            }
            .padding(.horizontal, 6)
        } secondary: {
            OnboardingWireLink(title: "Overview", arrow: "arrow.up.right") {
                openURL(OnboardingFinishStage.site)
            }
            .help("whytap.ai")
            .accessibilityHint("Open whytap.ai in your browser")
        }
    }

    private func save() {
        guard valid else { return }
        model.saveTask(model.taskDraft)
        if model.savedTask != nil {
            editing = false
            model.taskDraft = ""
        }
    }
}
