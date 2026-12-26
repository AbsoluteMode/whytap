import AppKit
import SwiftUI

/// The failed Drop face hugs its message and two independent actions. The
/// host's transparent window reservation never determines the black surface.
// WHY: docs/DESIGN.md — Failed dictation: Close and content width.
struct IslandDeliveryFailureView: View {
    let message: String
    let height: CGFloat
    var hitBridge: IslandHoverHitBridge? = nil
    let onRetry: () -> Void
    let onDismiss: () -> Void

    static let horizontalPadding: CGFloat = 12
    static let spacing: CGFloat = 8
    static let controlHeight: CGFloat = 22
    static let closeWidth: CGFloat = 22
    static let retryIconWidth: CGFloat = 12
    static let retryLabel = "Retry"
    static var retryWidth: CGFloat {
        ceil((retryLabel as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ]).width) + retryIconWidth + 4 + 16
    }

    /// Shared by the rendered face, black surface and host hit zone. Long
    /// errors truncate the message; both controls keep their full footprint.
    static func faceWidth(message: String) -> CGFloat {
        let textWidth = ceil((message as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]).width)
        return min(IslandFrameLayout.agentWingDeliveryFailedWidth,
                   textWidth + horizontalPadding * 2 + spacing * 2 + retryWidth + closeWidth)
    }

    var body: some View {
        Group {
            if let hitBridge {
                content.islandHoverHitRegion(bridge: hitBridge, surface: .deliveryFailure)
            } else { content }
        }
    }

    private struct MessageInset: ViewModifier {
        @Environment(\.islandEdgeStyle) private var edge

        @ViewBuilder func body(content: Content) -> some View {
            if edge {
                // Edge has no leading orb slot to absorb overflow at the cap.
                let limit = IslandFrameLayout.agentWingDeliveryFailedWidth - 2 * horizontalPadding
                    - 2 * spacing - retryWidth - closeWidth
                content.frame(maxWidth: limit).frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                content
            }
        }
    }

    private var content: some View {
        HStack(spacing: Self.spacing) {
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .allowsTightening(true)
                .minimumScaleFactor(0.9)
                .truncationMode(.tail)
                .help(message)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(MessageInset())
            DeliveryFailureAction(label: "Retry delivery", symbol: "arrow.clockwise",
                width: Self.retryWidth, hitBridge: hitBridge, hitAction: .retry, action: onRetry)
            DeliveryFailureAction(label: "Dismiss failed dictation", symbol: "xmark",
                width: Self.closeWidth, hitBridge: hitBridge, hitAction: .dismiss, action: onDismiss)
        }
        // The orb already reserves a full left slot. Use that space for
        // capped messages before scaling the type, leaving both actions fixed.
        .padding(.leading, Self.faceWidth(message: message) < IslandFrameLayout.agentWingDeliveryFailedWidth
                  ? Self.horizontalPadding : 0)
        .padding(.trailing, Self.horizontalPadding)
        .frame(width: Self.faceWidth(message: message), height: height)
        .accessibilityElement(children: .contain)
    }
}

private struct DeliveryFailureAction: View {
    let label: String
    let symbol: String
    let width: CGFloat
    let hitBridge: IslandHoverHitBridge?
    let hitAction: IslandHoverHitTargetID.DeliveryFailureAction
    let action: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Group {
            if let hitBridge, enabled {
                button.islandHoverHitTarget(bridge: hitBridge, id: .init(deliveryFailure: hitAction),
                    context: hitBridge.context, action: action)
            } else { button }
        }
    }

    @ViewBuilder private var button: some View {
        if edge && hitAction == .dismiss {
            EdgeCloseButton(width: width, height: IslandDeliveryFailureView.controlHeight,
                            showsEscape: false, label: label, action: action)
                .help(label)
        } else {
            actionButton
        }
    }

    private var actionButton: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: IslandDeliveryFailureView.retryIconWidth)
                if hitAction == .retry {
                    Text(IslandDeliveryFailureView.retryLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize()
                }
            }
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: width, height: IslandDeliveryFailureView.controlHeight)
        }
        .buttonStyle(DeliveryFailureActionStyle(focused: focused))
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct DeliveryFailureActionStyle: ButtonStyle {
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || nativePressed
        let fill = hovered ? (focused ? 0.32 : 0.26) : focused ? 0.29 : 0.16
        let opacity = enabled ? (pressed ? 0.36 : fill) : 0.05
        return configuration.label
            .background(Capsule().fill(.white.opacity(opacity)))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { _, value in if !value { hovered = false } }
    }
}
