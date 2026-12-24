import SwiftUI

struct StateErrorView: View {
    let block: StateErrorBlock
    var maxHeight: CGFloat?
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.islandAnswerHitBridge) private var answerHitBridge

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: edge ? 16 : 7, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            RendererTitle(
                title: block.title ?? "Error",
                subtitle: block.subtitle ?? block.code
            )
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
        .padding(edge ? 12 : 10)
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .topLeading)
        // The panel floats over any desktop. Keep the text on an opaque surface
        // and draw the entire rim within its measured bounds.
        .background(Color(white: 0.145), in: shape)
        .overlay(shape.strokeBorder(.red.opacity(0.45), lineWidth: 1))
    }

    private var message: some View {
        Text(verbatim: block.message)
            .font(.system(size: 12))
            .foregroundColor(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var viewport: some View {
        ScrollView(.vertical) { message }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
    }
}
