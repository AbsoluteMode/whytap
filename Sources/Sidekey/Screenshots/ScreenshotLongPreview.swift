import AppKit

/// Scroll the original canvas at its native point size. Its bounds, selection
/// and all editing gestures stay in the same bottom-left document coordinates.
@MainActor
final class ScreenshotLongPreview: NSView {
    private let viewport = NSScrollView()
    private var topInset: CGFloat = 0

    init(canvas: ScreenshotCanvas, size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size))
        viewport.contentView = CenteredClipView()
        viewport.borderType = .noBorder
        viewport.scrollerStyle = .overlay
        viewport.hasHorizontalScroller = true
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.horizontalScrollElasticity = .none
        viewport.verticalScrollElasticity = .none
        viewport.automaticallyAdjustsContentInsets = false
        viewport.backgroundColor = NSColor(white: 0.10, alpha: 1)
        viewport.setAccessibilityLabel("Scrolling screenshot")
        viewport.frame = bounds
        canvas.clipsToBounds = true
        canvas.setAccessibilityHelp("Scroll to review the stitched image. Enter copies the whole selection, including parts outside the viewport.")
        viewport.documentView = canvas
        addSubview(viewport)
        scrollTo(leftOffset: 0, topOffset: 0)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        viewport.backgroundColor.setFill()
        dirtyRect.fill()
    }

    func layoutForToolbar(topInset: CGFloat) {
        self.topInset = max(0, topInset)
        resizeViewport()
    }

    override func layout() {
        super.layout()
        resizeViewport()
    }

    private func resizeViewport() {
        let frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height - topInset))
        guard viewport.frame != frame, let document = viewport.documentView else { return }
        let visible = viewport.documentVisibleRect
        // At the end of a long page, keep the last row available for editing
        // when opening a tool adds a second row of controls.
        let atEnd = visible.minY <= 0 && visible.height < document.bounds.height
        let offset = atEnd ? document.bounds.height : max(0, document.bounds.maxY - visible.maxY)
        viewport.frame = frame
        scrollTo(leftOffset: visible.minX, topOffset: offset)
    }

    private func scrollTo(leftOffset: CGFloat, topOffset: CGFloat) {
        guard let document = viewport.documentView else { return }
        let clip = viewport.contentView
        var target = clip.bounds
        target.origin.x = leftOffset
        target.origin.y = document.bounds.maxY - target.height - topOffset
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        viewport.reflectScrolledClipView(clip)
    }

    /// Keep the margins scrollable without allocating a screen-width wrapper
    /// spanning the full length of a narrow stitched image.
    private final class CenteredClipView: NSClipView {
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var result = super.constrainBoundsRect(proposedBounds)
            guard let document = documentView else { return result }
            if document.frame.width < result.width {
                result.origin.x = floor((document.frame.width - result.width) / 2)
            }
            if document.frame.height < result.height {
                result.origin.y = document.frame.height - result.height
            }
            return result
        }
    }
}
