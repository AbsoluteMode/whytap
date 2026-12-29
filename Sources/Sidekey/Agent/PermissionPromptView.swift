import SwiftUI

/// The Agent owns a single compact review in the answer slot. Other
/// surfaces (including Case) keep their own permission controls.
struct PermissionPromptView: View {
    let prompt: PermissionPrompt
    @ObservedObject var keys: AgentApprovalKeys
    var feedback: ApprovalFeedback.Frame? = nil
    var maxHeight: CGFloat = 380
    @Environment(\.islandAnswerHitBridge) private var bridge

    var body: some View {
        AgentReviewCard(prompt: prompt, keys: keys, feedback: feedback, maxHeight: maxHeight)
            .id(prompt.id)
            .accessibilityHidden(feedback != nil)
            .opacity(feedback?.card ?? 1)
            .allowsHitTesting(feedback == nil)
            .background {
                if feedback == nil, let bridge {
                    Color.clear.islandHoverHitRegion(bridge: bridge, surface: .agentAnswer)
                }
            }
    }
}
