import SwiftUI

/// A compact review in the answer slot. Only the content scrolls. A recipient,
/// a URL or Markdown supplied by a tool must never turn into a clickable link.
struct PermissionPromptView: View {
    let prompt: PermissionPrompt
    @ObservedObject var keys: AgentApprovalKeys
    var feedback: ApprovalFeedback.Frame? = nil
    var request: String?
    var maxHeight: CGFloat = 380
    @Environment(\.islandAnswerHitBridge) private var bridge

    var body: some View {
        let ticket = keys.presentation
        let choices = ApprovalChoices(
            accept: HotkeyConfiguration.agentAccept.contents, decline: HotkeyConfiguration.agentDecline.contents,
            allowTitle: prompt.verb, denyTitle: "Cancel", enabled: keys.prompt == prompt && feedback == nil,
            armed: keys.armed, request: ticket.uuidString, optionHeld: keys.optionHeld, selected: feedback?.allow
        ) { allow in keys.choose(allow, for: ticket) }
        Group {
            if prompt.isMessageDelivery || prompt.isComputerAction {
                AgentReviewCard(prompt: prompt, summary: .init(prompt, request: request), keys: keys,
                                feedback: feedback, maxHeight: maxHeight) {
                    serviceIcon
                }
            } else {
                ApprovalCard(heading: prompt.heading, title: prompt.title, subtitle: prompt.subtitle,
                             detail: prompt.detail, attachmentPath: prompt.attachmentPath, detailIsProse: prompt.detailIsProse,
                             monospaced: prompt.kind == .command || prompt.kind == .files, choices: choices) {
                    serviceIcon
                } footer: {
                    EmptyView()
                }
            }
        }
        .accessibilityHidden(feedback != nil)
        .opacity(feedback?.card ?? 1)
        .allowsHitTesting(feedback == nil)
        .background {
            if feedback == nil, let bridge {
                Color.clear.islandHoverHitRegion(bridge: bridge, surface: .agentAnswer)
            }
        }
    }

    @ViewBuilder private var serviceIcon: some View {
        if prompt.isGmail {
            GmailMark().frame(width: 16, height: 13)
        } else if prompt.tool?.service == "Google Calendar",
                  let logo = CalendarSourceLogo.image(for: .provider(.google)) {
            Image(nsImage: logo).resizable().scaledToFit().frame(width: 16, height: 16)
        } else if prompt.tool?.service == "Google Drive" {
            DriveMark().frame(width: 17, height: 15)
        } else if let asset = prompt.tool?.asset, let logo = ProviderBrandIconAsset.image(named: asset, pointSize: 16) {
            Image(nsImage: logo).resizable().renderingMode(.template).scaledToFit()
                .frame(width: 16, height: 16).foregroundStyle(.white)
        } else {
            Image(systemName: prompt.icon)
                .foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
        }
    }
}

/// The four-color Gmail M, drawn locally at the header's icon size.
private struct GmailMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 22, y: size.height / 18)
            func fill(_ color: Color, _ points: [CGPoint]) {
                var path = Path()
                path.addLines(points)
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            fill(Color(red: 0.26, green: 0.52, blue: 0.96),
                 [.init(x: 0, y: 3), .init(x: 5, y: 7), .init(x: 5, y: 18), .init(x: 0, y: 18)])
            fill(Color(red: 0.2, green: 0.66, blue: 0.33),
                 [.init(x: 17, y: 7), .init(x: 22, y: 3), .init(x: 22, y: 18), .init(x: 17, y: 18)])
            fill(Color(red: 0.92, green: 0.26, blue: 0.21),
                 [.init(x: 5, y: 2), .init(x: 11, y: 6.5), .init(x: 17, y: 2),
                  .init(x: 17, y: 8), .init(x: 11, y: 12.5), .init(x: 5, y: 8)])
            fill(Color(red: 0.79, green: 0.13, blue: 0.12),
                 [.zero, .init(x: 2.3, y: 0), .init(x: 5, y: 2), .init(x: 5, y: 8), .init(x: 0, y: 4.25)])
            fill(Color(red: 0.98, green: 0.74, blue: 0.02),
                 [.init(x: 19.7, y: 0), .init(x: 22, y: 0), .init(x: 22, y: 4.25),
                  .init(x: 17, y: 8), .init(x: 17, y: 2)])
        }
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

private struct DriveMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 18, y: size.height / 16)
            func polygon(_ points: [(Int, Int)], _ color: Color) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            polygon([(0, 11), (6, 0), (12, 0), (3, 16)], Color(red: 0.2, green: 0.66, blue: 0.33))
            polygon([(6, 0), (12, 0), (18, 11), (15, 16)], Color(red: 0.98, green: 0.74, blue: 0.02))
            polygon([(0, 11), (18, 11), (15, 16), (3, 16)], Color(red: 0.26, green: 0.52, blue: 0.96))
            polygon([(6, 0), (12, 0), (9, 5)], Color(red: 0.15, green: 0.55, blue: 0.28))
            polygon([(0, 11), (6, 11), (3, 16)], Color(red: 0.1, green: 0.45, blue: 0.91))
            polygon([(12, 11), (18, 11), (15, 16)], Color(red: 0.92, green: 0.26, blue: 0.21))
        }
    }
}
