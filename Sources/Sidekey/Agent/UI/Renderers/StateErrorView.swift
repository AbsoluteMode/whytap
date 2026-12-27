import SwiftUI

struct StateErrorView: View {
    let block: StateErrorBlock
    var maxHeight: CGFloat?
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.islandAnswerHitBridge) private var answerHitBridge

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: edge ? 18 : 14, style: .continuous)
        let amber = Color(red: 1, green: 0.75, blue: 0.40)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(amber)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: block.title ?? "Error")
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    if let note = block.subtitle ?? block.code, !note.isEmpty, note != "native_agent" {
                        Text(verbatim: note).font(.system(size: 11)).foregroundStyle(Color(white: 0.75))
                    }
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .vertical) {
                message
                if let answerHitBridge {
                    viewport.islandHoverHitRegion(bridge: answerHitBridge, surface: .agentAnswer)
                } else {
                    viewport
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .topLeading)
        // The panel floats over any desktop. Keep the text on an opaque surface
        // and draw the entire rim within its measured bounds.
        .background {
            shape.fill(Color(red: 0.081, green: 0.086, blue: 0.11))
            shape.fill(LinearGradient(colors: [amber.opacity(0.075), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(shape.strokeBorder(.white.opacity(0.19), lineWidth: 1))
    }

    private var message: some View {
        Text(verbatim: block.message)
            .font(.system(size: 13))
            .lineSpacing(2)
            .foregroundStyle(Color(white: 0.92))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var viewport: some View {
        ScrollView(.vertical) { message }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
    }
}
