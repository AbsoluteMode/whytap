import AppKit
import Combine
import SwiftUI

/// A separate, non-activating window. A signal can update the conversation,
/// but only a deliberate click on Lumi can create this panel.
@MainActor
final class LumiPanel: NSPanel {
    private weak var controller: LumiController?
    private var observations = Set<AnyCancellable>()
    private var monitors: [Any] = []
    private var orb = CGRect.zero
    private let input = LumiTextView(frame: .zero)
    private var initialFocus = false

    init(controller: LumiController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: 396, height: 428),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Lumi"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        sharingType = .none
        appearance = NSAppearance(named: .darkAqua)
        initialFocus = controller.focusMessage == nil
        input.submit = { [weak controller] in controller?.send() }
        input.changed = { [weak controller] text in controller?.draft = text }
        let screen = IslandScreenResolver.currentDescriptor()
        let host = NSHostingView(rootView: LumiChat(controller: controller, input: input, side: screen.edge.side))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = CGRect(origin: .zero, size: frame.size)
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        reposition()
        orderFrontRegardless()
        makeKey()
        if initialFocus { focusEditor() } else { makeFirstResponder(self) }
        for name in [IslandScreenResolver.selectionDidChangeNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.reposition() }.store(in: &observations)
        }
        // Wait for the fan to release its search field and outgoing layout.
        DispatchQueue.main.async { [weak self] in
            guard let self, isVisible else { return }
            reposition()
            if initialFocus { focusEditor() }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.close() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            guard let self, isVisible else { return event }
            let point = NSEvent.mouseLocation
            if event.window !== self, !orb.contains(point), !frame.contains(point), event.window?.parent !== self {
                controller?.close()
            }
            return event
        }) { monitors.append(local) }
    }

    private func reposition() {
        let screen = IslandScreenResolver.currentDescriptor()
        orb = screen.edge.lumiOrbFrame(in: screen.visibleFrame)
        let popups = EdgePopupCoordinator.shared
        let target = LumiLayout.frame(in: screen.visibleFrame, orb: orb, side: screen.edge.side,
                                     avoiding: popups.translationFrames + popups.commandFrames)
        if frame != target { setFrame(target, display: true) }
        popups.reserveLumi(frame)
    }

    func focusEditor() {
        guard isVisible else { return }
        makeKey()
        makeFirstResponder(input)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, !input.hasMarkedText(),
           event.modifierFlags.intersection([.shift, .control, .command, .option]).isEmpty {
            controller?.close()
            return
        }
        super.sendEvent(event)
    }

    func dismiss() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        observations.removeAll()
        EdgePopupCoordinator.shared.reserveLumi(nil)
        orderOut(nil)
        contentView = nil
    }
}

@MainActor
final class LumiTextView: NSTextView {
    var submit: (() -> Void)?
    var changed: ((String) -> Void)?

    override func didChangeText() {
        super.didChangeText()
        changed?(string)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76) && !hasMarkedText() {
            if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil) }
            else if !event.isARepeat { submit?() }
            return
        }
        super.keyDown(with: event)
    }
}

struct LumiInput: NSViewRepresentable {
    let input: LumiTextView
    let draft: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.contentView.clipsToBounds = true
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.drawsBackground = false
        input.font = .systemFont(ofSize: 14)
        input.textColor = .white
        input.insertionPointColor = NSColor(red: 0.86, green: 0.77, blue: 1, alpha: 1)
        input.setAccessibilityLabel("Message")
        input.setAccessibilityPlaceholderValue("Message")
        input.textContainerInset = .zero
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.heightTracksTextView = false
        input.textContainer?.containerSize = CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.autoresizingMask = [.width]
        input.frame = CGRect(x: 0, y: 0, width: 300, height: 18)
        scroll.documentView = input
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard !input.hasMarkedText(), input.string != draft else { return }
        input.string = draft
        input.setSelectedRange(NSRange(location: draft.utf16.count, length: 0))
        input.scrollRangeToVisible(input.selectedRange())
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 1 else { return nil }
        let text = (draft + " ") as NSString
        let rect = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading],
                                     attributes: [.font: NSFont.systemFont(ofSize: 14)])
        return CGSize(width: width, height: min(96, max(18, ceil(rect.height))))
    }
}
