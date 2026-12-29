import AppKit
import SwiftUI

@MainActor
final class SidekeyQuitConfirmationController: NSWindowController, NSWindowDelegate {
    private static let contentSize = NSSize(width: 380, height: 196)

    private let onConfirmQuit: () -> Void

    init(onConfirmQuit: @escaping () -> Void) {
        self.onConfirmQuit = onConfirmQuit

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Quit Whytap"
        window.isReleasedWhenClosed = false
        SidekeyWindowChrome.configureHoverOverlayPolicy(window)
        SidekeyWindowChrome.configure(window)

        super.init(window: window)
        window.delegate = self

        window.contentViewController = NSHostingController(
            rootView: SidekeyQuitConfirmationView(
                onCancel: { [weak self] in
                    self?.close()
                },
                onConfirm: { [weak self] in
                    self?.confirmQuit()
                }
            )
        )
        window.setContentSize(Self.contentSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidekeyQuitConfirmationController only supports programmatic init.")
    }

    func show() {
        guard let window else { return }
        window.setContentSize(Self.contentSize)
        // Pin the display before ordering. Re-resolving after the window
        // becomes key can choose a different screen and create a visible jump.
        guard let openingVisibleFrame = SidekeyWindowChrome.preferredVisibleFrame(for: window) else { return }
        NSApp.activate(ignoringOtherApps: true)
        SidekeyWindowChrome.center(window, inVisibleFrame: openingVisibleFrame)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        SidekeyWindowChrome.center(window, inVisibleFrame: openingVisibleFrame)
    }

    private func confirmQuit() {
        close()
        onConfirmQuit()
    }
}

@MainActor
private struct SidekeyQuitConfirmationView: View {
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        SidekeyAuroraWindow(title: "Quit Whytap") {
            ConfirmationDialog(title: "Are you sure you want to quit Whytap?",
                               message: "Voice shortcuts, meeting notes, and the Whytap menu will stop until you open the app again.",
                               symbol: "power", width: 348) {
                EmptyView()
            } actions: {
                ConfirmationActionButton(title: "Cancel", stretch: true,
                                         hint: [.symbol("return", accessibilityLabel: "Return")], action: onCancel)
                    .keyboardShortcut(.defaultAction)
                ConfirmationActionButton(title: "Quit", destructive: true, stretch: true, action: onConfirm)
            }
            .frame(width: 380, height: 156)
            .onExitCommand(perform: onCancel)
        }
    }
}
