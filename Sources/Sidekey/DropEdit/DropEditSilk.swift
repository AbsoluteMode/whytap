import AppKit

/// The native editor does the swap. Each changed fragment gets its own
/// reflection, even if a different word on the same line also changed.
@MainActor
enum DropEditSilk {
    struct Stroke {
        let rect: CGRect
        let nextTop: CGFloat?
    }

    private static let closeStart: CFTimeInterval = 0.60
    private static let collapse: CFTimeInterval = 0.26
    private static let reveal: CFTimeInterval = 0.45
    static let fadeDelay: CFTimeInterval = 1.66
    static let fadeDuration: CFTimeInterval = 0.58

    static func close(_ root: CALayer, box: CGRect, strokes: [Stroke], scale: CGFloat,
                      reduced: Bool) -> CFTimeInterval {
        guard let full = root.sublayers?.first else { return 0 }
        let strokes = strokes.filter { !$0.rect.intersection(box).isEmpty }
        let now = CACurrentMediaTime()
        let focus: CFTimeInterval = reduced || strokes.isEmpty ? 0.16 : 0.30
        animate(full, "opacity", from: 1, to: 0, at: now, duration: focus)
        full.opacity = 0
        guard !reduced, !strokes.isEmpty else { return focus }
        for (index, stroke) in strokes.enumerated() {
            let rule = add(stroke, to: root, box: box, scale: scale, reduced: false,
                           sweepStart: now + 0.12 + min(0.08, Double(index) * 0.025), sweepDuration: 0.48)
            animate(rule, "opacity", from: 0, to: 1, at: now, duration: 0.26)
            let tip = min(1, 5 / rule.bounds.width)
            animate(rule, "transform.scale.x", from: 1, to: tip, at: now + closeStart, duration: collapse)
            rule.setAffineTransform(CGAffineTransform(scaleX: tip, y: 1))
            if let mask = rule.mask {
                animate(mask, "opacity", from: 1, to: 0.62, at: now + closeStart, duration: collapse)
                mask.opacity = 0.62
            }
        }
        return closeStart + collapse
    }

    static func open(_ root: CALayer, box: CGRect, strokes: [Stroke], scale: CGFloat,
                     reduced: Bool, origin: CFTimeInterval) {
        let strokes = strokes.filter { !$0.rect.intersection(box).isEmpty }
        for (index, stroke) in strokes.enumerated() {
            let start = origin + min(0.19, Double(index) * 0.075)
            let rule = add(stroke, to: root, box: box, scale: scale, reduced: reduced,
                           sweepStart: start + 0.11, sweepDuration: 0.97)
            guard !reduced else { continue }
            animate(rule, "opacity", from: 0, to: 1, at: start, duration: 0.09)
            animate(rule, "transform.scale.x", from: min(1, 5 / rule.bounds.width), to: 1,
                    at: start, duration: reveal, curve: CAMediaTimingFunction(controlPoints: 0.2, 0.83, 0.32, 1))
        }
    }

    private static func add(_ stroke: Stroke, to root: CALayer, box: CGRect, scale: CGFloat, reduced: Bool,
                            sweepStart: CFTimeInterval, sweepDuration: CFTimeInterval) -> CALayer {
        let shape = DropEditGlow.underline(for: stroke.rect, in: box, nextTop: stroke.nextTop, scale: scale)
        let rule = DropEditGlow.effect(size: shape.bounds.size, reduced: reduced, finishing: true)
        rule.frame = shape.frame
        shape.frame = rule.bounds
        rule.mask = shape
        root.addSublayer(rule)
        if let wave = rule.sublayers?.last, let sweep = wave.animation(forKey: "sweep")?.copy() as? CAKeyframeAnimation {
            sweep.beginTime = wave.convertTime(sweepStart, from: nil)
            sweep.duration = sweepDuration
            sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut)]
            sweep.fillMode = .backwards
            wave.add(sweep, forKey: "sweep")
        }
        return rule
    }

    private static func animate(_ layer: CALayer, _ path: String, from: CGFloat, to: CGFloat,
                                at start: CFTimeInterval, duration: CFTimeInterval,
                                curve: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)) {
        let action = CABasicAnimation(keyPath: path)
        action.fromValue = from
        action.toValue = to
        action.duration = duration
        action.beginTime = layer.convertTime(start, from: nil)
        action.timingFunction = curve
        action.fillMode = .backwards
        layer.add(action, forKey: path)
    }
}
