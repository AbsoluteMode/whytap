import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// The visual fallback is tied to a single inspection and the display that
/// was actually shown to the model. These are Quartz coordinates, including
/// negative display origins, not AppKit view coordinates or Retina pixels.
struct LiveMacView: Sendable {
    typealias Recheck = @MainActor @Sendable () async throws -> Void
    typealias Navigate = @Sendable (LiveMacPointer, @escaping Recheck) async throws -> ContinuousClock.Instant
    let id: String
    let bounds: CGRect
    let target: (@Sendable (LiveMacPointer) async throws -> LiveMacIntent.Target)?
    /// The editable field that had the caret in this view, for the approval.
    let caret: LiveMacIntent.Target?
    /// Focus only the empty editor under this point. Bind insert to that editor.
    let focusField: (@Sendable (LiveMacPointer) async throws -> LiveMacIntent.Target)?
    /// With a second argument Return follows the text in the same field. It
    /// runs after the text is verified, to recheck the user's request.
    let insert: (@Sendable (String, (@Sendable () async throws -> Void)?) async throws -> Void)?
    /// After Return, locate the matching visible text outside the cleared
    /// editor. Only the location leaves the window reader.
    let submittedTextLocation: (@Sendable (String) async -> CGPoint?)?
    let controlsAfterMiss: (@Sendable () async throws -> AgentMacAccess.Window)?
    /// The caller supplies a fresh grant check for this action only.
    let navigate: Navigate?
    let feedback: (@Sendable () async -> LiveMacFeedback?)?
    // Return the dispatch time after any target checks. An earlier frame
    // queued during those checks cannot be evidence of the input's effect.
    let perform: @Sendable (LiveMacPointer) async throws -> ContinuousClock.Instant

    init(bounds: CGRect, id: String = UUID().uuidString,
         target: (@Sendable (LiveMacPointer) async throws -> LiveMacIntent.Target)? = nil,
         caret: LiveMacIntent.Target? = nil,
         focusField: (@Sendable (LiveMacPointer) async throws -> LiveMacIntent.Target)? = nil,
         insert: (@Sendable (String, (@Sendable () async throws -> Void)?) async throws -> Void)? = nil,
         submittedTextLocation: (@Sendable (String) async -> CGPoint?)? = nil,
         controlsAfterMiss: (@Sendable () async throws -> AgentMacAccess.Window)? = nil,
         navigate: Navigate? = nil,
         feedback: (@Sendable () async -> LiveMacFeedback?)? = nil,
         perform: @escaping @Sendable (LiveMacPointer) async throws -> ContinuousClock.Instant) {
        self.id = id
        self.bounds = bounds
        self.target = target
        self.caret = caret
        self.focusField = focusField
        self.insert = insert
        self.submittedTextLocation = submittedTextLocation
        self.controlsAfterMiss = controlsAfterMiss
        self.navigate = navigate
        self.feedback = feedback
        self.perform = perform
    }
}

struct LiveMacPointer: Sendable {
    enum Kind: String, Sendable { case click, rightClick = "right_click", scroll }

    static let maxScroll = 900
    private static let caretWidth = 3
    let kind: Kind
    let point: CGPoint
    let delta: Int32

    /// A named AX press has no mouse event. Only show it when the
    /// inspected control has a known center on the shared display.
    init?(pressedAt center: CGPoint, bounds: CGRect) {
        guard bounds.contains(center), center.x.isFinite, center.y.isFinite else { return nil }
        kind = .click
        point = center
        delta = 0
    }

    init(kind: Kind, args: AgentFields, bounds: CGRect) throws {
        try args.check(kind == .scroll ? ["id", "action", "x", "y", "dy"] : ["id", "action", "x", "y"])
        let x = try args.number("x", in: 0...999), y = try args.number("y", in: 0...999)
        guard bounds.width > 0, bounds.height > 0, !bounds.isInfinite else { throw AgentMacAccess.changed }
        self.kind = kind
        point = CGPoint(x: bounds.minX + CGFloat(x) * bounds.width / 1000,
                        y: bounds.minY + CGFloat(y) * bounds.height / 1000)
        let dy = kind == .scroll ? try args.number("dy", in: -Self.maxScroll...Self.maxScroll) : 0
        guard kind != .scroll || dy != 0 else { throw AgentWorkError.invalid }
        delta = Int32(-dy)
    }

    /// Detect layout shifts under a proposed click, even on a canvas with
    /// no AX controls. Compare the original BGRA pixels in a local area,
    /// not the entire desktop (clocks, videos and notifications can move).
    func matches(shown: LiveScreenFrame, latest: LiveScreenFrame, bounds: CGRect) -> Bool {
        difference(shown: shown, latest: latest, bounds: bounds, afterInput: false) == false
    }

    /// A single tick can disappear in a display thumbnail. Sample the raw
    /// pixels around the action and ignore caret blinks and tiny color noise.
    func changed(near shown: LiveScreenFrame, latest: LiveScreenFrame, bounds: CGRect) -> Bool {
        difference(shown: shown, latest: latest, bounds: bounds, afterInput: true) == true
    }

