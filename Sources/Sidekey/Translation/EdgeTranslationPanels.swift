import AppKit
import Combine

/// In screen coordinates (y up). Keep the first tool still and give the
/// second one the nearest free space. A caption panel has a transparent
/// resize margin, so align the glass, not the NSWindow borders.
// WHY: .project-docs/decisions/2026-12-24-edge-translation.md
enum EdgeTranslationLayout {
    typealias Mode = TranslationWindowController.Mode

    // The result replaces the language buttons below the same editor.
    static let rowGap: CGFloat = 8
    static let rowRadius: CGFloat = 16
    static let targetHeight: CGFloat = 28
    static let editorSize = CGSize(width: SubtitleOverlayFrame.minimumSize.width - 2 * SubtitleOverlayFrame.margin,
                                   height: EdgeInputLayout.diameter + rowGap + targetHeight)

    /// Incoming speech never changes the frame.
    static func captionSize(setup: Bool) -> CGSize {
        CGSize(width: editorSize.width + 2 * SubtitleOverlayFrame.margin, height: setup ? 92 : 176)
    }

    static func frame(for mode: Mode, proposed: CGRect, in area: CGRect, anchor: EdgeAnchor,
                      other: CGRect?, restored: Bool = false, occupied: [CGRect] = []) -> CGRect {
        let margin = mode == .subtitles ? SubtitleOverlayFrame.margin : 0
        let minimum = mode == .text ? CGSize(width: 360, height: editorSize.height)
            : CGSize(width: SubtitleOverlayFrame.minimumSize.width,
                     height: min(SubtitleOverlayFrame.minimumSize.height, proposed.height))
        let gap = EdgeInputLayout.gap
        let barriers = occupied.map { $0.insetBy(dx: margin - gap, dy: margin - gap) }
        if restored {
            // A saved frame may have fallen back to another display.
            if other?.intersects(proposed) != true && !occupied.contains(where: proposed.intersects) {
                return proposed
            }
            return fit(proposed, in: area, other: other, minimum: minimum, barriers: barriers)
        }
        let ring = anchor.inputLayout(in: area).ring
        var bounds = area.insetBy(dx: 10 - margin, dy: 10 - margin)
        let inset = EdgeInputLayout.margin + EdgeInputLayout.diameter + gap - 10
        let vertical = !anchor.side.horizontal
        switch anchor.side {
        case .left:   bounds.origin.x += inset; bounds.size.width -= inset
        case .right:  bounds.size.width -= inset
        case .bottom: bounds.origin.y += inset; bounds.size.height -= inset
        case .top:    bounds.size.height -= inset
        }
        if bounds.width < minimum.width || bounds.height < minimum.height { bounds = area }
        let size = CGSize(width: min(proposed.width, bounds.width), height: min(proposed.height, bounds.height))
        var ideal = CGRect(x: ring.midX - size.width / 2, y: ring.midY - size.height / 2,
                           width: size.width, height: size.height)
        if vertical {
            ideal.origin.x = anchor.side == .left ? bounds.minX : bounds.maxX - size.width
        } else {
            ideal.origin.y = anchor.side == .bottom ? bounds.minY : bounds.maxY - size.height
        }

        return fit(ideal, in: bounds, other: other, minimum: minimum, barriers: barriers)
    }

    /// The second tool may share the display with a resized first tool.
    /// Prefer the full size, then scroll within a smaller free rectangle.
    static func fit(_ ideal: CGRect, in bounds: CGRect, other: CGRect?, minimum: CGSize,
                    barriers: [CGRect] = []) -> CGRect {
        let gap = EdgeInputLayout.gap - SubtitleOverlayFrame.margin
        var blocks = other.map { [$0.insetBy(dx: -gap, dy: -gap)] } ?? []
        blocks.append(contentsOf: barriers)
        var rooms = [bounds]
        for block in blocks where block.intersects(bounds) {
            var next: [CGRect] = []
            for room in rooms {
                let hit = room.intersection(block)
                guard !hit.isNull, hit.width > 0, hit.height > 0 else { next.append(room); continue }
                let slices = [room.divided(atDistance: hit.minY - room.minY, from: .minYEdge).slice,
                              room.divided(atDistance: room.maxY - hit.maxY, from: .maxYEdge).slice,
                              room.divided(atDistance: hit.minX - room.minX, from: .minXEdge).slice,
                              room.divided(atDistance: room.maxX - hit.maxX, from: .maxXEdge).slice]
                next += slices.filter { $0.width >= minimum.width && $0.height >= minimum.height }
            }
            if !next.isEmpty { rooms = next }
        }
        func candidate(_ room: CGRect) -> CGRect {
            let w = min(ideal.width, room.width), h = min(ideal.height, room.height)
            let x = min(max(room.minX, (ideal.midX - w / 2).rounded()), room.maxX - w)
            let y = min(max(room.minY, (ideal.midY - h / 2).rounded()), room.maxY - h)
            return CGRect(x: x, y: y, width: w, height: h)
        }
        func cost(_ rect: CGRect) -> CGFloat {
            let lost = ideal.width * ideal.height - rect.width * rect.height
            return lost + hypot(ideal.midX - rect.midX, ideal.midY - rect.midY)
        }
        return rooms.map(candidate).min { cost($0) < cost($1) } ?? candidate(bounds)
    }
}

