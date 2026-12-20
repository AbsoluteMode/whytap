import SwiftUI

/// Keep text legible as rows cross. Both resting states retain the glass.
struct TodoMovingRowBackground: View, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color(white: 0.1))
            .padding(.vertical, -1.5)
            .opacity(min(1, 12 * min(progress, 1 - progress)))
    }
}

struct TodoCompletionTitle: View {
    let title: String
    let completed: Bool

    var body: some View {
        let text = Text(title)
        // SwiftUI draws its native strike, including the truncation token.
        // Reveal only that ink, leaving the glyphs in place.
        let ink = text.strikethrough(true, color: .white.opacity(0.76))
            .foregroundStyle(.clear)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        text.overlay(alignment: .leading) {
            if #available(macOS 15, *) {
                ink.textRenderer(TodoStrike(progress: completed ? 1 : 0))
            } else {
                ink.mask(TodoStrikeMask(progress: completed ? 1 : 0))
            }
        }
    }
}

@available(macOS 15, *)
private struct TodoStrike: TextRenderer {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard progress > 0 else { return }
        // Measure the laid-out lines, not the source string or the row.
        // Spend the same time per point of ink regardless of wrapping.
        var remaining = progress * layout.reduce(0) { $0 + $1.typographicBounds.width }
        for line in layout where remaining > 0 {
            let bounds = line.typographicBounds.rect
            let width = min(bounds.width, remaining)
            let rtl = line.first?.layoutDirection == .rightToLeft
            var clipped = context
            clipped.clip(to: Path(CGRect(x: rtl ? bounds.maxX - width : bounds.minX, y: bounds.minY,
                                         width: width, height: bounds.height)))
            clipped.draw(line)
            remaining -= width
        }
    }
}

private struct TodoStrikeMask: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let font = NSFont.systemFont(ofSize: 12)
        let count = max(1, (rect.height / (font.ascender - font.descender + font.leading)).rounded())
        let height = rect.height / count
        let line = floor(progress * count)
        var mask = Path()
        mask.addRect(CGRect(x: 0, y: 0, width: rect.width, height: line * height))
        mask.addRect(CGRect(x: 0, y: line * height, width: rect.width * (progress * count - line), height: height))
        return mask
    }
}