    /// nil means the images cannot be compared. That is neither permission
    /// to issue an event nor evidence of an effect.
    private func difference(shown: LiveScreenFrame, latest: LiveScreenFrame, bounds: CGRect, afterInput: Bool) -> Bool? {
        guard shown.source.display == latest.source.display, bounds.contains(point) else { return nil }
        let a = shown.source.image, b = latest.source.image
        if a === b { return false }
        guard a.width == b.width, a.height == b.height, a.width > 0, a.height > 0,
              max(a.width, a.height) <= 1920, a.bitsPerPixel == 32, b.bitsPerPixel == 32,
              a.bytesPerRow >= a.width * 4, b.bytesPerRow >= b.width * 4,
              let da = a.dataProvider?.data, let db = b.dataProvider?.data,
              CFDataGetLength(da) / a.bytesPerRow >= a.height, CFDataGetLength(db) / b.bytesPerRow >= b.height,
              let pa = CFDataGetBytePtr(da), let pb = CFDataGetBytePtr(db) else { return nil }
        defer { withExtendedLifetime((da, db)) {} }
        let x = Int((point.x - bounds.minX) * CGFloat(a.width) / bounds.width)
        let y = Int((point.y - bounds.minY) * CGFloat(a.height) / bounds.height)
        let scrolling = afterInput && kind == .scroll
        let dx = scrolling ? 100 : 32, dy = scrolling ? 80 : 20
        let columns = max(0, x - dx)..<min(a.width, x + dx + 1)
        guard !columns.isEmpty else { return nil }
        var changed: ClosedRange<Int>?
        var count = 0, firstRow: Int?
        for row in max(0, y - dy)..<min(a.height, y + dy + 1) {
            let left = pa + row * a.bytesPerRow, right = pb + row * b.bytesPerRow
            if memcmp(left + columns.lowerBound * 4, right + columns.lowerBound * 4, columns.count * 4) == 0 { continue }
            for column in columns where memcmp(left + column * 4, right + column * 4, 4) != 0 {
                if afterInput {
                    let i = column * 4
                    guard abs(Int(left[i]) - Int(right[i])) > 14 ||
                          abs(Int(left[i + 1]) - Int(right[i + 1])) > 14 ||
                          abs(Int(left[i + 2]) - Int(right[i + 2])) > 14 else { continue }
                    if firstRow == nil { firstRow = row }
                    count += 1
                }
                changed = min(changed?.lowerBound ?? column, column)...max(changed?.upperBound ?? column, column)
                if let changed, changed.count > Self.caretWidth,
                   !afterInput || (count >= (scrolling ? 64 : 12) && row != firstRow) { return true }
            }
        }
        return false
    }

    /// The window the click lands in, in Quartz coordinates.
    struct Target: Equatable, Sendable {
        let number: Int
        let frame: CGRect
        /// A Whytap window lies above this point.
        var covered = false
    }

