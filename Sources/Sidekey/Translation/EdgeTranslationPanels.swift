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
        let ring = anchor.inputLayout(in: area).ring
        let gap = EdgeInputLayout.gap
        var bounds = area.insetBy(dx: 10 - margin, dy: 10 - margin)
        let inset = EdgeInputLayout.margin + EdgeInputLayout.diameter + gap - 10
        let vertical = !anchor.side.horizontal
        // A manually placed overlay keeps the display and position the user chose.
        if !restored {
            switch anchor.side {
            case .left:   bounds.origin.x += inset; bounds.size.width -= inset
            case .right:  bounds.size.width -= inset
            case .bottom: bounds.origin.y += inset; bounds.size.height -= inset
            case .top:    bounds.size.height -= inset
            case .notch: break
            }
        }
        let minimum = mode == .text ? CGSize(width: 360, height: editorSize.height)
            : CGSize(width: SubtitleOverlayFrame.minimumSize.width,
                     height: min(SubtitleOverlayFrame.minimumSize.height, proposed.height))
        if bounds.width < minimum.width || bounds.height < minimum.height { bounds = area }
        let size = CGSize(width: min(proposed.width, bounds.width), height: min(proposed.height, bounds.height))
        var ideal = CGRect(x: ring.midX - size.width / 2, y: ring.midY - size.height / 2,
                           width: size.width, height: size.height)
        if restored && other == nil && occupied.isEmpty { return proposed }
        if restored { ideal.origin = proposed.origin }
        else if vertical {
            ideal.origin.x = anchor.side == .left ? bounds.minX : bounds.maxX - size.width
            // Keep the first line next to the ring while the answer grows below it.
            if mode == .text { ideal.origin.y = ring.maxY - size.height }
        }
        else { ideal.origin.y = anchor.side == .bottom ? bounds.minY : bounds.maxY - size.height }

        let barriers = occupied.map { $0.insetBy(dx: margin - gap, dy: margin - gap) }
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
    var anchorOverride: (() -> EdgeAnchor?)?
    var anchor: EdgeAnchor? {
        if let anchorOverride { return anchorOverride() }
        return IslandScreenResolver.currentDescriptor().edge
    }
    private var manualText = false
    private weak var text: NSPanel?
    private weak var captions: NSPanel?
    private let ring: EdgeTranslationRing
    private let popups: EdgePopupCoordinator

    init(ring: EdgeTranslationRing? = nil, popups: EdgePopupCoordinator? = nil) {
        self.ring = ring ?? .shared
        self.popups = popups ?? .shared
    }

    func frame(for mode: Mode, proposed: CGRect, opening: Bool, screen: CGRect,
               other: CGRect?, restored: Bool) -> CGRect {
        if opening && mode == .text { manualText = false }
        guard let anchor else {
            guard let other, proposed.intersects(other) else { return proposed }
            return EdgeTranslationLayout.fit(proposed, in: screen, other: other,
                minimum: mode == .text ? CGSize(width: 360, height: 120) : SubtitleOverlayFrame.minimumSize)
        }
        return EdgeTranslationLayout.frame(for: mode, proposed: proposed, in: screen, anchor: anchor,
            other: other, restored: restored || (mode == .text && manualText),
            occupied: popups.commandFrames)
    }

    func willShow(_ panel: NSPanel, mode: Mode, opening: Bool) {
        if mode == .text { text = panel } else { captions = panel }
        sync()
        // The text field and its targets fill the window up to the edge.
        // Translating the root layer would crop them and fade the caret.
        guard mode == .subtitles, opening, let side = anchor?.side,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = panel.contentView?.layer else { return }
        let motion = EdgeCommandMotion.editor
        let delta = motion.offset(from: side)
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
        sync()
    }

    func moved(_ panel: NSPanel, mode: Mode, manual: Bool = false) {
        guard panel === text || panel === captions else { return }
        if manual && mode == .text { manualText = true }
        sync()
    }

    private func sync() {
        let edge = anchor != nil
        let command: HoverTool? = text != nil ? .translate : (captions != nil ? .subtitles : nil)
        ring.update(owner: self, command: edge ? command : nil)
        let margin = SubtitleOverlayFrame.margin
        let frames = [text?.frame, captions?.frame.insetBy(dx: margin, dy: margin)].compactMap { $0 }
        popups.reserveTranslation(edge ? frames : [])
    }
}
