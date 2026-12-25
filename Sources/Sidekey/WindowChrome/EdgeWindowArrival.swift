import AppKit
import QuartzCore

/// Native windows keep their final frame, responder and mouse coordinates.
/// Add only a presentation animation, once before the window is ordered in.
@MainActor
enum EdgeWindowArrival {
    static let key = "whytap.edge.arrival"

    static func prepare(_ window: NSWindow, from side: IslandPosition?, backdrop: NSView? = nil,
                        reduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        guard !window.isVisible, !window.isMiniaturized, let view = window.contentView else { return }
        let surface = backdrop ?? view
        let opacityKey = key + ".opacity"
        view.layer?.removeAnimation(forKey: key)
        view.layer?.removeAnimation(forKey: opacityKey)
        backdrop?.layer?.removeAnimation(forKey: key)
        guard let side, side != .notch, !reduced, surface.bounds.width > 0, surface.bounds.height > 0 else { return }
        view.wantsLayer = true
        surface.wantsLayer = true
        guard let layer = surface.layer, let host = view.layer else { return }
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: start(
            size: layer.bounds.size, anchor: layer.anchorPoint,
            flipped: layer.superlayer?.isGeometryFlipped ?? surface.isFlipped, side: side))
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.isAdditive = true
        transform.duration = 0.235
        transform.timingFunction = CAMediaTimingFunction(controlPoints: 0.21, 0.30, 0.23, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = host.opacity
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // A live text field fades in with the surface. Only its backdrop
        // changes shape so the caret and text remain at native scale.
        layer.add(transform, forKey: key)
        host.add(fade, forKey: opacityKey)
    }

    /// Keep the side nearest the light still and all four corners inside
    /// the layer, including tiny drop targets and full-size editors.
    static func start(size: CGSize, anchor: CGPoint, flipped: Bool, side: IslandPosition) -> CATransform3D {
        let origin = side.surfaceAnchor
        let y = flipped ? origin.y : 1 - origin.y
        let dx = min(side.horizontal ? 6 : 14, size.width * 0.045)
        let dy = min(side.horizontal ? 14 : 6, size.height * 0.045)
        var transform = CATransform3DIdentity
        transform.m11 = 1 - dx / max(1, size.width)
        transform.m22 = 1 - dy / max(1, size.height)
        transform.m41 = dx * (origin.x - anchor.x)
        transform.m42 = dy * (y - anchor.y)
        return transform
    }
}
