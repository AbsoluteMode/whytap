import AppKit
import SwiftUI

/// The title stays on the leading edge of the card. Only the selected row
/// carries a keyboard hint, whose width is independent of the current verb.
struct UsefulActionRow<Content: View>: View {
    let selected: Bool
    let count: Int
    let openAvailable: Bool
    let namespace: Namespace.ID
    @ViewBuilder let content: Content
    @Environment(\.islandEdgeStyle) private var edge

    var body: some View {
        HStack(spacing: edge ? 0 : 6) {
            if selected && !edge { hint }
            content
            if selected && edge {
                Rectangle().fill(.white.opacity(0.13)).frame(width: 1, height: 15)
                hint
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if edge {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.white.opacity(selected ? 0.095 : 0.045))
            }
        }
    }

    private var hint: some View {
        UsefulLinksRollingHintView(itemCount: count, openAvailable: openAvailable)
            .matchedGeometryEffect(id: "selection", in: namespace)
    }
}

/// The row supplies the Edge background. Only the actionable portion reacts
/// to the pointer. The shortcut is a description of a keyboard command.
struct UsefulActionButton: ViewModifier {
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        Group {
            if edge {
                content.buttonStyle(IslandActionButtonStyle(radius: 9, disabledOpacity: 0.42))
            } else {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                content.buttonStyle(.plain)
                    .background {
                        shape.fill(.thickMaterial)
                        if enabled && hovered { shape.fill(.white.opacity(0.08)) }
                    }
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .clipShape(shape)
                    .contentShape(shape)
            }
        }
        .onHover { inside in
            guard inside != hovered else { return }
            if inside {
                guard enabled else { return }
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
            hovered = inside
        }
    }
}
