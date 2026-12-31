import AppKit
import Combine
import QuartzCore
import SwiftUI

/// The collapsed badge and its expanded explanation share a fixed icon.
@MainActor
final class SecureInputHolderModel: ObservableObject {
    @Published var badge: SecureInputHolderBadge?
    /// Full strength right after a blocked attempt; dimmed otherwise.
    @Published var emphasized = false
    @Published var hovered = false
    @Published var trailingIcon = false
    @Published var edgeSide: IslandPosition = .right
    @Published var blockedAttempt = 0
    /// The island's compact height, so the pill matches it.
    @Published var height: CGFloat = 32
    /// Taller than `height` when the hover label wraps.
    @Published var pillHeight: CGFloat = 32
    /// Set when the label does not fit on one line beside the island: it
    /// wraps at this width instead of running off the screen.
    @Published var wrapWidth: CGFloat?
}

enum SecureInputHolderMetrics {
    static let iconSide: CGFloat = 20
    static let labelSpacing: CGFloat = 8
    static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    static func horizontalPadding(height: CGFloat) -> CGFloat { (height - iconSide) / 2 }

    static let wrappedVerticalPadding: CGFloat = 7
    static let minimumWrapWidth: CGFloat = 80

    /// A circle when collapsed; on hover it grows away from its icon to fit the label.
    static func pillWidth(label: String?, height: CGFloat) -> CGFloat {
        guard let label else { return height }
        return height + labelSpacing + singleLineWidth(label)
    }

    static func singleLineWidth(_ label: String) -> CGFloat {
        (label as NSString).size(withAttributes: [.font: labelFont]).width.rounded(.up) + 2
    }

    struct Layout: Equatable {
        var size: CGSize
        /// Nil: one line. Otherwise the label wraps at this width.
        var wrapWidth: CGFloat?
    }

    /// The pill for a label within `maxWidth` (from the pill's left edge to
    /// the screen margin): one line when it fits, otherwise the label wraps
    /// and the pill grows downward, so the whole text stays readable.
    // WHY: .project-docs/decisions/2026-11-26-hotkey-interceptor-taps.md
    static func layout(label: String?, height: CGFloat, maxWidth: CGFloat) -> Layout {
        let oneLine = pillWidth(label: label, height: height)
        guard let label, oneLine > maxWidth else { return Layout(size: CGSize(width: oneLine, height: height)) }
        let wrap = max(minimumWrapWidth, maxWidth - height - labelSpacing).rounded(.down)
        let text = (label as NSString).boundingRect(
            with: CGSize(width: wrap, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: labelFont]).height.rounded(.up)
        let pillHeight = max(height, text + 2 * wrappedVerticalPadding)
        return Layout(size: CGSize(width: height + labelSpacing + wrap, height: pillHeight), wrapWidth: wrap)
    }
}

struct SecureInputHolderView: View {
    @ObservedObject var model: SecureInputHolderModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack(alignment: .leading) {
            if let badge = model.badge {
                pill(badge)
                    .transition(EdgeSurfacePhase.transition(from: model.edgeSide, reduced: reduced))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: model.badge)
        .ignoresSafeArea()
    }

    private func pill(_ badge: SecureInputHolderBadge) -> some View {
        HStack(spacing: SecureInputHolderMetrics.labelSpacing) {
            if !model.trailingIcon { badgeIcon(badge) }
            if model.hovered {
                label(badge.label)
                    .font(Font(SecureInputHolderMetrics.labelFont))
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }
            if model.trailingIcon { badgeIcon(badge) }
        }
        .padding(.horizontal, SecureInputHolderMetrics.horizontalPadding(height: model.height))
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: model.pillHeight)
        .background {
            EdgePanelSurface(radius: model.height / 2, capsule: model.pillHeight == model.height)
        }
        .opacity(model.emphasized || model.hovered ? 1 : 0.7)
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: model.hovered)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: model.emphasized)
        .onHover { model.hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.label)
    }

    private func badgeIcon(_ badge: SecureInputHolderBadge) -> some View {
        icon(badge).frame(width: SecureInputHolderMetrics.iconSide, height: SecureInputHolderMetrics.iconSide)
            // Only the mark shakes in Edge. Keep the hover target in place.
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: model.blockedAttempt) { view, shift in
                view.offset(x: reduced ? 0 : shift)
            } keyframes: { _ in
                CubicKeyframe(-2.5, duration: 0.045)
                CubicKeyframe(2.5, duration: 0.07)
                CubicKeyframe(-1.5, duration: 0.06)
                CubicKeyframe(1, duration: 0.055)
                CubicKeyframe(0, duration: 0.055)
            }
            .frame(height: model.height)
            .frame(height: model.pillHeight, alignment: model.edgeSide == .top ? .top :
                model.edgeSide == .bottom ? .bottom : .center)
    }

    @ViewBuilder
    private func label(_ text: String) -> some View {
        if let width = model.wrapWidth {
            Text(text)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width, alignment: .leading)
        } else {
            Text(text).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder
    private func icon(_ badge: SecureInputHolderBadge) -> some View {
        if let app = badge.app, let image = NSRunningApplication(processIdentifier: app.pid)?.icon {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: badge.fallbackSymbol)
                .resizable().scaledToFit()
                .foregroundStyle(.white)
                .padding(2)
        }
    }
}

