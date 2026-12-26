import SwiftUI

/// The mode shortcut is a readout. It never acquires focus from the editor,
/// even when it appears over an active recording or beside a notification.
struct EdgeModeReadout: View, Animatable {
    let mode: TranscriptionMode
    var position: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    private var width: CGFloat { EdgeFeedback.modeWidth / 2 }

    var body: some View {
        let t = min(1, max(0, position))
        let highlight = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 0) {
            label(.fast, strength: 1 - t, color: Color(red: 1, green: 0.81, blue: 0.46))
            label(.smart, strength: t, color: Color(red: 0.78, green: 0.72, blue: 1))
        }
        .background(alignment: .leading) {
            highlight
                .fill(.white.opacity(0.13))
                .overlay {
                    highlight.fill(Color(red: 0.98, green: 0.65, blue: 0.26).opacity(0.13 * (1 - t)))
                    highlight.fill(Color(red: 0.56, green: 0.44, blue: 1).opacity(0.24 * t))
                    highlight.strokeBorder(.white.opacity(0.15), lineWidth: 0.6)
                }
                .frame(width: width, height: 28)
                .offset(x: width * t)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drop mode \(IslandDropModeControl.label(for: mode))")
    }

    private func label(_ choice: TranscriptionMode, strength: CGFloat, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: choice == .fast ? "bolt.fill" : IslandDropModeControl.systemImage(for: choice))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .overlay {
                    Image(systemName: choice == .fast ? "bolt.fill" : IslandDropModeControl.systemImage(for: choice))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(1 - strength))
                }
            Text(IslandDropModeControl.label(for: choice))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
        .opacity(0.6 + 0.4 * strength)
        .frame(width: width, height: 28)
    }
}

/// Move the contents within a fixed, click-through panel. Its final bounds
/// are reserved from the first frame; the window never chases the animation.
struct EdgeStatusSlide: ViewModifier, Animatable {
    private static let travel: CGFloat = 18
    let side: IslandPosition
    var progress: CGFloat

    /// Keep a transparent margin on the travel axis so the leading edge
    /// keeps its rounded corners throughout the entrance and exit.
    static func panelFrame(for target: CGRect, from side: IslandPosition) -> CGRect {
        target.insetBy(dx: side.horizontal ? 0 : -travel, dy: side.horizontal ? -travel : 0)
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var offset: CGSize {
        let travel = (1 - min(1, max(0, progress))) * Self.travel
        switch side {
        case .left: return CGSize(width: -travel, height: 0)
        case .right: return CGSize(width: travel, height: 0)
        case .top: return CGSize(width: 0, height: -travel)
        case .bottom: return CGSize(width: 0, height: travel)
        case .notch: return .zero
        }
    }

    func body(content: Content) -> some View {
        content
            .opacity(min(1, max(0, progress)))
            .offset(offset)
    }
}
