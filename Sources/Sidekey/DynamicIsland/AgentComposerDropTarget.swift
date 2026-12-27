import AppKit

/// The scroll view does not cover the capsule's horizontal insets.
@MainActor
final class AgentComposerDropTarget: NSView {
    var receive: (([AgentAttachmentSource]) -> Void)? {
        didSet {
            reset()
            unregisterDraggedTypes()
            if receive != nil { registerForDraggedTypes(AgentAttachmentSource.types) }
        }
    }

    private var highlighted = false {
        didSet {
            guard highlighted != oldValue else { return }
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.cornerRadius = highlighted ? bounds.height / 2 : 0
            layer?.borderWidth = highlighted ? 2 : 0
        }
    }

    func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard receive != nil, sender.draggingSourceOperationMask.contains(.copy),
              AgentAttachmentSource.accepts(sender.draggingPasteboard) else { reset(); return [] }
        highlighted = true
        return .copy
    }

    func reset() { highlighted = false }

    func accept(_ pasteboard: NSPasteboard) -> Bool {
        reset()
        guard let receive else { return false }
        let items = AgentAttachmentSource.read(pasteboard)
        guard !items.isEmpty else { return false }
        receive(items)
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { reset() }
    override func draggingEnded(_ sender: NSDraggingInfo) { reset() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        operation(sender) == .copy && accept(sender.draggingPasteboard)
    }
}

/// Let clicks, the existing context menu and file drags reach the editor
/// even when a placeholder is visible in front of it.
final class AgentComposerPlaceholder: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