/// A non-activating badge with the Secure Input holder's logo next to Edge. It never takes focus. The window is exactly the
/// pill, so it never swallows a menu-bar click beside it (a window that
/// accepts the mouse eats clicks where its content does not hit-test).
// WHY: .project-docs/decisions/2026-11-26-secure-input-holder.md
@MainActor
final class SecureInputHolderPanel: NSPanel, HotkeyBlockerBadgeSurface {
    /// Created on the first badge, so launching Whytap makes no window.
    private static var instance: SecureInputHolderPanel?
    static var shared: SecureInputHolderPanel {
        if let instance { return instance }
        let panel = SecureInputHolderPanel()
        instance = panel
        return panel
    }

    /// The Settings switch, applied to a badge already on screen, exactly as
    /// `IslandPanel` applies it.
    static func setScreenshotProtectionEnabled(_ enabled: Bool) {
        instance?.sharingType = enabled ? .none : .readOnly
    }

    /// How long a shaken badge stays at full strength (or at all, when the
    /// holder is not stuck in the background) before it fades.
    static let emphasisDuration: TimeInterval = 2.8

    private let model = SecureInputHolderModel()
    private var persistent = false
    private var fadeWork: DispatchWorkItem?
    private var hoverObservation: AnyCancellable?

    private init() {
        let screen = IslandScreenResolver.currentDescriptor()
        let frame = Self.frame(on: screen, width: Self.islandHeight(on: screen))
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false; backgroundColor = .clear; hasShadow = false; isMovable = false
        hidesOnDeactivate = false; isFloatingPanel = true; ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        level = .screenSaver
        let host = NSHostingView(rootView: SecureInputHolderView(model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        hoverObservation = model.$hovered.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.reposition() }
        }
        // Follow the island to another display or after a disconnect, as
        // the Notify panel does.
        for name in [IslandScreenCache.didRefreshNotification, IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(screenDidChange), name: name, object: nil)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    var isShowing: Bool { model.badge != nil }

    /// Called when a shaken, non-persistent badge fades on its own, so the
    /// badge stack can bring back the badge it covered.
    var onSelfDismiss: (() -> Void)?

    @objc private func screenDidChange() {
        guard model.badge != nil else { return }
        reposition()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    static func islandHeight(on screen: IslandScreenDescriptor) -> CGFloat {
        max(24, IslandFrameLayout.islandFrame(on: screen).height)
    }

    static func frame(on screen: IslandScreenDescriptor, width: CGFloat) -> NSRect {
        let size = CGSize(width: min(width, availableWidth(on: screen)), height: islandHeight(on: screen))
        return EdgePopupLayout(anchor: screen.edge).place(size, in: screen.visibleFrame)
    }

    static func availableWidth(on screen: IslandScreenDescriptor) -> CGFloat {
        let edge = screen.edge
        let height = islandHeight(on: screen)
        let area = screen.visibleFrame
        var available = area.width - 20
        if edge.side.horizontal {
            let x = edge.orbCenter(in: area).x
            let along = edge.opensRight ? area.maxX - x : x - area.minX
            available = min(available, along + height / 2 - 10)
        }
        return max(height, min(340, available))
    }

    // MARK: SecureInputHolderPresenting

    func present(_ badge: SecureInputHolderBadge, shake: Bool, persistent: Bool) {
        self.persistent = persistent
        sharingType = PrivacyPreferences.shared.screenshotProtectionEnabled ? .none : .readOnly
        model.badge = badge
        reposition()
        ignoresMouseEvents = false
        orderFrontRegardless()
        fadeWork?.cancel()
        guard shake else {
            model.emphasized = false
            return
        }
        model.emphasized = true
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { model.blockedAttempt &+= 1 }
        let work = DispatchWorkItem { [weak self] in self?.endEmphasis() }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.emphasisDuration, execute: work)
    }

    func dismiss() {
        fadeWork?.cancel()
        fadeWork = nil
        persistent = false
        model.badge = nil
        model.emphasized = false
        model.hovered = false
        ignoresMouseEvents = true
        // Let the fade play before the window leaves.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.model.badge == nil else { return }
            self.orderOut(nil)
            EdgePopupCoordinator.shared.remove(self, for: .inputBlocker)
        }
    }

    private func endEmphasis() {
        if model.hovered {
            // Keep it while the label is being read.
            let work = DispatchWorkItem { [weak self] in self?.endEmphasis() }
            fadeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
            return
        }
        if persistent {
            model.emphasized = false
        } else {
            dismiss()
            onSelfDismiss?()
        }
    }

    private func reposition() {
        guard let badge = model.badge else { return }
        let screen = IslandScreenResolver.currentDescriptor()
        let height = Self.islandHeight(on: screen)
        model.edgeSide = screen.edge.side
        model.height = height
        model.trailingIcon = !screen.edge.opensRight
        let width = Self.availableWidth(on: screen)
        let expanded = SecureInputHolderMetrics.layout(label: badge.label, height: height, maxWidth: width)
        let layout = model.hovered ? expanded : SecureInputHolderMetrics.layout(label: nil, height: height, maxWidth: width)
        model.pillHeight = layout.size.height
        model.wrapWidth = layout.wrapWidth
        EdgePopupCoordinator.shared.position(self, for: .inputBlocker,
            size: layout.size, expandedSize: expanded.size, iconWidth: height)
    }
}
