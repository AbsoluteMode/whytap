import SwiftUI

/// The same Drop binding as the Notch hint, without its reserved wing width.
struct EdgeEditHint: Equatable {
    let shortcut: HotkeyShortcut
    let gesture: HotkeyGesture

    @MainActor var hotkey: HotkeyHintView {
        DropEditHint(shortcut: shortcut, gesture: gesture).hotkey
    }

    static let title = "Edit"
    static let fontSize: CGFloat = 12
    static let spacing: CGFloat = 7
    static let trailing: CGFloat = 10
    var leading: CGFloat { gesture == .hold ? 9 : 5 }

    @MainActor private static let textWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        return ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }()

    @MainActor var size: CGSize {
        let width = leading + hotkey.graphiteRowWidth + Self.spacing + Self.textWidth + Self.trailing
        return CGSize(width: ceil(width), height: EdgeFanLayout.buttonHeight)
    }
}

/// A keyboard legend only. The existing light handles hover, click and drag.
struct EdgeEditLegend: View {
    let hint: EdgeEditHint
    let frame: CGRect
    let lightFrame: CGRect
    @Environment(\.accessibilityReduceTransparency) private var opaque

    static func transition(from side: IslandPosition, reduced: Bool) -> AnyTransition {
        guard !reduced else { return .identity }
        let x: CGFloat = side.horizontal ? 0 : (side == .left ? -6 : 6)
        let y: CGFloat = side.horizontal ? (side == .top ? -6 : 6) : 0
        return .asymmetric(insertion: .offset(x: x, y: y).combined(with: .opacity)
            .animation(.easeOut(duration: 0.18).delay(0.06)),
            removal: .opacity.animation(.easeOut(duration: 0.09)))
    }

    private var light: UnitPoint {
        // In corners only the label slides sideways. Keep the glow
        // aligned with the actual light, including flipped AppKit y.
        UnitPoint(x: min(1, max(0, (lightFrame.midX - frame.minX) / frame.width)),
                  y: min(1, max(0, (frame.maxY - lightFrame.midY) / frame.height)))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: EdgeFanLayout.toolRadius, style: .continuous)
        HStack(spacing: EdgeEditHint.spacing) {
            hint.hotkey.environment(\.colorScheme, .dark)
            Text(EdgeEditHint.title)
                .font(.system(size: EdgeEditHint.fontSize, weight: .medium))
                .foregroundStyle(.white)
        }
        .fixedSize()
        .padding(.leading, hint.leading)
        .padding(.trailing, EdgeEditHint.trailing)
        .frame(width: frame.width, height: frame.height)
        .background {
            shape.fill(EdgeControlSurface.tint(opaque: opaque))
                .overlay(shape.fill(RadialGradient(
                    colors: [Color(red: 0.68, green: 0.77, blue: 1).opacity(0.24), .clear],
                    center: light, startRadius: 0, endRadius: 38)))
                .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
