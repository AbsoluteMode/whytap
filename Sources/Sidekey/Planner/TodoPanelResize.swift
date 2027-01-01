import AppKit

// The floating Tasks panel tracks its own grip, sharing the pointer
// geometry, cursor and drawing with the subtitle overlay.
typealias TodoResizeHandle = PanelResizeHandle
typealias TodoPanelResize = PanelResize

final class TodoResizeHint: PanelResizeHint {
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard let panel = window as? TodoFloatingPanel else { return }
        let location = event.windowNumber == panel.windowNumber ? event.locationInWindow : panel.mouseLocationOutsideOfEventStream
        panel.hoverGrip(at: location)
    }
    override func mouseExited(with event: NSEvent) {
        (window as? TodoFloatingPanel)?.hoverGrip(at: nil)
    }
}
