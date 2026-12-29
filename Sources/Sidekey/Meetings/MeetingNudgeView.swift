import SwiftUI

enum MeetingNudgeAction: Equatable {
    case takeNotes
    case reconnect
    case skip
    case timedOut
}

#if canImport(AppKit)
import AppKit

enum NudgeKey {
    case `return`
    case escape
}

struct MeetingNudgeKeyHandler: NSViewRepresentable {
    var handler: (NudgeKey) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = KeyView()
        view.handler = handler
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? KeyView)?.handler = handler
    }

    final class KeyView: NSView {
        var handler: ((NudgeKey) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 36, 76:
                handler?(.return)
            case 53:
                handler?(.escape)
            default:
                super.keyDown(with: event)
            }
        }
    }
}
#endif
