import AppKit
import Combine
import SwiftUI

/// The "Copied" toast follows Edge and stays centered in Notch.
@MainActor
final class CopiedToastPanel: NSPanel {
    static let panelSize = NSSize(width: 130, height: 44)
    /// Keep the toast above the Dock.
    static let windowLevel: NSWindow.Level = .statusBar

    private let controller: CopiedToastController
    private lazy var host = NSHostingView(rootView: CopiedToastView(
        controller: controller, side: IslandScreenResolver.currentDescriptor().edge?.side))
    private var cancellables = Set<AnyCancellable>()

    init(controller: CopiedToastController) {
        self.controller = controller

        let initialFrame = Self.centeredFrame(
            on: IslandScreenResolver.currentVisibleFrame()
        )
        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        // Toast must beat the Dock too — it appears centered on screen
        // but can overlap the dock zone on small displays. Matches the
        // other two history panels' window level and orders front on
        // every show, so the tie-break with the strip / expanded panel
        // resolves in the toast's favour.
        self.level = Self.windowLevel
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        // Toast is purely visual — must NOT swallow clicks. Without
        // this the user clicking-through the toast (e.g. trying to
        // click the strip behind it) hits the toast first and nothing
        // would happen.
        self.ignoresMouseEvents = true
        self.isMovable = false
        self.hidesOnDeactivate = false

        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: initialFrame.size)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentView = host

        controller.$isVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.applyVisibility(visible: visible)
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: IslandScreenResolver.selectionDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    @objc private func handleScreenChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshFrame()
        }
    }

    private func refreshFrame() {
        let screen = IslandScreenResolver.currentDescriptor()
        if host.rootView.side != screen.edge?.side { host.rootView.side = screen.edge?.side }
        guard controller.isVisible else { return }
        EdgePopupCoordinator.shared.position(self, for: .copied, fallback: Self.centeredFrame(on: screen.visibleFrame))
    }

    static func centeredFrame(on visible: NSRect) -> NSRect {
        let size = panelSize
        let originX = visible.midX - size.width / 2
        let originY = visible.midY - size.height / 2
        return NSRect(x: originX, y: originY, width: size.width, height: size.height)
    }

    private func applyVisibility(visible: Bool) {
        if visible {
            refreshFrame()
            orderFrontRegardless()
        } else {
            // SwiftUI handles its own fade-out. Schedule the
            // `orderOut` slightly after the SwiftUI fade-out window so
            // the pixels disappear AFTER the animation completes.
            let delay = host.rootView.side == nil ? 0.30 : 0.15
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard !self.controller.isVisible else { return }
                self.orderOut(nil)
                EdgePopupCoordinator.shared.remove(self, for: .copied)
            }
        }
    }
}

/// SwiftUI body for the toast — a dark-glass pill with the word
/// "Copied" + a checkmark, animating its opacity off
/// `controller.isVisible`.
struct CopiedToastView: View {
    @ObservedObject var controller: CopiedToastController
    var side: IslandPosition?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let size = CopiedToastPanel.panelSize
        if let side {
            label
                .frame(width: size.width, height: size.height)
                .background { EdgePanelSurface(radius: 15) }
                .modifier(EdgeSurfacePhase(side: side, progress: controller.isVisible ? 1 : 0))
                .animation(reduced ? nil : (controller.isVisible ? EdgeSurfacePhase.arrival : EdgeSurfacePhase.departure),
                           value: controller.isVisible)
        } else {
            DarkGlassCard(width: size.width, height: size.height, cornerRadius: 22) { label }
                .opacity(controller.isVisible ? 1 : 0)
                .scaleEffect(controller.isVisible || reduced ? 1.0 : 0.92)
                .animation(reduced ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: controller.isVisible)
        }
    }

    private var label: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(side == nil ? .white.opacity(0.92) : Color(red: 0.50, green: 0.93, blue: 0.76))
            Text("Copied")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}
