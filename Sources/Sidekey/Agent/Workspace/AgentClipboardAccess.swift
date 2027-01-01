import AppKit
import WhytapCaseKit

/// The live clipboard is a single explicit, generation-bound read. It is
/// independent of History (which may be disabled or lag behind a new copy).
/// Only ask the pasteboard owner for the requested representation.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
@MainActor
struct AgentClipboardAccess {
    let board: NSPasteboard
    let generation: Int
    private let suppressed: @MainActor () -> Bool

    init(_ board: NSPasteboard, suppressed: @escaping @MainActor () -> Bool = { ClipboardSuppression.shared.isSuppressed }) {
        self.board = board
        generation = board.changeCount
        self.suppressed = suppressed
    }

    private func check() throws {
        guard !suppressed() else { throw AgentWorkError.busy }
        guard board.changeCount == generation else {
            throw AgentWorkError.issue("clipboard_changed", "A different item was copied. Ask before reading the new item.")
        }
        guard ClipboardWatcher.exclusionMarkers(in: board).isEmpty else {
            throw AgentWorkError.issue("clipboard_protected", "A private, temporary or remote clipboard item cannot be read. Do not try another tool.")
        }
    }

    func read(_ turn: AgentWorkTurn, args: AgentFields) async throws -> AgentWorkResult {
        try turn.validate()
        let kind = try args.choice("kind", ["image", "text"])
        try args.check(kind == "text" ? ["kind"] : ["kind", "read"])
        let mode = try args.choice("read", ["none", "text", "image"], default: "text")
        try check()
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first else {
            throw AgentWorkError.issue("clipboard_item", "A single local clipboard item is required.")
        }
        let result: AgentWorkResult
        if kind == "image" {
            let types: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]
            guard let type = item.availableType(from: types), let data = item.data(forType: type) else {
                throw AgentWorkError.issue("no_image", "No image bytes on the current clipboard. No other source was read.")
            }
            try check()
            let source = try await AgentHistoryAccess.decodeImage(data)
            try turn.validate()
            try check()
            result = try await turn.inspect(AgentWorkTurn.newShot(source), read: mode, offset: 0, command: .clipboardRead)
        } else {
            guard !item.types.contains(.fileURL), let text = item.string(forType: .string) else {
                throw AgentWorkError.issue("no_text", "No plain text on the current clipboard.")
            }
            try check()
            result = try turn.createDraft(text)
        }
        turn.store.references["clipboard"] = turn.store.current
        var response = result
        response.data["source"] = .string("clipboard")
        response.performed = false
        return response
    }
}

extension AgentWorkTurn {
    /// Anchor the board before approval. Neither a denied read nor an
    /// intervening copy can grant access to the next clipboard value.
    func approval(_ command: AgentWorkCommand, input: [String: Any]) -> [String: Any] {
        var details = input
        switch command {
        case .clipboardRead:
            pendingClipboard = store.ports.clipboard().map { AgentClipboardAccess($0) }
            details["Access"] = "One current clipboard item for your selected Agent model"
        case .macInspect, .macAction:
            pendingMac = store.ports.mac?.front()
            if let app = pendingMac {
                details["Application"] = app.name + " (" + app.bundle + ")"
            }
            if command == .macAction, let macReview {
                for (key, value) in macReview { details[key] = value }
            }
            if command == .macAction, let window, window.app == pendingMac,
               let element = window.controls.first(where: { $0.id == input["id"] as? String }) {
                details["Window"] = window.title
                details["Control"] = element.role + " " + element.label
                details["id"] = nil
            } else if command == .macInspect {
                details["Access"] = (input["text"] as? Bool == true)
                    ? "Window controls and visible text for your selected Agent model"
                    : "Window controls for your selected Agent model"
            }
        case .historyRead, .historySearch:
            details["Access"] = "Saved History for your selected Agent model"
        case .draftCopy, .translate, .meetingSave:
            if let id = input["id"] as? String, let item = store.drafts.first(where: { $0.id == id }),
               item.revision == input["revision"] as? Int {
                details["Draft"] = item.text
                if command == .meetingSave { details["Meeting"] = item.meeting?.title }
            }
        default: break
        }
        return details
    }
}
