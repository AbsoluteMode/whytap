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
        let rect: CGRect?
        /// A Chromium page. Type into it, do not write its attributes.
        var typed = false
    }

    private let app: AgentMacAccess.App
    private let root: AXUIElement
    private var window: AXUIElement?
    private var title = ""
    private var display: CGRect?
    private var windowFrame: CGRect?
    private var documentAtInspection: String?
    private var controls: [String: Target] = [:]
    private var observedFocus: AXUIElement?
    private var focusedValue: String?
    private var focusedEditor: LiveMacIntent.Editor?
    private var selection: NSRange?
    private var issued = false
    private let inspectedAt = ProcessInfo.processInfo.systemUptime
    private struct Click {
        let point: CGPoint
        let top: LiveMacPointer.Target
        let element: AXUIElement
        let control: LiveMacPointer.Control
        let container: AXUIElement
        let containerRect: CGRect?
        let passiveFocus: AXUIElement?
    }
    private var boundClick: Click?
    private var observedControl: (node: AXUIElement, role: String, before: LiveMacFeedback.State)?
    private var editing: String?
    private var scanNode: AXUIElement?
    private var scanValues: [String: CFTypeRef] = [:]

    private init(app: AgentMacAccess.App) {
        self.app = app
        self.root = AXUIElementCreateApplication(app.pid)
    }

    static func inspect(_ app: AgentMacAccess.App, match: String?, text: Bool,
                        display: CGRect? = nil) async throws -> AgentMacAccess.Window {
        try await AgentMacWindow(app: app).load(match: match, text: text, display: display)
    }

    private func load(match: String?, text: Bool, display: CGRect?) async throws -> AgentMacAccess.Window {
        var view = try scan(match: match, text: text, display: display)
        // Some browsers publish their AX tree a little after the first
        // query. Retry an empty, unfiltered read in the same window only.
        guard display != nil, match == nil else { return view }
        for delay in [100, 240, 460] where view.controls.isEmpty && !view.truncated {
            try await Task.sleep(for: .milliseconds(delay))
            guard let window, let current = focusedWindow(), CFEqual(window, current), unchanged(current) else {
                throw AgentMacAccess.changed
            }
            view = try scan(match: nil, text: text, display: display)
        }
        return view
    }

    /// Bind the window and focus to the outgoing view. This deliberately
    /// stops before walking the controls on the page.
    static func pointerWindow(_ app: AgentMacAccess.App, display: CGRect) async throws -> AgentMacAccess.Window {
        try await AgentMacWindow(app: app).scan(match: nil, text: false, display: display, pointerOnly: true)
    }

    /// Words on view, without fields, controls or handles. Runs while the
    /// user waits, so it stops early and returns what it has.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    static func page(_ app: AgentMacAccess.App, display: CGRect) async throws -> AgentMacAccess.Page {
        try await AgentMacWindow(app: app).visibleText(display)
    }

    private func visibleText(_ display: CGRect) throws -> AgentMacAccess.Page {
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = focusedWindow(), let frame = frame(window), display.intersects(frame) else { throw AgentMacAccess.changed }
        self.window = window
        self.display = display
        windowFrame = frame
        var lines = [String]()
        try visitVisibleText(in: window) { _, line in
            let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty, words != lines.last { lines.append(String(words.prefix(4000))) }
        }
        guard let last = focusedWindow(), CFEqual(window, last) else { throw AgentMacAccess.changed }
        return .init(app: app, title: string(window, kAXTitleAttribute, limit: 280),
                     text: AgentMacAccess.Page.shortened(lines.joined(separator: "\n")))
    }

    private func visitVisibleText(in window: AXUIElement, _ visit: (AXUIElement, String) -> Void) throws {
        var nodes = [window], visited = Set<AXUIElement>()
        let limit = ContinuousClock.now.advanced(by: .milliseconds(500))
        while let node = nodes.popLast(), visited.count < 1500, ContinuousClock.now < limit {
            try Task.checkCancellation()
            guard visited.insert(node).inserted, owned(node) else { continue }
            AXUIElementSetMessagingTimeout(node, 0.1)
            defer { scanNode = nil; scanValues.removeAll(keepingCapacity: true) }
            preload(node, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXHidden", kAXPositionAttribute,
                           kAXSizeAttribute, kAXVisibleChildrenAttribute, kAXValueAttribute])
            let role = string(node, kAXRoleAttribute)
            // A field holds the user's own draft. It was not asked for.
            guard !protected(node), ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { continue }
            if role == kAXStaticTextRole {
                guard visible(node), let line = read(node, kAXValueAttribute) as? String else { continue }
                visit(node, line)
                continue
            }
            let children = read(node, kAXVisibleChildrenAttribute) as? [AXUIElement]
                ?? read(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            nodes += children.prefix(400).reversed()
        }
    }

    // WHY: .project-docs/decisions/2026-12-29-live-conversational-review.md
    /// An empty composer by itself says nothing about a submission. Look
    /// for the exact text outside it in the original window and document.
    private func submittedTextLocation(_ text: String) throws -> CGPoint? {
        let expected = LiveMacTyping.plain(text)
        guard issued, !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let window, let field = controls["caret"], let original = field.value,
              LiveMacTyping.plain(original).isEmpty || LiveMacTyping.plain(original) == expected else { return nil }
        func clearedEditor() -> CGRect? {
            guard holds(field), windowChange(window) == nil, visible(field.node),
                  let now = read(field.node, kAXValueAttribute) as? String,
                  LiveMacTyping.plain(now).isEmpty else { return nil }
            return frame(field.node)
        }
        guard let editor = clearedEditor() else { return nil }
        var location: CGPoint?
        try visitVisibleText(in: window) { node, line in
            guard LiveMacTyping.plain(line) == expected,
                  let rect = frame(node), !rect.intersects(editor) else { return }
            location = CGPoint(x: rect.midX, y: rect.midY)
        }
        return clearedEditor() == editor ? location : nil
    }

    private func scan(match: String?, text: Bool, display: CGRect?, pointerOnly: Bool = false,
                      afterMiss: Bool = false) throws -> AgentMacAccess.Window {
        try Task.checkCancellation()
        AXUIElementSetMessagingTimeout(root, 0.18)
        guard let window = focusedWindow() else {
            throw AgentWorkError.issue("no_window", "No readable focused window. No input was issued. Try another available UI for the same goal. This does not establish a permission failure.")
        }
        self.window = window
        if let display {
            guard let frame = frame(window), display.intersects(frame) else {
                throw AgentWorkError.issue("wrong_display", "Move the requested window onto the shared display.")
            }
            self.display = display
            windowFrame = frame
            documentAtInspection = document(window)
        }
        title = string(window, kAXTitleAttribute, limit: 280)
        observedFocus = focusedElement()
        focusedValue = nil
        focusedEditor = nil
        selection = nil
        if let observedFocus, protected(observedFocus) { throw AgentMacAccess.protected }
        if display != nil, let focus = observedFocus, owned(focus),
           [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(string(focus, kAXRoleAttribute)),
           let value = read(focus, kAXValueAttribute) as? String, value.utf8.count <= 8192 {
            focusedValue = value
            focusedEditor = editorIdentity(focus)
            selection = selectedRange(focus)
        }
        if pointerOnly {
            // Capture the editable target together with the frame. A later
            // text_pc cannot silently follow a different selection or field.
            if let focus = observedFocus, let value = focusedValue, visible(focus) {
                let role = string(focus, kAXRoleAttribute)
                let actions = available(focus, role: role)
                let typed = isChromiumPage(focus)
                if actions.contains(.insert) || actions.contains(.setText) || typed {
                    controls["caret"] = Target(node: focus, role: role, name: name(focus),
                        identifier: string(focus, kAXIdentifierAttribute), value: value, actions: actions, rect: frame(focus),
                        typed: typed)
                }
            }
            return try result([], partial: false)
        }
        var results: [AgentMacAccess.Control] = []
        var nodes = [(window, false)]
        if let observedFocus { nodes.append((observedFocus, false)) }
        var budget = 12_000
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        var visited = Set<AXUIElement>()
        while let (node, inPage) = nodes.popLast() {
            try Task.checkCancellation()
            if !visited.insert(node).inserted { continue }
            if visited.count > 450 || results.count >= 65 || budget <= 0 || ContinuousClock.now > limit {
                return try result(results, partial: true)
            }
            AXUIElementSetMessagingTimeout(node, 0.15)
            guard owned(node) else { continue }
            defer { scanNode = nil; scanValues.removeAll(keepingCapacity: true) }
            if display != nil {
                preload(node, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXHidden",
                               kAXPositionAttribute, kAXSizeAttribute, kAXVisibleChildrenAttribute])
            }
            guard !protected(node) else { continue }
            let children = read(node, kAXVisibleChildrenAttribute) as? [AXUIElement]
                ?? read(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let role = string(node, kAXRoleAttribute)
            let web = inPage || role == "AXWebArea"
            nodes += children.prefix(160).reversed().map { ($0, web) }
            guard visible(node) else { continue }
            let editable = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            // On a miss a control label and a one-use handle suffice. Avoid
            // collecting the rest of the page or the contents of any field.
            if afterMiss && !editable && ![kAXButtonRole, "AXLink", "AXTabButton", kAXCheckBoxRole,
                                           kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuItemRole].contains(role) { continue }
            let includeValue = text && (editable || ["AXStaticText", "AXHeading", "AXLink"].contains(role))
            if display != nil {
                var fields = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute,
                              kAXEnabledAttribute, kAXIdentifierAttribute, kAXTitleUIElementAttribute]
                if role == kAXButtonRole || role == kAXMenuItemRole { fields.append(kAXHelpAttribute) }
                if editable || includeValue { fields.append(kAXValueAttribute) }
                preload(node, fields)
            }
            let label = name(node)
            if afterMiss && label.isEmpty { continue }
            var value: String?
            var truncated = false
            if includeValue {
                var whole = read(node, kAXValueAttribute) as? String ?? ""
                if display != nil, whole.isEmpty, ["AXStaticText", "AXHeading", "AXLink"].contains(role) {
                    whole = (read(node, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? read(node, kAXDescriptionAttribute) as? String ?? ""
                }
                value = String(whole.prefix(min(display == nil ? 1000 : 8192, budget)))
                truncated = value != whole
            }
            // Avoid cross-process action and writability queries for every
            // unrelated node in a filtered inspection.
            if let match, !(label + " " + (value ?? "")).localizedCaseInsensitiveContains(match) { continue }
            let actions = available(node, role: role).filter {
                !afterMiss || $0 == .focus || $0 == .setText || $0 == .press && !editable
            }
            if afterMiss && actions.isEmpty { continue }
            guard !actions.isEmpty || !(value ?? "").isEmpty || role == "AXHeading" else { continue }
            let id = String(UUID().uuidString.prefix(12))
            // Only retain the pre-edit value to reject a stale replacement.
            let oldText = actions.contains(where: { [.setText, .insert, .enter].contains($0) }) ? read(node, kAXValueAttribute) as? String : nil
            controls[id] = Target(node: node, role: role, name: label, identifier: string(node, kAXIdentifierAttribute),
                                  value: oldText, actions: actions, rect: display == nil ? nil : frame(node),
                                  typed: display != nil && web && editable && isChromium(node))
            var control = AgentMacAccess.Control(id: id, role: role, label: label, text: value,
                                                 actions: actions, truncated: truncated, perform: { [self] action, proposed in
                try await perform(id, action, proposed)
            })
            if display != nil, actions.contains(.press) || actions.contains(.enter) {
                let isSearch = role == kAXTextFieldRole && string(node, kAXSubroleAttribute) == "AXSearchField"
                control.reviewTarget = .init(role: isSearch ? "AXSearchField" : role, label: label, identifier: controls[id]?.identifier ?? "",
                                             draft: focusedValue, editor: focusedEditor)
                if actions.contains(.press), let rect = controls[id]?.rect, windowFrame?.contains(rect) == true {
                    control.activationPoint = CGPoint(x: rect.midX, y: rect.midY)
                }
            }
            if display != nil, (web || afterMiss), actions.contains(.setText) {
                control.prepareEdit = { [self] in try await prepareEdit(id) }
            }
            results.append(control)
            budget -= (value?.utf8.count ?? 0) + label.utf8.count + role.utf8.count
        }
        return try result(results, partial: false)
    }

    private func result(_ values: [AgentMacAccess.Control], partial: Bool) throws -> AgentMacAccess.Window {
        guard let window, let last = focusedWindow(), CFEqual(window, last), unchanged(last) else {
            throw AgentMacAccess.changed
        }
        let view = display.map { bounds in
            LiveMacView(bounds: bounds, target: { [self] point in try await reviewTarget(point) },
                        caret: controls["caret"].map(reviewField),
                        focusField: { [self] point in try await focusField(point) },
                        insert: { [self] value, beforeReturn in try await insertAtCaret(value, beforeReturn: beforeReturn) },
                        submittedTextLocation: { [self] text in try? await submittedTextLocation(text) },
                        controlsAfterMiss: { [self] in try await controlsAfterMiss() },
                        navigate: { [self] input, recheck in try await point(input, recheck: recheck) },
                        feedback: { [self] in await readFeedback() }) { [self] input in
                try await point(input)
            }
        }
        return .init(app: app, title: title, controls: values, truncated: partial, view: view)
    }

    // Only before a write or click. Re-inspect the window that was actually
    // shown, with fresh handles tied to the same document and selection.
    private func controlsAfterMiss() throws -> AgentMacAccess.Window {
        guard !issued, let display, let original = window,
              let current = focusedWindow(), CFEqual(original, current), unchanged(current)
        else { throw AgentMacAccess.changed }
        let document = documentAtInspection, frame = windowFrame, originalTitle = title
        let focus = observedFocus, value = focusedValue, range = selection, editor = focusedEditor
        controls.removeAll()
        let snapshot = try scan(match: nil, text: false, display: display, afterMiss: true)
        guard let window, CFEqual(original, window), documentAtInspection == document,
              frame == windowFrame, title == originalTitle, focus == observedFocus,
              value == focusedValue, range == selection, editor == focusedEditor else { throw AgentMacAccess.changed }
        // New handles get a separate opportunity for an explicit action.
        // The original pointer binding has already been consumed.
        return snapshot
    }

    private func document(_ node: AXUIElement) -> String? {
        let location = read(node, kAXDocumentAttribute)
        return (location as? String) ?? (location as? URL)?.absoluteString
    }

    private func unchanged(_ node: AXUIElement) -> Bool {
        let change = windowChange(node) ?? (display == nil ? nil : focusChange(focusedElement()))
        if let change { NativeAgentDiagnostics.recordChange(change) }
        return change == nil
    }

    private func windowChange(_ node: AXUIElement) -> NativeAgentDiagnostics.MacChange? {
        if string(node, kAXTitleAttribute, limit: 280) != title { return .title }
        guard display != nil else { return nil }
        if document(node) != documentAtInspection { return .document }
        if frame(node) != windowFrame { return .frame }
        return nil
    }

    private func frame(_ node: AXUIElement) -> CGRect? {
        guard let rawPosition = read(node, kAXPositionAttribute), CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              let rawSize = read(node, kAXSizeAttribute), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(rawPosition as! AXValue, .cgPoint, &origin),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &size),
              origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return .init(origin: origin, size: size)
    }

    private func visible(_ node: AXUIElement) -> Bool {
        guard let display else { return true }
        guard let windowFrame, let rect = frame(node), display.intersects(rect), windowFrame.intersects(rect),
              read(node, "AXHidden") as? Bool != true else { return false }
        return true
    }

    private func hitElement(_ input: LiveMacPointer, in current: AXUIElement, covered: Bool) throws -> AXUIElement {
        var hit: AXUIElement?
        // Under a Whytap card ask the app itself. The window server has
        // already confirmed that no other app is in between.
        let source = covered ? root : AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(source, 0.18)
        guard AXUIElementCopyElementAtPosition(source, Float(input.point.x), Float(input.point.y), &hit) == .success,
              let hit, owned(hit) else {
            NativeAgentDiagnostics.recordChange(.hit_none)
            throw AgentMacAccess.missedTarget
        }
        let change: NativeAgentDiagnostics.MacChange? = protected(hit) ? .hit_protected
            : !belongs(hit, to: current, at: input.point) ? .hit_window
            : read(hit, kAXEnabledAttribute) as? Bool == false ? .hit_disabled : nil
        if let change {
            NativeAgentDiagnostics.recordChange(change)
            if change == .hit_protected { throw AgentMacAccess.protected }
            throw AgentMacAccess.changed
        }
        return hit
    }

    /// The window that was shown is still in front and nothing in it moved.
    private func shownWindow(_ point: CGPoint, allowSettling: Bool) throws -> (window: AXUIElement, passiveFocus: AXUIElement?) {
        guard !issued, let window, display?.contains(point) == true else { throw AgentMacAccess.changed }
        guard let current = focusedWindow(), CFEqual(current, window) else {
            NativeAgentDiagnostics.recordChange(.window)
            throw AgentMacAccess.changed
        }
        if let change = windowChange(current) {
            NativeAgentDiagnostics.recordChange(change)
            throw AgentMacAccess.changed
        }
        let focus = focusedElement()
        guard let change = focusChange(focus) else { return (current, nil) }
        guard allowSettling, change == .focus, focusedValue == nil, selection == nil,
              let observedFocus, let focus, !CFEqual(observedFocus, focus),
              passive(observedFocus, in: current), passive(focus, in: current), noInterveningInput() else {
            NativeAgentDiagnostics.recordChange(change)
            throw AgentMacAccess.changed
        }
        // This is a provisional observation for a click only. Never replace
        // the original focus, caret or field value of this view.
        return (current, focus)
    }

    private func passive(_ node: AXUIElement, in window: AXUIElement) -> Bool {
        guard owned(node), !protected(node), visible(node),
              CFEqual(node, window) || element(node, kAXWindowAttribute).map({ CFEqual($0, window) }) == true,
              ["AXWindow", "AXWebArea", "AXScrollArea", "AXGroup"].contains(string(node, kAXRoleAttribute)),
              read(node, "AXEditable") as? Bool != true, selectedRange(node) == nil,
              !settable(node, kAXValueAttribute), !settable(node, kAXSelectedTextAttribute) else { return false }
        return true
    }

    private func noInterveningInput() -> Bool {
        let age = ProcessInfo.processInfo.systemUptime - inspectedAt
        let input: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        return input.allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > age }
    }

    private func enclosingControl(_ hit: AXUIElement) -> AXUIElement {
        let role = string(hit, kAXRoleAttribute)
        if ["AXImage", "AXStaticText", "AXGroup"].contains(role) {
            var child = hit
            for _ in 0..<3 {
                guard let parent = element(child, kAXParentAttribute), owned(parent), !protected(parent),
                      !CFEqual(child, parent) else { break }
                let container = string(parent, kAXRoleAttribute)
                if ["AXButton", "AXMenuItem", "AXLink", "AXRow", "AXTabButton", "AXCheckBox",
                    "AXRadioButton", "AXPopUpButton", "AXTextArea", "AXTextField", "AXComboBox"].contains(container) {
                    return parent
                }
                guard ["AXGroup", "AXImage"].contains(container) else { break }
                child = parent
            }
        }
        return hit
    }

    private func describe(_ hit: AXUIElement, in node: AXUIElement) -> LiveMacIntent.Target {
        // A paper plane can be an image inside a named Send button.
        let container = string(node, kAXRoleAttribute)
        var label = name(node)
        if !CFEqual(node, hit) && LiveMacIntent.label(label) == nil {
            // Web buttons can expose the actual verb on an image or a
            // static child. Inspect that hit only, never the page body.
            var child = name(hit)
            if child.isEmpty, string(hit, kAXRoleAttribute) == "AXStaticText", ["AXButton", "AXMenuItem", "AXLink"].contains(container) {
                let verb = string(hit, kAXValueAttribute)
                if LiveMacIntent.label(verb) != nil { child = verb }
            }
            if label.isEmpty || LiveMacIntent.label(child) != nil { label = child }
        }
        return .init(role: container, label: label,
                     identifier: string(node, kAXIdentifierAttribute), draft: focusedValue, editor: focusedEditor)
    }

    /// Read booleans from the original node only. Never put the label,
    /// value or other fields from the page into a feedback receipt.
    private func controlState(_ node: AXUIElement, role: String, focus: AXUIElement?) -> LiveMacFeedback.State {
        var state = LiveMacFeedback.State()
        if let focus, owned(focus), !protected(focus) {
            state.menu = [kAXMenuRole, kAXMenuItemRole].contains(string(focus, kAXRoleAttribute))
            if !Self.prefersPress(role: role) { state.focused = CFEqual(focus, node) && hasFocus(node) }
        }
        var keys = [kAXExpandedAttribute, kAXSelectedAttribute, kAXShownMenuUIElementAttribute]
        let toggle = [kAXCheckBoxRole, kAXRadioButtonRole, "AXSwitch"].contains(role)
        if toggle { keys.append(kAXValueAttribute) }
        preload(node, keys)
        defer { scanNode = nil; scanValues.removeAll(keepingCapacity: true) }
        state.expanded = read(node, kAXExpandedAttribute) as? Bool
        state.selected = read(node, kAXSelectedAttribute) as? Bool
        if let menu = element(node, kAXShownMenuUIElementAttribute), owned(menu),
           string(menu, kAXRoleAttribute) == kAXMenuRole, read(menu, "AXHidden") as? Bool != true {
            state.menu = true
        }
        if toggle, let value = read(node, kAXValueAttribute) as? NSNumber, value == 0 || value == 1 {
            state.checked = value.boolValue
        }
        return state
    }

    private func watch(_ node: AXUIElement, role: String) {
        guard display != nil, owned(node), !protected(node) else { return }
        observedControl = (node, role, controlState(node, role: role, focus: observedFocus))
    }

    private func readFeedback() -> LiveMacFeedback? {
        guard issued, !Task.isCancelled, let target = observedControl, let window,
              let front = focusedWindow(), CFEqual(window, front) else { return nil }
        let focus = focusedElement()
        // A navigation button in a fixed sidebar can stay pixel-identical
        // while the content pane opens a new, focused composer. This is
        // evidence of navigation only. Never return the field's contents.
        if [kAXButtonRole, "AXLink", "AXRow", "AXTabButton"].contains(target.role),
           let focus, focus != observedFocus, owned(focus), !protected(focus),
           [kAXTextAreaRole, kAXTextFieldRole].contains(string(focus, kAXRoleAttribute)),
           string(focus, kAXSubroleAttribute) != "AXSearchField", visible(focus),
           let owner = element(focus, kAXWindowAttribute), CFEqual(owner, front),
           hasFocus(focus), let value = read(focus, kAXValueAttribute) as? String,
           LiveMacTyping.plain(value).isEmpty, frame(front) == windowFrame {
            return .editorOpened
        }
        guard windowChange(front) == nil, owned(target.node), !protected(target.node),
              string(target.node, kAXRoleAttribute) == target.role else { return nil }
        let after = controlState(target.node, role: target.role, focus: focus)
        return after.result(since: target.before)
    }

    private func reviewTarget(_ input: LiveMacPointer) async throws -> LiveMacIntent.Target {
        try Task.checkCancellation()
        let (hit, top, focus) = try await settledHit(input)
        let node = enclosingControl(hit)
        let control = LiveMacPointer.Control(target: describe(hit, in: node), rect: frame(hit))
        guard focus == nil || control.canSettle(at: input.point) else { throw AgentMacAccess.changed }
        boundClick = Click(point: input.point, top: top, element: hit, control: control,
                           container: node, containerRect: CFEqual(node, hit) ? control.rect : frame(node), passiveFocus: focus)
        return control.target
    }

    private func settledHit(_ input: LiveMacPointer) async throws -> (AXUIElement, LiveMacPointer.Target, AXUIElement?) {
        let top = await LiveMacPointer.target(at: input.point, pid: app.pid)
        _ = try shownWindow(input.point, allowSettling: input.kind == .click)
        guard let top else {
            NativeAgentDiagnostics.recordChange(.covered)
            throw AgentMacAccess.missedTarget
        }
        return try await LiveMacPointer.settled(pause: { try await Task.sleep(for: .milliseconds($0)) }) {
            let current = try shownWindow(input.point, allowSettling: input.kind == .click)
            let hit = try hitElement(input, in: current.window, covered: top.covered)
            return (hit, top, current.passiveFocus)
        }
    }

    private enum PreparedPointer {
        case press(AXUIElement)
        case post([CGEvent])
    }

    private func point(_ input: LiveMacPointer, recheck: LiveMacView.Recheck? = nil) async throws -> ContinuousClock.Instant {
        let click = input.kind == .click ? boundClick : nil
        if input.kind == .click {
            guard let click, click.point == input.point else { throw AgentMacAccess.changed }
        } else {
            _ = try await settledHit(input)
        }
        let canSettle = recheck != nil && click?.control.canSettle(at: input.point) == true
        guard canSettle || click?.passiveFocus == nil else { throw AgentMacAccess.changed }
        var passiveFocus = click?.passiveFocus
        let prepared = try await LiveMacPointer.confirmed(recheck: canSettle ? recheck : nil,
            pause: { try await Task.sleep(for: .milliseconds($0)) },
            top: { await LiveMacPointer.target(at: input.point, pid: app.pid) }) { top, delayed in
                try prepare(input, click: click, top: top, canSettle: canSettle, delayed: delayed, passiveFocus: &passiveFocus)
        }
        try Task.checkCancellation()
        guard !issued else { throw AgentMacAccess.changed }
        let issuedAt = ContinuousClock.now
        issued = true
        switch prepared {
        case .press(let hit):
            guard AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success else { throw AgentMacAccess.unknown }
        case .post(let events):
            try LiveMacPointer.post(events, to: app.pid)
        }
        return issuedAt
    }

    /// Keep the reviewed hit throughout. Only a provisional focus change or
    /// a momentary replacement can return nil, and neither can issue input.
    private func prepare(_ input: LiveMacPointer, click: Click?, top: LiveMacPointer.Target,
                         canSettle: Bool, delayed: Bool, passiveFocus: inout AXUIElement?) throws -> PreparedPointer? {
        let current = try shownWindow(input.point, allowSettling: canSettle)
        let hit = try hitElement(input, in: current.window, covered: top.covered)
        let node = input.kind == .scroll ? hit : enclosingControl(hit)
        var pressParent = false
        if let click {
            guard click.top.number == top.number, click.top.frame == top.frame else { throw AgentMacAccess.changed }
            let now = LiveMacPointer.Control(target: describe(hit, in: node), rect: frame(hit))
            let settling = delayed || current.passiveFocus != nil || passiveFocus != nil
            if settling {
                guard canSettle, noInterveningInput() else { throw AgentMacAccess.changed }
            }
            if !click.control.matches(now, sameElement: CFEqual(click.element, hit), settling: settling) {
                NativeAgentDiagnostics.recordChange(.hit_replaced)
                guard canSettle, now.target.submission == nil, Self.prefersPress(role: now.target.role),
                      noInterveningInput() else { throw AgentMacAccess.changed }
                // Only switch methods before dispatch. Never press a new
                // sibling or follow a label to another part of the page.
                let original = LiveMacPointer.Control(target: click.control.target, rect: click.containerRect)
                let parent = LiveMacPointer.Control(target: now.target, rect: frame(node))
                guard !CFEqual(click.container, click.element),
                      original.canPressParent(parent, sameElement: CFEqual(node, click.container), at: input.point),
                      visible(node), belongs(node, to: current.window, at: input.point),
                      available(node, role: now.target.role).contains(.press) else { return nil }
                pressParent = true
            }
            guard try LiveMacPointer.stableFocus(current.passiveFocus, expected: &passiveFocus, delayed: delayed) else { return nil }
        }
        // A browser combo box may implement AXPress as opening the menu.
        // The requested click must instead place the insertion point.
        let role = string(hit, kAXRoleAttribute)
        let press = input.kind == .click && Self.prefersPress(role: role)
            && available(hit, role: role).contains(.press)
        let prepared: PreparedPointer = pressParent ? .press(node) : press ? .press(hit) : .post(try input.events(in: top))
        if input.kind != .scroll {
            watch(node, role: string(node, kAXRoleAttribute))
        }
        let last = try shownWindow(input.point, allowSettling: canSettle)
        guard current.passiveFocus == last.passiveFocus else { return nil }
        if delayed || passiveFocus != nil || pressParent {
            guard noInterveningInput() else { throw AgentMacAccess.changed }
        }
        return prepared
    }

    /// An open menu can reach past its window and names no window at all.
    /// Accept an item only when the menu hangs from the window on view. The
    /// menu bar stays out: it is not part of that window.
    private func belongs(_ hit: AXUIElement, to window: AXUIElement, at point: CGPoint) -> Bool {
        // A drawn area without its own elements is hit as the window itself.
        if let owner = CFEqual(hit, window) ? window : element(hit, kAXWindowAttribute) {
            return CFEqual(owner, window) && windowFrame?.contains(point) == true
        }
        var node = hit, menu = false
        for _ in 0..<16 {
            if CFEqual(node, window) { return menu }
            if string(node, kAXRoleAttribute) == kAXMenuRole { menu = true }
            guard let parent = element(node, kAXParentAttribute), owned(parent) else { return false }
            node = parent
        }
        return false
    }

    private func checked(_ id: String, _ action: Op) throws -> Target {
        try Task.checkCancellation()
        guard !issued, let target = controls[id], let window,
              let current = focusedWindow(), CFEqual(current, window),
              unchanged(window), visible(target.node),
              display == nil || target.rect == frame(target.node),
              let owner = element(target.node, kAXWindowAttribute), CFEqual(owner, current),
              owned(target.node), !protected(target.node), target.actions.contains(action),
              target.role == string(target.node, kAXRoleAttribute),
              target.name == name(target.node),
              target.identifier == string(target.node, kAXIdentifierAttribute),
              available(target.node, role: target.role).contains(action),
              sameFocus(), !IsSecureEventInputEnabled() else { throw AgentMacAccess.changed }
        if action == .setText || action == .insert || action == .enter {
            guard let old = target.value, read(target.node, kAXValueAttribute) as? String == old else {
                throw AgentMacAccess.changed
            }
        }
        guard let last = focusedWindow(), CFEqual(last, current) else { throw AgentMacAccess.changed }
        try Task.checkCancellation()
        return target
    }

    // WHY: .project-docs/decisions/2026-12-26-live-mac.md
    // WebKit can acknowledge an unfocused edit without changing the input.
    // Focus once. The caller revalidates the share before the separate write.
    private func prepareEdit(_ id: String) async throws {
        let target = try checked(id, .setText)
        guard editing == nil else { throw AgentMacAccess.changed }
        editing = id
        if !hasFocus(target.node) {
            guard target.actions.contains(.focus), settable(target.node, kAXFocusedAttribute) else {
                throw AgentMacAccess.changed
            }
            try Task.checkCancellation()
            guard AXUIElementSetAttributeValue(target.node, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            else { throw AgentMacAccess.unknown }
            try await confirm(target, action: .focus)
        }
        observedFocus = focusedElement()
        if let focus = observedFocus, protected(focus) { throw AgentMacAccess.protected }
        focusedValue = nil
        focusedEditor = nil
        selection = nil
        if let focus = observedFocus, CFEqual(focus, target.node) {
            focusedValue = target.value
            focusedEditor = editorIdentity(focus)
            selection = selectedRange(focus)
        }
    }

    private func hasFocus(_ node: AXUIElement) -> Bool {
        read(node, kAXFocusedAttribute) as? Bool == true
    }

    /// A placeholder or a line of text can be the hit inside an editor.
    /// Never walk past a button or pick a neighbouring field by proximity.
    private func editor(at point: CGPoint, hit: AXUIElement, window: AXUIElement) throws -> AXUIElement {
        var node = hit
        var wrapper: AXUIElement?
        for _ in 0..<6 {
            guard owned(node), !protected(node), read(node, kAXEnabledAttribute) as? Bool != false else {
                throw AgentMacAccess.protected
            }
            let role = string(node, kAXRoleAttribute)
            if !Self.prefersPress(role: role), visible(node), frame(node)?.contains(point) == true,
               let parent = element(node, kAXWindowAttribute), CFEqual(parent, window) { return node }
            if wrapper == nil, role == "AXGroup" || role == "AXWebArea" { wrapper = node }
            guard ["AXStaticText", "AXGroup"].contains(role), let parent = element(node, kAXParentAttribute),
                  !CFEqual(node, parent) else { break }
            node = parent
        }
        if let wrapper, let editor = editorInside(wrapper, at: point, window: window) { return editor }
        throw AgentWorkError.issue("no_focus", "No editable field at that point. Nothing was typed.")
    }

    /// This second lookup is read-only. The single winner must still pass
    /// the original empty-value, window, focus and write checks below.
    private func editorInside(_ wrapper: AXUIElement, at point: CGPoint, window: AXUIElement) -> AXUIElement? {
        let limit = ContinuousClock.now.advanced(by: .milliseconds(160))
        return LiveMacFieldLookup.editor(under: wrapper) { node in
            guard !Task.isCancelled, .now < limit, owned(node) else { return .blocked }
            preload(node, [kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
                           kAXEnabledAttribute, "AXHidden", "AXProtectedContent", kAXVisibleChildrenAttribute])
            defer { scanNode = nil; scanValues.removeAll(keepingCapacity: true) }
            if read(node, "AXHidden") as? Bool == true { return .outside }
            guard let rect = frame(node) else { return .blocked }
            guard rect.contains(point) else { return .outside }
            guard !protected(node), read(node, kAXEnabledAttribute) as? Bool != false,
                  let owner = element(node, kAXWindowAttribute), CFEqual(owner, window) else { return .blocked }
            switch string(node, kAXRoleAttribute) {
            case kAXTextAreaRole, kAXTextFieldRole:
                guard string(node, kAXSubroleAttribute) != "AXSearchField" else { return .blocked }
                return .editor
            case "AXStaticText": return .outside
            case "AXGroup", "AXWebArea", "AXScrollArea":
                guard !available(node, role: "AXGroup").contains(.press),
                      let children = read(node, kAXVisibleChildrenAttribute) as? [AXUIElement]
                          ?? read(node, kAXChildrenAttribute) as? [AXUIElement] else { return .blocked }
                return .group(children)
            default: return .blocked
            }
        }
    }

    private func editorIdentity(_ node: AXUIElement) -> LiveMacIntent.Editor {
        // Keep these checks to one AX round trip for normal editors.
        let batch = scanNode == nil
        if batch {
            preload(node, [kAXRoleAttribute, kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                           kAXPlaceholderValueAttribute, kAXTitleUIElementAttribute])
        }
        defer { if batch { scanNode = nil; scanValues.removeAll(keepingCapacity: true) } }
        let placeholder = string(node, kAXTitleAttribute).isEmpty && string(node, kAXDescriptionAttribute).isEmpty
            && !string(node, kAXPlaceholderValueAttribute).isEmpty
        return .init(role: string(node, kAXRoleAttribute), label: name(node),
                     identifier: string(node, kAXIdentifierAttribute), placeholder: placeholder)
    }

    private func reviewField(_ field: Target) -> LiveMacIntent.Target {
        let search = field.role == kAXTextFieldRole && string(field.node, kAXSubroleAttribute) == "AXSearchField"
        return .init(role: search ? "AXSearchField" : field.role, label: field.name,
                     identifier: field.identifier, draft: field.value, editor: focusedEditor)
    }

    // WHY: .project-docs/decisions/2026-12-29-live-computer-feedback.md
    /// No synthetic click, no Return. Rebind the one-use caret only after
    /// the *same* empty editor has acquired focus in the original window.
    private func focusField(_ input: LiveMacPointer) async throws -> LiveMacIntent.Target {
        guard editing == nil, !issued, let top = await LiveMacPointer.target(at: input.point, pid: app.pid)
        else { throw AgentMacAccess.missedTarget }
        let current = try shownWindow(input.point, allowSettling: false).window
        let hit = try hitElement(input, in: current, covered: top.covered)
        let field = try editor(at: input.point, hit: hit, window: current)
        let role = string(field, kAXRoleAttribute)
        let typed = isChromiumPage(field)
        guard let old = read(field, kAXValueAttribute) as? String,
              old.isEmpty || (typed && LiveMacTyping.plain(old).isEmpty) else {
            throw AgentWorkError.issue("no_focus", "The field is not known to be empty. No text entered. Check the field before editing.")
        }
        let target = Target(node: field, role: role, name: name(field), identifier: string(field, kAXIdentifierAttribute),
                            value: old, actions: available(field, role: role), rect: frame(field), typed: typed)
        guard typed || target.actions.contains(.setText) || settable(field, kAXSelectedTextAttribute) else {
            throw AgentWorkError.issue("no_focus", "This editor does not support insertion. No text entered.")
        }
        try Task.checkCancellation()
        guard noInterveningInput(), let front = focusedWindow(), CFEqual(front, current), unchanged(current),
              !protected(field), read(field, kAXValueAttribute) as? String == old else { throw AgentMacAccess.changed }
        if !hasFocus(field) {
            guard target.actions.contains(.focus) else { throw AgentMacAccess.missedTarget }
            guard AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
                throw AgentMacAccess.unknown
            }
            try await confirm(target, action: .focus)
        }
        guard holds(target), let focus = focusedElement(), CFEqual(focus, field), windowChange(current) == nil,
              noInterveningInput(), visible(field), !protected(field), string(field, kAXRoleAttribute) == role,
              string(field, kAXIdentifierAttribute) == target.identifier,
              read(field, kAXValueAttribute) as? String == old else { throw AgentMacAccess.changed }
        observedFocus = field
        focusedValue = old
        focusedEditor = editorIdentity(field)
        selection = selectedRange(field)
        let bound = Target(node: field, role: role, name: name(field), identifier: target.identifier,
                           value: old, actions: available(field, role: role), rect: frame(field), typed: typed)
        controls["caret"] = bound
        return reviewField(bound)
    }

    // A page may publish its updated AX value on the next event loop turn.
    // Only poll the original node. Never replay the edit or a press.
    private func confirm(_ target: Target, action: Op, text: String? = nil) async throws {
        for delay in [0, 16, 32, 65, 120, 200] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            try Task.checkCancellation()
            guard let window, let current = focusedWindow(), CFEqual(window, current),
                  owned(target.node), !protected(target.node),
                  let parent = element(target.node, kAXWindowAttribute), CFEqual(parent, current)
            else { throw AgentMacAccess.unknown }
            if action == .focus {
                if hasFocus(target.node) { return }
            } else if let value = read(target.node, kAXValueAttribute) as? String {
                if action == .insert || editing != nil || controls["caret"] != nil {
                    guard hasFocus(target.node) else { throw AgentMacAccess.unknown }
                }
                if value == text { return }
                guard value == target.value else { throw AgentMacAccess.unknown }
            }
        }
        throw AgentMacAccess.unknown
    }

    // AX ranges are UTF-16. Never guess a caret in a nonempty field or
    // replace the whole value when the selection is no longer valid.
    nonisolated static func inserting(_ text: String, into value: String, selection: NSRange?) throws -> String {
        let range = selection ?? (value.isEmpty ? NSRange(location: 0, length: 0) : nil)
        guard let range, range.location >= 0, range.length >= 0,
              range.location <= value.utf16.count, range.length <= value.utf16.count - range.location,
              let start = String.Index(value.utf16.index(value.utf16.startIndex, offsetBy: range.location), within: value),
              let end = String.Index(value.utf16.index(start, offsetBy: range.length), within: value)
        else { throw AgentMacAccess.changed }
        return value.replacingCharacters(in: start..<end, with: text)
    }

    nonisolated static func prefersPress(role: String) -> Bool {
        ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
    }

    nonisolated static func useValueWrite(role: String, value: String, actions: [Op]) -> Bool {
        // WebKit also acknowledges AXSelectedText without changing a
        // textarea. An empty editor has no surrounding text to preserve.
        // WHY: .project-docs/decisions/2026-12-29-live-computer-feedback.md
        actions.contains(.setText) && (role == kAXTextFieldRole ||
            (value.isEmpty && [kAXComboBoxRole, kAXTextAreaRole].contains(role)))
    }

    /// Typing and Return are one reviewed action on one field. The caller
    /// rechecks the user's request between them.
    // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
    private func insertAtCaret(_ text: String, beforeReturn: (@Sendable () async throws -> Void)?) async throws {
        guard let target = controls["caret"], let value = target.value else {
            throw AgentWorkError.issue("no_focus", "Focus the requested editable field first. No text was entered.")
        }
        guard hasFocus(target.node) else { throw AgentMacAccess.changed }
        if target.typed {
            _ = try checked("caret", .enter)
            guard editing == nil else { throw AgentMacAccess.changed }
            issued = true
            try await type(text, into: target, selection: selection)
        } else {
            try await write(text, at: target, value: value)
        }
        guard let beforeReturn else { return }
        let entered = read(target.node, kAXValueAttribute) as? String
        do { try await beforeReturn() }
        catch AgentWorkError.issue { throw LiveMacTyping.notSent }
        guard entered != nil, let window, windowChange(window) == nil, holds(target),
              let focusedEditor, focusedEditor.matchesAfterTyping(editorIdentity(target.node)),
              read(target.node, kAXValueAttribute) as? String == entered else {
            throw LiveMacTyping.notSent
        }
        try Task.checkCancellation()
        try pressReturn()
    }

    /// The bound field is still the one that receives keys.
    private func holds(_ target: Target) -> Bool {
        guard let window, let current = focusedWindow(), CFEqual(window, current), owned(target.node),
              !protected(target.node), hasFocus(target.node),
              let parent = element(target.node, kAXWindowAttribute) else { return false }
        return CFEqual(parent, current)
    }

    private func type(_ text: String, into target: Target, selection: NSRange?) async throws {
        guard CGPreflightPostEventAccess() else {
            throw AgentWorkError.issue("post_access", "Check Whytap’s Accessibility permission and the target field.")
        }
        try Task.checkCancellation()
        NativeAgentDiagnostics.recordTyping(.keys)
        try await LiveMacTyping.enter(text, into: target.value ?? "", selection: selection,
            ready: { holds(target) },
            read: { read(target.node, kAXValueAttribute) as? String },
            post: { DropUnicodeInput.post($0, to: app.pid) },
            pause: { try await Task.sleep(for: .milliseconds($0)) })
    }

    private func pressReturn() throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
        else { throw AgentWorkError.unavailable }
        LiveMacPointer.prepare(down)
        LiveMacPointer.prepare(up)
        try LiveMacPointer.post([down, up], to: app.pid)
    }

    // Chromium names its own node id on every element. The address bar has
    // it too, so also require a page above the field.
    private func isChromium(_ node: AXUIElement) -> Bool {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, "ChromeAXNodeId" as CFString, &raw) == .success
    }

    private func isChromiumPage(_ node: AXUIElement) -> Bool {
        guard isChromium(node) else { return false }
        var node = node
        for _ in 0..<64 {
            guard let parent = element(node, kAXParentAttribute), owned(parent), !CFEqual(parent, node) else { return false }
            let role = string(parent, kAXRoleAttribute)
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole { return false }
            node = parent
        }
        return false
    }

    private func write(_ text: String, at target: Target, value: String) async throws {
        let result = try Self.inserting(text, into: value, selection: selection)
        // WKWebView advertises AXSelectedText even on a plain input where
        // the write can succeed without changing the value. Send exactly
        // one checked AXValue replacement there, preserving both sides.
        let plainField = Self.useValueWrite(role: target.role, value: value, actions: target.actions)
        NativeAgentDiagnostics.recordTyping(target.actions.contains(.insert) && !plainField ? .selection : .value)
        if target.actions.contains(.insert) && !plainField {
            try await perform("caret", .insert, text)
        } else {
            // Some simple controls expose a writable value only. Never
            // reconstruct rich text from a plain string in a text area.
            guard target.actions.contains(.setText), value.isEmpty || target.role == kAXTextFieldRole
            else { throw AgentWorkError.issue("no_focus", "This field does not support insertion at the caret.") }
            try await perform("caret", .setText, result)
            // A whole-value edit can leave the insertion point at the end.
            // Keep the next text_pc in place if the field is still ours.
            if plainField, let selection {
                restoreCaret(selection.location + text.utf16.count, in: target, value: result)
            }
        }
    }

    private func restoreCaret(_ offset: Int, in target: Target, value: String) {
        guard offset < value.utf16.count, !Task.isCancelled, !IsSecureEventInputEnabled(),
              let window, let current = focusedWindow(), CFEqual(window, current),
              owned(target.node), !protected(target.node), hasFocus(target.node),
              let parent = element(target.node, kAXWindowAttribute), CFEqual(parent, current),
              settable(target.node, kAXSelectedTextRangeAttribute),
              selectedRange(target.node) == NSRange(location: value.utf16.count, length: 0),
              read(target.node, kAXValueAttribute) as? String == value else { return }
        var caret = CFRange(location: offset, length: 0)
        guard let ax = AXValueCreate(.cfRange, &caret) else { return }
        _ = AXUIElementSetAttributeValue(target.node, kAXSelectedTextRangeAttribute as CFString, ax)
    }

    private func perform(_ id: String, _ action: Op, _ text: String?) async throws {
        let target = try checked(id, action)
        if action == .insert || id == "caret" {
            guard holds(target) else { throw AgentMacAccess.changed }
        }
        if action == .press, display != nil {
            watch(target.node, role: target.role)
            guard let window, let front = focusedWindow(), CFEqual(front, window), unchanged(window) else {
                throw AgentMacAccess.changed
            }
        }
        if let editing {
            guard id == editing, action == .setText, hasFocus(target.node) else { throw AgentMacAccess.changed }
        }
        let expected = action == .insert && !target.typed
            ? try Self.inserting(text ?? "", into: target.value ?? "", selection: selection) : text
        try Task.checkCancellation()
        issued = true
        // A rich editor in Chromium ignores both writes. Existing text is
        // still replaced through its value, never by selecting everything.
        if target.typed, let text, hasFocus(target.node),
           action == .insert || (action == .setText && LiveMacTyping.plain(target.value ?? "").isEmpty) {
            return try await type(text, into: target, selection: action == .insert ? selection : nil)
        }
        let outcome: AXError
        switch action {
        case .focus:
            outcome = AXUIElementSetAttributeValue(target.node, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case .setText:
            guard let text else { throw AgentWorkError.invalid }
            outcome = AXUIElementSetAttributeValue(target.node, kAXValueAttribute as CFString, text as CFString)
        case .insert:
            guard let text else { throw AgentWorkError.invalid }
            if !target.typed, target.value?.isEmpty == true,
               Self.useValueWrite(role: target.role, value: "", actions: target.actions) {
                guard settable(target.node, kAXValueAttribute) else { throw AgentMacAccess.changed }
                outcome = AXUIElementSetAttributeValue(target.node, kAXValueAttribute as CFString, text as CFString)
            } else {
                outcome = AXUIElementSetAttributeValue(target.node, kAXSelectedTextAttribute as CFString, text as CFString)
            }
        case .enter:
            try pressReturn()
            return
        case .press, .increment, .decrement:
            let op = action == .press ? kAXPressAction : action == .increment ? kAXIncrementAction : kAXDecrementAction
            outcome = AXUIElementPerformAction(target.node, op as CFString)
        }
        guard outcome == .success else { throw AgentMacAccess.unknown }
        if action == .setText || action == .insert || action == .focus {
            try await confirm(target, action: action, text: expected)
        }
    }

    private func focusedWindow() -> AXUIElement? {
        guard !IsSecureEventInputEnabled(), read(root, kAXFrontmostAttribute) as? Bool == true,
              let target = element(root, kAXFocusedWindowAttribute), owned(target) else { return nil }
        return target
    }

    private func selectedRange(_ node: AXUIElement) -> NSRange? {
        guard let raw = read(node, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var value = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &value), value.location >= 0, value.length >= 0 else { return nil }
        return NSRange(location: value.location, length: value.length)
    }

    // Some renderers expose the focused editor only on the system object.
    // Use it only in the bound front window. Never guess from a list of fields.
    private func focusedElement() -> AXUIElement? {
        let appFocus = element(root, kAXFocusedUIElementAttribute)
        guard display != nil, let window, appFocus == nil || appFocus.map({
            ["AXWebArea", "AXWindow", "AXGroup", "AXScrollArea"].contains(string($0, kAXRoleAttribute)) && !protected($0)
        }) == true else { return appFocus }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        guard let field = element(system, kAXFocusedUIElementAttribute), owned(field),
              let parent = element(field, kAXWindowAttribute), CFEqual(window, parent),
              hasFocus(field), visible(field), read(field, kAXEnabledAttribute) as? Bool != false,
              !Self.prefersPress(role: string(field, kAXRoleAttribute)) else { return appFocus }
        return field
    }

    private func sameFocus() -> Bool { focusChange(focusedElement()) == nil }

    private func focusChange(_ focus: AXUIElement?) -> NativeAgentDiagnostics.MacChange? {
        switch (observedFocus, focus) {
        case (nil, nil): return nil
        case let (.some(old), .some(current)):
            guard CFEqual(old, current), !protected(current) else { return .focus }
            guard let focusedValue else { return nil }
            guard read(current, kAXValueAttribute) as? String == focusedValue else { return .value }
            guard let focusedEditor, editorIdentity(current) == focusedEditor else { return .focus }
            return selection == selectedRange(current) ? nil : .selection
        default: return .focus
        }
    }

    private func available(_ node: AXUIElement, role: String) -> [Op] {
        guard read(node, kAXEnabledAttribute) as? Bool != false else { return [] }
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
            if display != nil, let observedFocus, CFEqual(node, observedFocus),
               let old = read(node, kAXValueAttribute) as? String, old.utf8.count <= 8192 {
                if settable(node, kAXSelectedTextAttribute) { result.append(.insert) }
                result.append(.enter)
            }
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
        if display != nil, let label = element(node, kAXTitleUIElementAttribute), owned(label), !protected(label) {
            let value = string(label, kAXValueAttribute)
            if !value.isEmpty { return value }
        }
        if display != nil, [kAXButtonRole, kAXMenuItemRole].contains(string(node, kAXRoleAttribute)) {
            let help = string(node, kAXHelpAttribute)
            if LiveMacIntent.label(help) != nil { return help }
        }
        return ""
    }

    private func settable(_ node: AXUIElement, _ attribute: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(node, attribute as CFString, &result) == .success && result.boolValue
    }

    // One node, one synchronous scan iteration. Discard every batch before
    // validating the window or performing an action, even after an early exit.
    // AX can return an individual AXError in place of an unsupported attribute.
    private func preload(_ node: AXUIElement, _ keys: [String]) {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == keys.count else { return }
        scanNode = node
        for (key, value) in zip(keys, values) {
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                scanValues[key] = kCFNull
            } else {
                scanValues[key] = value
            }
        }
    }

    private func read(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        if let scanNode, node === scanNode, let cached = scanValues[attribute] {
            return CFGetTypeID(cached) == CFNullGetTypeID() ? nil : cached
        }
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