/// The ring belongs to the editor while both are open. Closing the editor
/// hands it back to captions without restarting the audio session.
@MainActor
final class EdgeTranslationRing: ObservableObject {
    static let shared = EdgeTranslationRing()
    @Published private(set) var command: HoverTool?
    private weak var owner: EdgeTranslationPanels?

    func update(owner: EdgeTranslationPanels, command: HoverTool?) {
        guard command != nil || self.owner === owner else { return }
        self.owner = command == nil ? nil : owner
        if self.command != command { self.command = command }
    }

    func close(_ tool: HoverTool?) -> Bool {
        guard let tool, tool == command, let owner else { return false }
        owner.onDismiss(tool == .translate ? .text : .subtitles)
        return true
    }
}

@MainActor
final class EdgeTranslationPanels {
    typealias Mode = TranslationWindowController.Mode
    var onDismiss: (Mode) -> Void = { _ in }
    var anchorOverride: (() -> EdgeAnchor)?
    var anchor: EdgeAnchor {
        if let anchorOverride { return anchorOverride() }
        return IslandScreenResolver.currentDescriptor().edge
    }
    private(set) var manualText = false
    private weak var text: NSPanel?
    private weak var captions: NSPanel?
    private let ring: EdgeTranslationRing
    private let popups: EdgePopupCoordinator
    private struct Placement {
        var preferred: CGRect
        var screen: CGRect
        var manual: Bool
    }
    private var placements: [Mode: Placement] = [:]
    private var first: Mode = .text
    private(set) var isReflowing = false
    var screenForFrame: (CGRect) -> CGRect? = { _ in nil }
    var isTrackingCaptions: () -> Bool = { false }
    var didReflow: () -> Void = {}

    init(ring: EdgeTranslationRing? = nil, popups: EdgePopupCoordinator? = nil) {
        self.ring = ring ?? .shared
        self.popups = popups ?? .shared
    }

    func frame(for mode: Mode, proposed: CGRect, opening: Bool, screen: CGRect,
               other: CGRect?, restored: Bool) -> CGRect {
        if opening && mode == .text { manualText = false }
        let manual = restored || (mode == .text && manualText)
        // Never promote a temporary displacement or a narrower viewport to
        // the user's placement. A second pass can always start from here.
        let preferred = EdgeTranslationLayout.frame(for: mode, proposed: proposed, in: screen,
                                                    anchor: anchor, other: nil, restored: manual)
        placements[mode] = Placement(preferred: preferred, screen: screen, manual: manual)
        return EdgeTranslationLayout.frame(for: mode, proposed: proposed, in: screen, anchor: anchor,
            other: other, restored: manual,
            occupied: popups.commandFrames)
    }

