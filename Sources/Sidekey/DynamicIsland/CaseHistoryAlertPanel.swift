import AppKit

/// The finished artwork is shared by the passive panel and offscreen tests.
@MainActor
struct CaseHistoryCard {
    static let height: CGFloat = 42
    static let gap: CGFloat = 8
    static let enter: TimeInterval = 0.4
    static let hold: TimeInterval = 5
    static let exit: TimeInterval = 0.3
    static var duration: TimeInterval { enter + hold + exit }

    let sentence: NSAttributedString
    let width: CGFloat
    let logo: NSImage

    private static func shade(_ value: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: value, green: value, blue: value, alpha: alpha)
    }

    init(notice: CaseHistoryNotice, logo: NSImage, maxWidth: CGFloat) {
        self.logo = logo
        let limit = min(540, maxWidth)
        let amber = NSColor(srgbRed: 1, green: 0.748, blue: 0.333, alpha: 1)
        func text(_ string: String, _ weight: NSFont.Weight, _ color: NSColor, mono: Bool = false) -> NSAttributedString {
            let font = mono ? NSFont.monospacedSystemFont(ofSize: 12.5, weight: weight)
                            : NSFont.systemFont(ofSize: 13, weight: weight)
            return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        }
        let separator = text("  /  ", .regular, Self.shade(0.56))
        let suffix = NSMutableAttributedString(attributedString: text(" detected in ", .regular, Self.shade(0.90)))
        suffix.append(text(notice.source.title, .semibold, Self.shade(1)))
        suffix.append(text(" chat", .regular, Self.shade(0.90)))
        func project(_ s: String) -> NSAttributedString { text(s, .medium, Self.shade(0.94)) }
        func key(_ s: String) -> NSAttributedString { text(s, .semibold, amber, mono: true) }

        // Preserve the source and both ends of each identifier on a single line.
        func fit(_ string: String, to width: CGFloat, style: (String) -> NSAttributedString) -> NSAttributedString {
            if style(string).size().width <= width { return style(string) }
            for count in stride(from: string.count - 1, through: 1, by: -1) {
                let candidate = style(string.prefix((count + 1) / 2) + "…" + string.suffix(count / 2))
                if candidate.size().width <= width { return candidate }
            }
            return style("…")
        }

        let name = notice.project.components(separatedBy: .newlines).joined(separator: " ")
        let available = limit - 56 - separator.size().width - suffix.size().width
        let projectWidth = max(available * 0.38, available - key(notice.name).size().width)
        let result = NSMutableAttributedString(attributedString: fit(name, to: projectWidth, style: project))
        let keyWidth = available - result.size().width
        result.append(separator)
        result.append(fit(notice.name, to: keyWidth, style: key))
        result.append(suffix)
        sentence = result
        width = min(limit, max(310, ceil((result.size().width + 56) / 2) * 2))
    }

    static func progress(at time: TimeInterval) -> CGFloat {
        if time <= 0 || time >= duration { return 0 }
        if time < enter { return 1 - pow(1 - time / enter, 3) }
        if time <= enter + hold { return 1 }
        let f = (time - enter - hold) / exit
        return 1 - f * f * (3 - 2 * f)
    }

    func draw(in card: NSRect, progress: CGFloat, reduceMotion: Bool, side: IslandPosition? = nil) {
        guard progress > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(min(1, progress * 1.14))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if !reduceMotion {
            let shift = (side ?? .top).surfaceOffset((1 - progress) * (side == nil ? 26 : 12))
            context.translateBy(x: card.midX + shift.width, y: card.midY - shift.height)
            if side != nil {
                let scale = 0.975 + 0.025 * progress
                context.scaleBy(x: scale, y: scale)
            } else {
                context.scaleBy(x: 0.957 + 0.043 * progress, y: 0.91 + 0.09 * progress)
            }
            context.translateBy(x: -card.midX, y: -card.midY)
        }
        let bubble = NSBezierPath(roundedRect: card, xRadius: 19, yRadius: 19)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: Self.shade(0, 0.33).cgColor)
        Self.shade(0.05, 0.94).setFill()
        bubble.fill()
        context.restoreGState()
        NSGradient(starting: Self.shade(0.17, 0.60), ending: Self.shade(0.075, 0.47))?.draw(in: bubble, angle: -90)
        let edge = NSBezierPath(roundedRect: card.insetBy(dx: 0.25, dy: 0.25), xRadius: 18.75, yRadius: 18.75)
        Self.shade(1, 0.21).setStroke()
        edge.lineWidth = 0.5
        edge.stroke()

        let left = ((card.width - sentence.size().width - 28) / 2).rounded() + card.minX
        let icon = NSRect(x: left, y: card.midY - 9.5, width: 19, height: 19)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        logo.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1)
        Self.shade(1, 0.97).setFill()
        icon.fill(using: .sourceIn)
        context.endTransparencyLayer()
        sentence.draw(at: NSPoint(x: icon.maxX + 9, y: card.midY - (sentence.size().height / 2).rounded()))
        context.endTransparencyLayer()
    }
}

@MainActor
final class CaseHistoryAlertPanel: NSPanel {
    private static let shadowMargin: CGFloat = 32

    private final class Artwork: NSView {
        var card: CaseHistoryCard?
        var progress: CGFloat = 0 { didSet { needsDisplay = true } }
        var reducedMotion = false
        var side: IslandPosition?

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            bounds.fill(using: .copy)
            card?.draw(in: bounds.insetBy(dx: shadowMargin, dy: shadowMargin), progress: progress,
                       reduceMotion: reducedMotion, side: side)
        }
    }

    private let artwork = Artwork()
    private var animation: Task<Void, Never>?
    private let present: @MainActor (NSPanel) -> Void

    init(present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.present = present
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        isMovable = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // The card rises from behind the island without changing its window.
        level = .init(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        contentView = artwork
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    static func panelFrame(under island: NSRect, width: CGFloat) -> NSRect {
        NSRect(x: island.midX - width / 2, y: island.minY - CaseHistoryCard.gap - CaseHistoryCard.height,
               width: width, height: CaseHistoryCard.height).insetBy(dx: -shadowMargin, dy: -shadowMargin)
    }

    func position(under island: NSRect) {
        guard let card = artwork.card else { return }
        artwork.side = IslandScreenResolver.currentDescriptor().edge?.side
        EdgePopupCoordinator.shared.position(self, for: .caseHistory,
            fallback: Self.panelFrame(under: island, width: card.width), padding: Self.shadowMargin)
    }

    func hide() {
        animation?.cancel()
        animation = nil
        artwork.card = nil
        artwork.progress = 0
        orderOut(nil)
        EdgePopupCoordinator.shared.remove(self, for: .caseHistory)
    }

    func matchScreenshotProtection(of island: NSWindow) {
        sharingType = island.sharingType
    }

    func show(_ card: CaseHistoryCard, under islandFrame: NSRect, matching island: NSWindow,
              completion: @escaping @MainActor () -> Void) {
        hide()
        matchScreenshotProtection(of: island)
        artwork.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        artwork.card = card
        position(under: islandFrame)
        artwork.displayIfNeeded()
        present(self)
        animation = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                guard let self else { return }
                let delta = (clock.now - start).components
                let t = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
                if t >= CaseHistoryCard.duration { break }
                self.artwork.progress = CaseHistoryCard.progress(at: t)
                let end = CaseHistoryCard.enter + CaseHistoryCard.hold
                let delay = t >= CaseHistoryCard.enter && t < end ? end - t : 1.0 / 60
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            self?.hide()
            completion()
        }
    }
}
