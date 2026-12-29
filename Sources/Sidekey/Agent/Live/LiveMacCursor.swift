import AppKit
import QuartzCore

// WHY: .project-docs/decisions/2026-12-29-live-computer-feedback.md
/// One shape in both coordinate systems. The ring is centered at the
/// click. Its middle is clear so a checkbox or caret remains readable.
struct LiveMacCursor: Sendable {
    let point: CGPoint
    let bounds: CGRect

    func center(in size: CGSize) -> CGPoint {
        CGPoint(x: (point.x - bounds.minX) * size.width / bounds.width,
                y: (bounds.maxY - point.y) * size.height / bounds.height)
    }

    func draw(in context: CGContext, center: CGPoint) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: bounds.maxX - point.x < 30 ? -1 : 1, y: bounds.maxY - point.y < 30 ? -1 : 1)
        let accent = CGColor(red: 0.49, green: 0.30, blue: 1, alpha: 1)
        let white = CGColor(gray: 1, alpha: 1)
        let circle = CGRect(x: -10, y: -10, width: 20, height: 20)
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor(gray: 0, alpha: 0.65))
        context.setStrokeColor(white)
        context.setLineWidth(3)
        context.strokeEllipse(in: circle)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setStrokeColor(accent)
        context.setLineWidth(1.65)
        context.strokeEllipse(in: circle)
        context.translateBy(x: 6.5, y: -6.5)
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: CGColor(gray: 0, alpha: 0.55))
        context.setLineJoin(.round)
        context.setLineWidth(1.65)
        context.setStrokeColor(white)
        context.setFillColor(accent)
        context.addLines(between: [.zero, CGPoint(x: 5, y: -17), CGPoint(x: 8.3, y: -11.1),
                                   CGPoint(x: 14, y: -16.8), CGPoint(x: 16.8, y: -14),
                                   CGPoint(x: 11.1, y: -8.3), CGPoint(x: 17, y: -5)])
        context.closePath()
        context.drawPath(using: .fillStroke)
    }

    /// Only for the outgoing request. The original frame is also used for
    /// click validation, comparison and Shot and must remain untouched.
    func marked(_ image: CGImage) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        guard bounds.contains(point), let context = AgentShotRenderer.bitmap(image.width, image.height) else { return image }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        draw(in: context, center: center(in: size))
        return context.makeImage() ?? image
    }
}

/// Created only by the production Mac port. No key window, mouse capture,
/// simulated pointer movement or persistent trail between sessions.
@MainActor
final class LiveMacCursorPanel {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(_ cursor: LiveMacCursor) {
        hide()
        let side: CGFloat = 64
        let scale = NSScreen.screens.first(where: {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(id.uint32Value) == cursor.bounds
        })?.backingScaleFactor ?? 2
        guard let context = AgentShotRenderer.bitmap(Int(side * scale), Int(side * scale)) else { return }
        context.scaleBy(x: scale, y: scale)
        cursor.draw(in: context, center: CGPoint(x: side / 2, y: side / 2))
        guard let image = context.makeImage() else { return }
        let origin = CGPoint(x: cursor.point.x - side / 2,
                             y: CGDisplayBounds(CGMainDisplayID()).height - cursor.point.y - side / 2)
        let frame = CGRect(origin: origin, size: CGSize(width: side, height: side))
        let overlay = Self.makePanel(frame)
        guard let layer = overlay.contentView?.layer else { return }
        layer.contentsScale = scale
        layer.contents = image
        panel = overlay
        overlay.orderFrontRegardless()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.55, 1]
        fade.duration = 0.82
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        layer.add(fade, forKey: "fade")
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            self?.hide()
        }
    }

    static func makePanel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("LiveMacCursor")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = .popUpMenu
        panel.sharingType = .none
        panel.contentView = NSView(frame: CGRect(origin: .zero, size: frame.size))
        panel.contentView?.wantsLayer = true
        panel.contentView?.setAccessibilityElement(false)
        return panel
    }
}
