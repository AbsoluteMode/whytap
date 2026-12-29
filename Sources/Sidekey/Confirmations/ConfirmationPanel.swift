import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Keep the caller's native button order, return values and accessory view.
/// Only this panel can answer its question. No global monitor is installed.
@MainActor
final class ConfirmationPanel: NSPanel {
    private let alert: NSAlert
    private let symbol: String
    private let cancelIndex: Int
    private(set) var response: NSApplication.ModalResponse?

    override var canBecomeKey: Bool { true }

    init(_ alert: NSAlert, symbol: String = "questionmark.circle", cancelIndex: Int = 0) {
        if alert.buttons.isEmpty { alert.addButton(withTitle: "OK") }
        self.alert = alert
        self.symbol = symbol
        self.cancelIndex = cancelIndex
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        title = alert.messageText
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        isMovableByWindowBackground = false
        let host = NSHostingView(rootView: dialog)
        contentView = host
        setContentSize(host.fittingSize)
        initialFirstResponder = alert.accessoryView
    }

    private var dialog: ConfirmationAlertBody {
        ConfirmationAlertBody(alert: alert, symbol: symbol, cancelIndex: cancelIndex) { [weak self] index in
            self?.choose(index)
        }
    }

    func enableButton(at index: Int) {
        guard response == nil, alert.buttons.indices.contains(index) else { return }
        alert.buttons[index].isEnabled = true
        (contentView as? NSHostingView<ConfirmationAlertBody>)?.rootView = dialog
    }

    func choose(_ index: Int) {
        guard response == nil, alert.buttons.indices.contains(index),
              alert.buttons[index].isEnabled else { return }
        let code = NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
        response = code
        if let parent = sheetParent {
            parent.endSheet(self, returnCode: code)
        } else if NSApp.modalWindow === self {
            NSApp.stopModal(withCode: code)
        }
    }

    override func cancelOperation(_ sender: Any?) { choose(cancelIndex) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.option, .command, .control, .shift]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_Escape:
                if !event.isARepeat { choose(cancelIndex) }
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                // The first action is deliberately Cancel for deletion and
                // link assignment, even when another control has focus.
                if !event.isARepeat, !alert.buttons[0].hasDestructiveAction { choose(0) }
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @discardableResult
    func run() -> NSApplication.ModalResponse {
        center()
        defer { orderOut(nil) }
        return NSApp.runModal(for: self)
    }

    func present(in parent: NSWindow?) async -> NSApplication.ModalResponse {
        guard let parent else { return run() }
        return await parent.beginSheet(self)
    }
}

private struct ConfirmationAlertBody: View {
    let alert: NSAlert
    let symbol: String
    let cancelIndex: Int
    let choose: (Int) -> Void

    var body: some View {
        ConfirmationDialog(title: alert.messageText, message: alert.informativeText, symbol: symbol) {
            if let accessory = alert.accessoryView {
                // Reuse the NSSecureTextField. The recovery code stays out
                // of SwiftUI state and the ordinary text editing path.
                NativeAccessory(view: accessory).frame(height: 26)
            }
        } actions: {
            ForEach(alert.buttons.indices, id: \.self) { index in
                let button = alert.buttons[index]
                ConfirmationActionButton(title: button.title, destructive: button.hasDestructiveAction,
                                         isEnabled: button.isEnabled, stretch: true,
                                         hint: hint(index)) { choose(index) }
            }
        }
    }

    private func hint(_ index: Int) -> [KeycapContent] {
        if index == 0, !alert.buttons[0].hasDestructiveAction { return [.symbol("return", accessibilityLabel: "Return")] }
        return index == cancelIndex ? [.text("Esc")] : []
    }
}

private struct NativeAccessory: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 332, height: 26))
        container.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
