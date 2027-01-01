import AppKit
import SwiftUI

/// The selected model can resize or disable its own button. Keep that layout
/// change and the return of keyboard focus out of AppKit's closing transaction.
@MainActor
final class FeatureModelPopover: NSObject, NSPopoverDelegate {
    private weak var anchor: NSView?
    private(set) var popover: NSPopover?
    private var pending: (() -> Void)?

    func toggle<Content: View>(content: () -> Content) {
        if let popover {
            popover.performClose(nil)
            return
        }
        guard let anchor, anchor.window?.isVisible == true, !anchor.visibleRect.isEmpty else { return }
        let host = NSHostingController(rootView: content())
        host.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = host
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        if !popover.isShown { self.popover = nil }
    }

    func dismiss(then action: @escaping () -> Void) {
        guard let popover, pending == nil else { return }
        pending = action
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover, notification.object as? NSPopover === popover else { return }
        self.popover = nil
        guard let action = pending else { return } // Click elsewhere keeps its new focus.
        pending = nil
        DispatchQueue.main.async { action() }
    }

    struct Anchor: NSViewRepresentable {
        let picker: FeatureModelPopover

        func makeCoordinator() -> FeatureModelPopover { picker }

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            picker.anchor = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}

        static func dismantleNSView(_ view: NSView, coordinator: FeatureModelPopover) {
            guard coordinator.anchor === view else { return }
            coordinator.anchor = nil
            coordinator.popover?.close()
        }
    }
}
