import SwiftUI

/// An answer's × stands outside the card, level with its top edge.
enum AnswerCloseGeometry {
    static let size: CGFloat = 24
    static let gap: CGFloat = 6

    /// Window coordinates, y up. The pointer often leaves the card lower than
    /// the button. Keep the × while it travels up the side.
    static func approach(to button: CGRect) -> CGRect {
        CGRect(x: button.minX - gap - 2, y: button.minY - 72,
               width: button.width + 2 * (gap + 2), height: button.height + 80)
    }

    /// The transparent corners belong to the app underneath.
    static func contains(_ point: CGPoint, in button: CGRect) -> Bool {
        hypot(point.x - button.midX, point.y - button.midY) <= button.width / 2 + 1
    }
}

struct AnswerCloseStyle: ButtonStyle {
    let hovered: Bool
    let focused: Bool
    let shown: Bool
    /// The × slides out from behind the card. Its click target stays put.
    let entry: CGFloat
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (configuration.isPressed || nativePress)
        let lit = enabled && (hovered || focused || pressed)
        configuration.label
            .background {
                EdgePanelSurface(capsule: true)
                    .overlay(Circle().fill(.white.opacity(pressed ? 0.26 : lit ? 0.15 : 0)))
                    .overlay {
                        Circle().strokeBorder(.white.opacity(enabled && focused ? 0.93 : lit ? 0.3 : 0),
                                              lineWidth: enabled && focused ? 1.5 : 0.8)
                    }
                    .overlay {
                        AnswerCloseGlyph()
                            .stroke(.white.opacity(lit ? 1 : 0.82), style: .init(lineWidth: 1.5, lineCap: .round))
                            .frame(width: 7.5, height: 7.5)
                    }
                    .scaleEffect(reduceMotion ? 1 : !shown ? 0.8 : pressed ? 0.92 : 1)
                    .offset(x: shown ? 0 : entry)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: lit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
    }
}

/// Two round-capped strokes. The symbol font's × is heavier and squarer.
private struct AnswerCloseGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
    }
}
