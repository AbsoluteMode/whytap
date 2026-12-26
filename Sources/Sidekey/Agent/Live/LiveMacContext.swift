import CoreGraphics
import Foundation
import WhytapCaseKit

/// Only an explicit "Use Mac" session owns this capability. Control handles
/// expire after each action. Text the user may need on another page lasts
/// until the end of this share and never uses the general pasteboard.
// WHY: .project-docs/decisions/2026-12-26-live-mac.md
@MainActor
final class LiveMacContext {
    let display: CGDirectDisplayID
    private(set) var closed = false
    private var values: [String: String] = [:]
    private var order: [String] = []
    private(set) var shown: LiveScreenFrame?
    private var recent = [AgentFields]()

    /// Only record a frame that became part of the outbound model request.
    func present(_ frame: LiveScreenFrame) {
        if !closed, frame.source.display == display { shown = frame }
    }

    /// Labels and values originate in another app. Return hints only as
    /// untrusted tool data, never as part of the system instructions.
    var references: [AppControlValue] { recent.map { .object($0) } }

    init(display: CGDirectDisplayID) { self.display = display }

    func remember(_ window: AgentMacAccess.Window) {
        guard !closed else { return }
        for control in window.controls {
            guard let text = control.text, !text.isEmpty, text.utf8.count <= 8192,
                  !control.truncated, values[control.id] == nil else { continue }
            values[control.id] = text
            order.append(control.id)
            let hint = String((control.label.isEmpty ? text : control.label).prefix(64))
            recent.append(["from_id": .string(control.id), "label": .string(hint), "app": .string(window.app.name)])
        }
        if recent.count > 24 { recent.removeFirst(recent.count - 24) }
        while order.count > 256 { values.removeValue(forKey: order.removeFirst()) }
    }

    func text(_ id: String) throws -> String {
        guard !closed, let value = values[id] else {
            throw AgentWorkError.issue("missing_value", "That text was not read in this share or was shortened. Read the original field again.")
        }
        return value
    }

    func close() {
        closed = true
        shown = nil
        recent.removeAll()
        values.removeAll()
        order.removeAll()
    }
}
