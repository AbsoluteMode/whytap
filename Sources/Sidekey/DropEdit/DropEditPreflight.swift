import Foundation

/// One ordinary Drop. A missing AX response may recover while the clipboard
/// settles. Only an empty field proves unchanged contents without reading a
/// draft. Keep the original element, never search for a replacement at paste.
@MainActor
final class DropEditPreflight {
    typealias Recipient = AutoPasteEngine.RememberedTarget

    struct Anchor {
        let focused: () -> Bool
        let empty: () -> Bool
        let editor: () -> DropEditTarget.Field?
    }

    private let recipient: Recipient
    private let text: String
    private let continuation: DropEditTarget.Continuation?
    private let trace: DropEditDiagnostics
    private var pending: Anchor?
    private(set) var target: DropEditTarget?
    var needsRecheck: Bool { pending != nil }

    init(recipient: Recipient, text: String, continuation: DropEditTarget.Continuation?,
         trace: DropEditDiagnostics) {
        self.recipient = recipient
        self.text = text
        self.continuation = continuation
        self.trace = trace
    }

    func capture(_ initial: DropEditTarget.Field?) {
        guard var field = initial else { return }
        var unavailable: (() -> Void)?
        if let anchor = field.anchor {
            unavailable = { self.prepare(anchor) }
            field.anchor = nil
        }
        target = DropEditTarget(recipient: recipient, field: field, text: text,
                                continuation: continuation, unavailable: unavailable)
        if target == nil { trace.missedCapture(.range) }
        target?.offerDiagnostics = trace
    }

    func prepare(_ anchor: Anchor?) {
        guard let anchor, !Task.isCancelled, !text.isEmpty, text.utf16.count <= 32_000,
              anchor.focused(), anchor.empty() else { return }
        pending = anchor
    }

    func beforePaste(to current: Recipient) {
        guard let anchor = pending else { return }
        pending = nil
        guard current == recipient, !Task.isCancelled, anchor.focused(), anchor.empty(),
              let field = anchor.editor(),
              var recovered = DropEditTarget(recipient: recipient, field: field, text: text,
                                             continuation: continuation, requireEmpty: true),
              anchor.focused(), anchor.empty(), !Task.isCancelled else { return }
        recovered.offerDiagnostics = trace
        target = recovered
    }
}
