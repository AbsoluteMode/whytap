import SwiftUI

/// A pin belongs to one opening, even when the next one uses the same project.
/// Draft text and the secret stay in the mounted editor, never in the app state.
struct IslandCasePin: Equatable, Identifiable {
    let id = UUID()
    let projectID: UUID
    enum Intent: Equatable {
        case add(CaseKeyDraftPresenter.Request)
        case edit(UUID)
    }
    enum Action: Hashable {
        case cancel(UUID?), submit(UUID?), addKey, connect, access(UUID)
        case key(UUID, String)
    }
    var pending: Intent?
    var panelHeight = IslandCaseVaultStyle.panelHeight

    static let reservedHeight = IslandCaseVaultStyle.panelHeight + IslandDropModeControl.detachedPanelGap + 6

    static func anchor(below island: CGRect, pinned: Bool) -> CGRect {
        pinned ? island.offsetBy(dx: 0, dy: -reservedHeight) : island
    }

    static func closeFrame(in compact: CGRect) -> CGRect {
        CGRect(x: compact.maxX - IslandFrameLayout.rightSideWidth, y: compact.minY,
               width: IslandFrameLayout.rightSideWidth, height: compact.height)
    }
}

extension EnvironmentValues {
    @Entry var islandCasePinID: UUID? = nil
}

/// An agent can open a pin while another app has focus. Route the first
/// click through IslandPanel, leaving keyboard and VoiceOver to the Button.
struct IslandCasePinAction: ViewModifier {
    @Environment(\.islandCasePinID) private var pinID
    @Environment(\.islandHoverNavigation) private var navigation
    let action: IslandCasePin.Action
    let perform: () -> Void

    func body(content: Content) -> some View {
        if let pinID, let navigation {
            content.islandHoverHitTarget(bridge: navigation.bridge, id: .init(casePin: pinID, action: action),
                                         context: navigation.context, action: perform)
        } else {
            content
        }
    }
}

/// Same target for the key hint, the cross and VoiceOver.
struct IslandCaseCloseButton: View {
    let height: CGFloat
    let close: () -> Void
    var pressed = false

    @Environment(\.islandEdgeStyle) private var edge

    var body: some View {
        if edge {
            EdgeCloseButton(width: IslandFrameLayout.rightSideWidth, height: height, showsEscape: true,
                            label: "Close pinned project", pressed: pressed, action: close)
                .accessibilityIdentifier("case.pin.close")
                .accessibilityAction(.escape, close)
                .help("Close pinned project (Esc)")
        } else {
            notchButton
        }
    }

    private var notchButton: some View {
        Button(action: close) {
            HStack(spacing: 7) {
                Text("Esc").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: IslandFrameLayout.rightSideWidth, height: height)
            .background(.white.opacity(pressed ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(CaseAccessButtonStyle(cornerRadius: 9))
        .accessibilityLabel("Close pinned project")
        .accessibilityIdentifier("case.pin.close")
        .accessibilityAction(.escape, close)
        .help("Close pinned project (Esc)")
    }
}
