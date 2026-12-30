import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Serial AX access off the main actor. Only the retained object from this
/// inspection can be used; a fresh query never guesses an element by index.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
actor AgentMacWindow {
    typealias Op = AgentMacAccess.Operation
    private struct Target {
        let node: AXUIElement
        let role: String
        let name: String
        let identifier: String
        let value: String?
        let actions: [Op]
    }

    private let app: AgentMacAccess.App
    private let root: AXUIElement
    private var window: AXUIElement?
    private var title = ""
    private var controls: [String: Target] = [:]
    private var observedFocus: AXUIElement?
    private var issued = false

    private init(app: AgentMacAccess.App) {
        self.app = app
        self.root = AXUIElementCreateApplication(app.pid)
    }

    static func inspect(_ app: AgentMacAccess.App, match: String?, text: Bool) async throws -> AgentMacAccess.Window {
        try await AgentMacWindow(app: app).scan(match: match, text: text)
    }

    private func scan(match: String?, text: Bool) throws -> AgentMacAccess.Window {
        try Task.checkCancellation()
        AXUIElementSetMessagingTimeout(root, 0.18)
        guard let window = focusedWindow() else {
            throw AgentWorkError.issue("no_window", "No readable focused window. Check the app and Whytap’s Accessibility access.")
        }
        self.window = window
        title = string(window, kAXTitleAttribute, limit: 280)
        observedFocus = element(root, kAXFocusedUIElementAttribute)
        if let observedFocus, protected(observedFocus) { throw AgentMacAccess.protected }
        var results: [AgentMacAccess.Control] = []
        var nodes = [window]
        if let observedFocus { nodes.append(observedFocus) }
        var budget = 12_000
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        var visited = Set<AXUIElement>()
        while let node = nodes.popLast() {
            try Task.checkCancellation()
            if !visited.insert(node).inserted { continue }
            if visited.count > 450 || results.count >= 65 || budget <= 0 || ContinuousClock.now > limit {
                return .init(app: app, title: title, controls: results, truncated: true)
            }
            AXUIElementSetMessagingTimeout(node, 0.15)
            guard owned(node), !protected(node) else { continue }
            let children = read(node, kAXVisibleChildrenAttribute) as? [AXUIElement]
                ?? read(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            nodes += children.prefix(160).reversed()
            let role = string(node, kAXRoleAttribute)
            let label = name(node)
            let actions = available(node, role: role)
            var value: String?
            if text, ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox", "AXHeading", "AXLink"].contains(role) {
                value = string(node, kAXValueAttribute, limit: min(1_000, max(0, budget)))
            }
            guard !actions.isEmpty || !(value ?? "").isEmpty || role == "AXHeading" else { continue }
            if let match, !(label + " " + (value ?? "")).localizedCaseInsensitiveContains(match) { continue }
            let id = String(UUID().uuidString.prefix(12))
            // Only retain the pre-edit value to reject a stale replacement.
            let oldText = actions.contains(.setText) ? read(node, kAXValueAttribute) as? String : nil
            controls[id] = Target(node: node, role: role, name: label, identifier: string(node, kAXIdentifierAttribute),
                                  value: oldText, actions: actions)
            results.append(.init(id: id, role: role, label: label, text: value, actions: actions) { [self] action, proposed in
                try await perform(id, action, proposed)
            })
            budget -= (value?.utf8.count ?? 0) + label.utf8.count + role.utf8.count
        }
        return .init(app: app, title: title, controls: results, truncated: false)
    }

    private func perform(_ id: String, _ action: Op, _ text: String?) throws {
        try Task.checkCancellation()
        guard !issued, let target = controls[id], let window,
              let current = focusedWindow(), CFEqual(current, window),
              string(window, kAXTitleAttribute, limit: 280) == title,
              let owner = element(target.node, kAXWindowAttribute), CFEqual(owner, current),
              owned(target.node), !protected(target.node), target.actions.contains(action),
              target.role == string(target.node, kAXRoleAttribute),
              target.name == name(target.node),
              target.identifier == string(target.node, kAXIdentifierAttribute),
              available(target.node, role: target.role).contains(action),
              sameFocus(), !IsSecureEventInputEnabled() else { throw AgentMacAccess.changed }
        if action == .setText {
            guard text != nil, let old = target.value, read(target.node, kAXValueAttribute) as? String == old else {
                throw AgentMacAccess.changed
            }
        }
        guard let last = focusedWindow(), CFEqual(last, current) else { throw AgentMacAccess.changed }
        try Task.checkCancellation()
        issued = true
        let outcome: AXError
        switch action {
        case .focus:
            outcome = AXUIElementSetAttributeValue(target.node, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case .setText:
            guard let text else { throw AgentWorkError.invalid }
            outcome = AXUIElementSetAttributeValue(target.node, kAXValueAttribute as CFString, text as CFString)
        case .press, .increment, .decrement:
            let op = action == .press ? kAXPressAction : action == .increment ? kAXIncrementAction : kAXDecrementAction
            outcome = AXUIElementPerformAction(target.node, op as CFString)
        }
        guard outcome == .success else { throw AgentMacAccess.unknown }
        if action == .setText, read(target.node, kAXValueAttribute) as? String != text { throw AgentMacAccess.unknown }
        if action == .focus, read(target.node, kAXFocusedAttribute) as? Bool != true { throw AgentMacAccess.unknown }
    }

    private func focusedWindow() -> AXUIElement? {
        guard !IsSecureEventInputEnabled(), read(root, kAXFrontmostAttribute) as? Bool == true,
              let target = element(root, kAXFocusedWindowAttribute), owned(target) else { return nil }
        return target
    }

    private func sameFocus() -> Bool {
        switch (observedFocus, element(root, kAXFocusedUIElementAttribute)) {
        case (nil, nil): return true
        case let (.some(old), .some(current)): return CFEqual(old, current) && !protected(current)
        default: return false
        }
    }

    private func available(_ node: AXUIElement, role: String) -> [Op] {
        guard app.bundle != "com.apple.systempreferences", read(node, kAXEnabledAttribute) as? Bool != false else { return [] }
        var result = [Op]()
        var raw: CFArray?
        if AXUIElementCopyActionNames(node, &raw) == .success, let names = raw as? [String] {
            if names.contains(kAXPressAction) { result.append(.press) }
            if names.contains(kAXIncrementAction) { result.append(.increment) }
            if names.contains(kAXDecrementAction) { result.append(.decrement) }
        }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            if settable(node, kAXFocusedAttribute) { result.append(.focus) }
            if settable(node, kAXValueAttribute), let old = read(node, kAXValueAttribute) as? String,
               old.utf8.count <= 8_192 { result.append(.setText) }
        }
        return result
    }

    private func protected(_ node: AXUIElement) -> Bool {
        string(node, kAXSubroleAttribute) == kAXSecureTextFieldSubrole ||
        string(node, kAXRoleAttribute) == "AXSecureTextField" || read(node, "AXProtectedContent") as? Bool == true
    }

    private func owned(_ node: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(node, &pid) == .success && pid == app.pid
    }

    private func name(_ node: AXUIElement) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            let label = string(node, attribute)
            if !label.isEmpty { return label }
        }
        return ""
    }

    private func settable(_ node: AXUIElement, _ attribute: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(node, attribute as CFString, &result) == .success && result.boolValue
    }

    private func read(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success ? value : nil
    }

    private func string(_ node: AXUIElement, _ attribute: String, limit: Int = 180) -> String {
        guard let value = read(node, attribute) as? String else { return "" }
        return String(value.prefix(limit))
    }

    private func element(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = read(node, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