    /// Ask the window server which window takes a click here. It skips
    /// click-through overlays and finds an open menu above its window.
    @MainActor static func target(at point: CGPoint, pid: pid_t) -> Target? {
        let place = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        return target(at: point, pid: pid, own: getpid(), below: { above in
            NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: above)
        }, info: { number in
            guard let id = CGWindowID(exactly: number),
                  let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
                  let owner = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (owner, frame)
        })
    }

    /// The shared picture leaves Whytap's own windows out, so the model aims
    /// at the page under an answer card. Look through those windows only.
    /// Any other app above the target still stops the click.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    static func target(at point: CGPoint, pid: pid_t, own: pid_t, below: (Int) -> Int,
                       info: (Int) -> (owner: pid_t, frame: CGRect)?) -> Target? {
        var above = 0
        for _ in 0..<12 {
            let number = below(above)
            guard number > 0, let window = info(number) else { return nil }
            if window.owner == own, own != pid { above = number; continue }
            guard window.owner == pid, window.frame.contains(point) else { return nil }
            return Target(number: number, frame: window.frame, covered: above != 0)
        }
        return nil
    }

    /// A page that was just opened can answer a hit test before its elements
    /// belong to the window. Look again for a moment before any input.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    static let settling = [0, 50, 100, 160]
    static func settled<Value>(isolation: isolated (any Actor)? = #isolation, pause: (Int) async throws -> Void,
                               probe: () throws -> Value) async throws -> Value {
        var last: any Error = AgentMacAccess.missedTarget
        for delay in settling {
            if delay > 0 { try await pause(delay) }
            do { return try probe() } catch let issue as AgentWorkError {
                guard issue == AgentMacAccess.changed || issue == AgentMacAccess.missedTarget else { throw issue }
                last = issue
            }
        }
        throw last
    }

    struct Control: Equatable {
        let target: LiveMacIntent.Target
        let rect: CGRect?

        func matches(_ current: Self, sameElement: Bool, settling: Bool) -> Bool {
            guard target == current.target else { return false }
            // After a discrepancy insist on the actual original hit. A
            // different row can have the same title in the same position.
            if settling { return sameElement && rect != nil && rect == current.rect }
            return sameElement || (!target.label.isEmpty && target.submission == nil && rect != nil && rect == current.rect)
        }

        /// A passive page transition cannot establish a new field or authorize
        /// a submission. Keep the original point and a named control under it.
        func canSettle(at point: CGPoint) -> Bool {
            ["AXButton", "AXRow", "AXLink", "AXTabButton", "AXRadioButton"].contains(target.role)
                && !target.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (target.draft.map { LiveMacTyping.plain($0).isEmpty } ?? true) && target.submission == nil
                && LiveMacIntent.label(target.label) == nil && LiveMacIntent.label(target.identifier) == nil
                && rect?.contains(point) == true
        }

        /// A redrawn icon can still belong to the exact original button.
        /// A replacement button with the same name is not that button.
        func canPressParent(_ current: Self, sameElement: Bool, at point: CGPoint) -> Bool {
            guard sameElement, self == current, canSettle(at: point) else { return false }
            // A virtualized list may reuse the same row and title. Also
            // require a stable native identifier before pressing the row.
            if target.role == "AXRow" {
                return !target.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return ["AXLink", "AXTabButton", "AXButton", "AXRadioButton"].contains(target.role)
        }
    }

    /// A different passive container must stay focused across two reads.
    /// A second redirect is not a stable transition.
    static func stableFocus<Node: Equatable>(_ current: Node?, expected: inout Node?, delayed: Bool) throws -> Bool {
        guard let current else { return true }
        guard let prior = expected else { expected = current; return false }
        guard prior == current else { throw AgentMacAccess.changed }
        return delayed
    }

    /// Only the explicit "still settling" result permits another read. An
    /// error from the live grant, window or AX checks always ends the action.
    /// Dispatch happens outside this loop, even when its result is unknown.
    static func confirmed<Value>(isolation: isolated (any Actor)? = #isolation,
                                 recheck: LiveMacView.Recheck?, pause: (Int) async throws -> Void,
                                 top: () async -> Target?, probe: (Target, Bool) throws -> Value?) async throws -> Value {
        for delay in settling {
            if delay > 0 {
                guard let recheck else { break }
                try await pause(delay)
                try await recheck()
            }
            try Task.checkCancellation()
            guard let target = await top() else {
                NativeAgentDiagnostics.recordChange(.covered)
                throw AgentMacAccess.missedTarget
            }
            try Task.checkCancellation()
            if let result = try probe(target, delay > 0) { return result }
        }
        throw AgentMacAccess.changed
    }

    /// Events sent to a process skip the window server, so nobody fills in
    /// their window. AppKit, WebKit and Chromium drop such events. Name the
    /// window and the point inside it without moving the user's cursor.
    // WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
    func events(in target: Target) throws -> [CGEvent] {
        // For a window of another process AppKit flips the point over the
        // height of the primary display, not over the height of the window.
        let place = CGPoint(x: point.x - target.frame.minX,
                            y: CGDisplayBounds(CGMainDisplayID()).height - (point.y - target.frame.minY))
        func mouse(_ type: NSEvent.EventType, pressure: Float = 0) throws -> CGEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: target.number, context: nil, eventNumber: 0,
                                                 clickCount: type == .mouseMoved ? 0 : 1, pressure: pressure)?.cgEvent
            else { throw AgentWorkError.unavailable }
            Self.prepare(event)
            return event
        }
        switch kind {
        case .click: return try [mouse(.leftMouseDown, pressure: 1), mouse(.leftMouseUp)]
        case .rightClick:
            return try [mouse(.rightMouseDown, pressure: 1), mouse(.rightMouseUp)].map { event in
                event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(CGMouseButton.right.rawValue))
                return event
            }
        case .scroll:
            guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
            else { throw AgentWorkError.unavailable }
            // Setting a location erases the window. Carry the distance over
            // to an event that already has both.
            let event = try mouse(.mouseMoved)
            event.type = .scrollWheel
            for field in [CGEventField.scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1] {
                event.setIntegerValueField(field, value: wheel.getIntegerValueField(field))
            }
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1,
                                      value: wheel.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1,
                                       value: wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            return [event]
        }
    }

    // A live action can run with Right Command physically down. Do not
    // Command-click the target, or mistake our own input for a user override.
    static func prepare(_ event: CGEvent) {
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
    }

    static func post(_ events: [CGEvent], to pid: pid_t) throws {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(), CGPreflightPostEventAccess() else {
            throw AgentWorkError.issue("post_access", "Check Whytap’s Accessibility permission and the target field.")
        }
        try Task.checkCancellation()
        // Keep a press + release inseparable and scoped to this process.
        for event in events { event.postToPid(pid) }
    }
}