    func willShow(_ panel: NSPanel, mode: Mode, opening: Bool) {
        if text == nil && captions == nil {
            first = mode
            popups.reflowTranslations = { [weak self] in self?.reflow(avoiding: $0) ?? [] }
        }
        if mode == .text { text = panel } else { captions = panel }
        sync()
        // The text field and its targets fill the window up to the edge.
        // Translating the root layer would crop them and fade the caret.
        guard mode == .subtitles, opening,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = panel.contentView?.layer else { return }
        let motion = EdgeCommandMotion.editor
        let delta = motion.offset(from: anchor.side)
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(
            delta.width, layer.isGeometryFlipped ? delta.height : -delta.height, 0))
        move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let entrance = CAAnimationGroup()
        entrance.animations = [move, fade]
        entrance.duration = motion.duration
        entrance.timingFunction = CAMediaTimingFunction(controlPoints: 0.21, 0.30, 0.23, 1)
        layer.add(entrance, forKey: "edgeTranslationEntrance")
    }

    func hidden(_ panel: NSPanel, mode: Mode) {
        panel.contentView?.layer?.removeAnimation(forKey: "edgeTranslationEntrance")
        if mode == .text { text = nil } else { captions = nil }
        placements[mode] = nil
        first = text != nil ? .text : .subtitles
        if text == nil && captions == nil { popups.reflowTranslations = nil }
        sync()
    }

    func moved(_ panel: NSPanel, mode: Mode, manual: Bool = false) {
        guard !isReflowing, panel === text || panel === captions else { return }
        if manual {
            if mode == .text { manualText = true }
            if let screen = screenForFrame(panel.frame) ?? placements[mode]?.screen {
                placements[mode] = Placement(preferred: panel.frame, screen: screen, manual: true)
            }
        }
        sync()
    }

    private func sync() {
        let command: HoverTool? = text != nil ? .translate : (captions != nil ? .subtitles : nil)
        ring.update(owner: self, command: command)
        popups.reserveTranslation(frames)
    }

    private var frames: [CGRect] {
        let margin = SubtitleOverlayFrame.margin
        return [text.flatMap { $0.alphaValue > 0 ? $0.frame : nil },
                captions.flatMap { $0.alphaValue > 0 ? $0.frame.insetBy(dx: margin, dy: margin) : nil }]
            .compactMap { $0 }
    }

    /// A command, attachment or menu may arrive after either panel. Resolve
    /// both against the same snapshot before publishing their new surfaces.
    private func reflow(avoiding blocked: [CGRect]) -> [CGRect] {
        guard !isReflowing else { return frames }
        isReflowing = true
        defer { isReflowing = false }
        let registered: [(Mode, NSPanel?)] = [(.text, text), (.subtitles, captions)]
        let windows: [(Mode, NSPanel)] = registered.compactMap { mode, panel in
            panel.map { (mode, $0) }
        }
        let tracking = isTrackingCaptions()
        func fixed(_ mode: Mode, _ panel: NSPanel) -> Bool {
            panel.inLiveResize || (mode == .subtitles && tracking) || placements[mode] == nil
        }
        func priority(_ mode: Mode, _ panel: NSPanel) -> Int {
            if fixed(mode, panel) { return 4 }
            if placements[mode]?.manual == true { return 3 }
            if panel.isKeyWindow, let preferred = placements[mode]?.preferred,
               blocked.contains(where: preferred.intersects) { return 2 }
            return first == mode ? 1 : 0
        }
        let ordered = windows.sorted { priority($0.0, $0.1) > priority($1.0, $1.1) }
        func plan(_ order: [(Mode, NSPanel)]) -> [Mode: CGRect] {
            var result: [Mode: CGRect] = [:]
            for (mode, panel) in order {
                guard !fixed(mode, panel), let placement = placements[mode] else {
                    result[mode] = panel.frame
                    continue
                }
                let area = placement.screen
                let obstacles = blocked.filter { $0.intersects(area) }
                let other = result.values.first
                let preferred = placement.preferred
                let target = EdgeTranslationLayout.frame(for: mode, proposed: preferred, in: area,
                    anchor: anchor, other: other, restored: true, occupied: obstacles)
                let all = obstacles + Array(result.values)
                // fit() prefers a full gap and can run out of rooms. Try
                // tight placement before deferring a panel on tiny displays.
                if area.contains(target), !all.contains(where: target.intersects) {
                    result[mode] = target
                } else {
                    let minimum = CGRect(origin: preferred.origin, size: panel.minSize)
                    result[mode] = EdgePopupLayout.freeFrame(near: preferred, in: area, avoiding: all)
                        ?? EdgePopupLayout.freeFrame(near: minimum, in: area, avoiding: all)
                }
            }
            return result
        }
        var targets = plan(ordered)
        if targets.count < ordered.count, ordered.count == 2,
           !ordered.contains(where: { fixed($0.0, $0.1) }) {
            let alternative = plan(Array(ordered.reversed()))
            if alternative.count > targets.count { targets = alternative }
        }
        var changed = false
        for (mode, panel) in windows {
            if let frame = targets[mode], panel.frame != frame {
                panel.setFrame(frame, display: panel.isVisible, animate: false)
                changed = true
            }
            let deferred = targets[mode] == nil
            if deferred != (panel.alphaValue == 0) {
                if deferred && panel.isKeyWindow { panel.resignKey() }
                panel.ignoresMouseEvents = deferred
                panel.alphaValue = deferred ? 0 : 1
                changed = true
            }
        }
        if changed { didReflow() }
        return frames
    }
}
